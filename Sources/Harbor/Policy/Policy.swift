import Darwin
import Foundation

enum DefaultLANRule: String, CaseIterable, Sendable {
    case ipv4 = "Default allow LAN to any rule"
    case ipv6 = "Default allow LAN IPv6 to any rule"

    var warning: String {
        "Changing “\(rawValue)” could lock you out of your firewall. Make sure you have another way to reach it before continuing."
    }
    var aiRefusal: String {
        "AI can’t change “\(rawValue)” because you could lose access to your firewall. To review it yourself, open Firewall Rules."
    }
}

enum RuleOrigin: String, CaseIterable, Identifiable {
    case managed = "Managed"
    case legacy = "Legacy"
    case automatic = "Automatic"
    case linked = "Linked"
    case unknown = "Read-only"
    var id: Self { self }
    static func classify(_ row: Row) -> Self {
        if row.legacyIndex != nil {
            return row.firstValue("associated-rule-id", "associated_rule_id").isEmpty ? .legacy : .linked
        }
        if row.flag("is_automatic") || row.flag("automatic") || row.flag("internal") { return .automatic }
        if !row.firstValue("associated-rule-id", "associated_rule_id").isEmpty { return .linked }
        if row.flag("legacy") { return .legacy }
        if row.flag("readonly") || row.flag("locked") || !row.hasUUID { return .unknown }
        return .managed
    }
}

extension Dictionary where Key == String, Value == String {
    var hasUUID: Bool { UUID(uuidString: self["uuid"] ?? "") != nil }
    var origin: RuleOrigin { .classify(self) }
    var isEnabled: Bool { !flag("disabled") && (self["enabled"] == nil || flag("enabled")) }
    var ruleTitle: String { firstValue("description", "descr", "label", fallback: "Untitled rule") }
    var defaultLANRule: DefaultLANRule? {
        let title = ruleTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return DefaultLANRule.allCases.first { $0.rawValue.caseInsensitiveCompare(title) == .orderedSame }
    }
    var ruleInterface: String {
        let raw = firstValue("%interface", "interface", fallback: "Floating")
        return (flag("interfacenot") ? "Except " : "") + raw
    }
    var family: String {
        switch self["ipprotocol"] {
        case "inet": return "IPv4"
        case "inet6": return "IPv6"
        default: return "IPv4 + IPv6"
        }
    }
    func endpoint(_ side: String) -> String {
        let addr = firstValue("%" + side + "_net", side + "_net", side + ".network", side, fallback: "any")
        let port = firstValue(side + "_port", side + ".port")
        let address = addr == "any" ? "Any" : (addr == "(self)" ? "This firewall" : addr)
        let prefix = flag(side + "_not") ? "Except " : ""
        return prefix + address + (port.isEmpty || port == "any" ? "" : " · " + port)
    }
}

struct Choice: Identifiable, Equatable, Sendable, Hashable {
    let id: String
    let name: String
    init(_ id: String, _ name: String) {
        self.id = id
        self.name = name.isEmpty ? id : name
    }
}

enum Resource: String, Sendable, CaseIterable, Codable {
    case rule = "rule"
    case alias = "alias"
    case host = "DNS override"
    case blocklist = "DNS blocklist"
    case forward = "port forward"
    case outbound = "outbound mapping"
    var section: SectionID {
        switch self {
        case .rule: .rules
        case .alias: .aliases
        case .host: .dns
        case .blocklist: .blocklists
        case .forward: .nat
        case .outbound: .outbound
        }
    }
    var root: String {
        switch self {
        case .rule: "firewall/filter"
        case .alias: "firewall/alias"
        case .host, .blocklist: "unbound/settings"
        case .forward: "firewall/d_nat"
        case .outbound: "firewall/source_nat"
        }
    }
    var container: String {
        switch self {
        case .alias: "alias"
        case .host: "host"
        case .blocklist: "blocklist"
        default: "rule"
        }
    }
    var noun: String {
        switch self {
        case .alias: "Item"
        case .host: "HostOverride"
        case .blocklist: "Dnsbl"
        default: "Rule"
        }
    }
    var applyPath: String {
        switch self {
        case .alias: "firewall/alias/reconfigure"
        case .host: "unbound/service/reconfigure"
        case .blocklist: "unbound/service/dnsbl"
        default: root + "/apply"
        }
    }
    var enabledKey: String { self == .forward ? "disabled" : "enabled" }
    func editable(_ row: Row) -> Bool {
        guard row.origin == .managed else { return false }
        if self == .alias { return ["host", "network", "port", "mac", "networkgroup"].contains(row["type"]) }
        if self == .host { return !row.flag("isAlias") }
        return true
    }
    func title(_ row: Row) -> String {
        if self == .host {
            return [row["hostname"], row["domain"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ".")
        }
        if self == .alias { return row.field("name") }
        if self == .forward && row.firstValue("description", "descr", "label").clean.isEmpty {
            let source = [row.firstValue("%interface", "interface").uppercased(), row.firstValue("destination.port")]
                .filter { !$0.isEmpty }.joined(separator: " ")
            let target = [row.firstValue("target"), row.firstValue("local-port")].filter { !$0.isEmpty }
                .joined(separator: " port ")
            let route = [source, target].filter { !$0.isEmpty }.joined(separator: " → ")
            return route.isEmpty ? "Port forward" : route
        }
        return row.ruleTitle
    }
}

struct FormSchema: Sendable {
    var values: Row = [:]
    var options: [String: [Choice]] = [:]
    var networks: [Choice] = []
    var ports: [Choice] = []
    /// Fields that hold several values.
    var many = Self.multiple
    static let excluded: Set<String> = [
        "uuid", "created", "updated", "sort_order", "prio_group", "audit", "@attributes", "ref", "seq", "legacy",
        "is_automatic", "associated-rule-id", "last_updated", "current_items", "eval_match", "eval_nomatch",
        "in_block_b", "in_block_p", "in_pass_b", "in_pass_p", "out_block_b", "out_block_p", "out_pass_b", "out_pass_p",
    ]
    init() {}
    init(_ object: Object, resource: Resource) throws {
        guard let content = object[resource.container] as? Object, !content.isEmpty else {
            throw Problem("OPNsense could not open this \(resource.rawValue). Refresh the list and try again.")
        }
        many = Self.many(resource)
        read(content)
        if resource == .forward {
            // D-NAT uses .network for IP literals as well as network names. The .address
            // placeholders are ignored on write, which can silently widen a match.
            for side in ["source", "destination"] {
                let key = side + ".address"
                guard values.firstValue(key).isEmpty || values[key] == values[side + ".network"] else {
                    throw Problem("This port forward uses a legacy address field. Edit it in the OPNsense console.")
                }
                values[key] = nil
            }
        }
        guard values[resource.enabledKey] != nil else {
            throw Problem("This record has a different format. Open it in the OPNsense console.")
        }
        if resource == .rule {
            guard
                [
                    "action", "direction", "ipprotocol", "protocol", "interface", "source_net", "destination_net",
                    "sequence",
                ].allSatisfy({ values[$0] != nil })
            else {
                throw Problem("Incomplete rule details. Check the rule in the OPNsense console.")
            }
        }
    }

    private mutating func read(_ object: Object, prefix: String = "") {
        for (key, value) in object where !Self.excluded.contains(key) && JSONFields.visible(key) && !key.hasPrefix("%")
        {
            let field = prefix + key
            if let s = value as? String {
                values[field] = s
                continue
            }
            if let n = value as? NSNumber {
                values[field] = n.stringValue
                continue
            }
            if value is NSNull {
                values[field] = ""
                continue
            }
            let dictionary: Object
            if let nested = value as? Object {
                dictionary = nested
            } else if let array = value as? [Object] {
                dictionary = Dictionary(
                    uniqueKeysWithValues: array.enumerated().map { (String($0.offset), $0.element) })
            } else if let strings = value as? [String] {
                values[field] = strings.joined(separator: ",")
                continue
            } else {
                continue
            }
            if !dictionary.isEmpty && !dictionary.values.contains(where: { ($0 as? Object)?["selected"] != nil }) {
                if ["source", "destination", "target", "poolopts"].contains(key) {
                    read(dictionary, prefix: field + ".")
                }
                continue
            }
            var selected: [String] = []
            var choices: [Choice] = []
            for (id, entry) in dictionary {
                guard let item = entry as? Object else { continue }
                if !id.isEmpty, ["1", "true"].contains(JSONFields.text(item["selected"]) ?? "") { selected.append(id) }
                choices.append(Choice(id, JSONFields.text(item["value"]) ?? id))
            }
            // OPNsense lists typed values as choices, also an empty one. They are not a list to choose from.
            if !Self.open.contains(field) { options[field] = choices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
            values[field] = selected.sorted().joined(separator: ",")
        }
    }
    static func menu(_ object: Object, groups: [String]) -> [Choice] {
        var seen = Set<String>()
        return groups.flatMap { group -> [Choice] in
            guard let items = (object[group] as? Object)?["items"] as? Object else { return [] }
            return items.compactMap { key, value -> Choice? in
                guard let title = JSONFields.text(value), seen.insert(key).inserted else { return nil }
                return Choice(key, title)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
    func optionsFor(_ field: String) -> [Choice] {
        if field.hasSuffix("_net") || field.hasSuffix(".network") { return networks }
        if field.hasSuffix("_port") || field.hasSuffix(".port") { return ports }
        return options[field] ?? []
    }
    func label(_ field: String, _ value: String) -> String {
        if value.isEmpty {
            if field == "interface" { return "All interfaces" }
            if field.contains("port") { return "Any port" }
            return "None"
        }
        if Self.booleans.contains(field) { return value == "1" ? "On" : "Off" }
        return value.csv.map { id in
            optionsFor(field).first { $0.id == id }?.name ?? id
        }.joined(separator: ", ")
    }
    func key(_ field: String, matching suggestion: String) -> String? {
        optionsFor(field).first {
            $0.id.caseInsensitiveCompare(suggestion) == .orderedSame
                || $0.name.caseInsensitiveCompare(suggestion) == .orderedSame
        }?.id
    }
    static let booleans: Set<String> = [
        "enabled", "disabled", "quick", "log", "interfacenot", "source_not", "destination_not", "allowopts",
        "disablereplyto", "nosync", "nopfsync", "tcpflags_any", "addptr", "counters", "nordr", "source.not",
        "destination.not", "staticnatport", "nonat", "received-on-not", "match-local-tag-not", "gateway_not",
        "floating", "natreflection_enable", "nxdomain",
    ]
    static let multiple: Set<String> = [
        "interface", "categories", "icmptype", "icmp6type", "tcpflags1", "tcpflags2", "content", "source_net",
        "destination_net", "source.network", "destination.network",
    ]
    /// Values the user types, never picks.
    static let open: Set<String> = ["content", "lists", "allowlists", "blocklists", "wildcards", "source_nets"]
    static func many(_ resource: Resource) -> Set<String> {
        resource == .blocklist ? open.union(["type"]) : multiple
    }
    static func title(_ field: String, in resource: Resource) -> String {
        if resource == .forward && field == "source.network" { return "Source address or network" }
        if resource == .forward && field == "destination.network" { return "Destination address or network" }
        return resource == .blocklist && field == "type" ? "Lists" : title(field)
    }
    static func title(_ field: String) -> String {
        let names = [
            "description": "Description", "descr": "Description", "source_net": "Source",
            "destination_net": "Destination", "ipprotocol": "IP version", "protocol": "Protocol", "action": "Action",
            "sequence": "Sequence", "quick": "Stop on match", "log": "Log matches", "statetype": "State tracking",
            "statetimeout": "State timeout", "source_not": "Invert source", "destination_not": "Invert destination",
            "interfacenot": "Invert interfaces", "allowopts": "Allow IP options", "nosync": "Skip configuration sync",
            "nopfsync": "Skip state sync", "sched": "Schedule", "icmp6type": "ICMPv6 types", "icmptype": "ICMP types",
            "disablereplyto": "Disable reply-to", "replyto": "Reply-to", "shaper1": "Traffic shaper",
            "shaper2": "Reverse shaper", "rr": "Record type", "addptr": "Create reverse record",
            "server": "Address or target", "ttl": "TTL", "nordr": "No redirection", "target": "Redirect to",
            "local-port": "Redirect port", "natreflection": "NAT reflection", "tcpflags1": "TCP flags",
            "tcpflags2": "TCP flag mask", "set-prio": "Set priority", "prio": "Priority", "tagged": "Match tag",
            "divert-to": "Divert to", "mac": "MAC", "ip": "IP address", "uuid": "UUID", "mtu": "MTU",
            "max": "Maximum states", "max-src-nodes": "Maximum sources", "max-src-states": "Maximum states per source",
            "max-src-conn": "Maximum connections per source", "max-src-conn-rate": "New connections per source",
            "max-src-conn-rates": "Counted over seconds", "overload": "Overload table",
            "adaptivestart": "Adaptive timeout start", "adaptiveend": "Adaptive timeout end",
            "set-prio-low": "Set priority for low delay", "tag": "Set tag", "tos": "TOS / DSCP",
            "state-policy": "State policy", "intf": "Interface ID", "intf_description": "Interface", "if": "Interface ID",
            "if_descr": "Interface", "if_name": "Interface", "hwaddr": "Hardware address", "macaddr": "Hardware address",
            "mac_info": "Vendor", "src": "Source", "srcport": "Source port", "dst": "Destination",
            "dstport": "Destination port", "dir": "Direction", "protoname": "Protocol", "ttl_seconds": "TTL",
            "addr4": "IPv4 address", "addr6": "IPv6 address", "ipv4": "IPv4 address", "ipv6": "IPv6 address",
            "delay": "Latency", "stddev": "Jitter", "id": "ID", "__timestamp__": "Time",
            "is_automatic": "Automatic", "source_port": "Source port", "destination_port": "Destination port",
            "lists": "Lists from the web", "allowlists": "Never block", "blocklists": "Also block",
            "wildcards": "Also block with subdomains", "source_nets": "Only for networks", "cache_ttl": "Cache time",
            "nxdomain": "Answer “not found”",
        ]
        if let name = names[field] { return name }
        let words = field.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

extension String {
    /// Lower case, except for abbreviations such as DHCP.
    var midSentence: String {
        split(separator: " ").map { $0 == $0.uppercased() ? String($0) : $0.lowercased() }.joined(separator: " ")
    }
    /// First letter in upper case, the rest as it was.
    var sentence: String { prefix(1).uppercased() + dropFirst() }
    var csv: [String] { split(separator: ",").map { String($0).clean }.filter { !$0.isEmpty } }
    var numeric: Bool { !isEmpty && utf8.allSatisfy { (48...57).contains($0) } }
}

enum Intent: String, Sendable, Codable {
    case add = "Add"
    case edit = "Edit"
    case enable = "Enable"
    case disable = "Disable"
    case duplicate = "Duplicate"
    case remove = "Delete"
    case log = "Change logging"
    var creating: Bool { self == .add || self == .duplicate }
    var requestedEnabled: Bool? {
        switch self {
        case .enable: true
        case .disable: false
        default: nil
        }
    }
    var direct: Bool { [.enable, .disable, .remove, .log].contains(self) }
}

struct EditRequest: Identifiable {
    let id = UUID()
    var resource: Resource = .rule
    var intent: Intent = .add
    var row: Row = [:]
    var seed: Row = [:]
    var legacySource: Row?
    /// Every seeded choice must exist on the firewall. A rule that silently falls back to another interface would be dangerous.
    var exact = false
    /// Set when an AI filled in the values. Holds its reason, shown during the review.
    var proposed: String?
}
extension EditRequest: Codable {
    /// Without the ID: a request that is read back later is a new one.
    enum CodingKeys: CodingKey { case resource, intent, row, seed, legacySource, exact, proposed }
}

struct Change: Sendable {
    let resource: Resource
    let intent: Intent
    let uuid: String?
    let schema: FormSchema
    let original: Row
    var fields: Row
    private(set) var listedLANRule: DefaultLANRule?
    // Use the saved rule and the list snapshot, never the editable description.
    var protectedLANRule: DefaultLANRule? {
        guard resource == .rule, !intent.creating else { return nil }
        return original.defaultLANRule ?? listedLANRule
    }
    var title: String { resource.title(fields) }
    var headline: String { intent.rawValue + " " + resource.rawValue }
    var payload: Row {
        if intent == .remove { return [:] }
        if intent == .enable || intent == .disable { return [resource.enabledKey: fields[resource.enabledKey] ?? ""] }
        if intent == .log { return ["log": fields["log"] ?? "0"] }
        return fields.filter { key, value in
            guard schema.values[key] != nil, !FormSchema.excluded.contains(key), JSONFields.visible(key) else {
                return false
            }
            if resource == .alias
                && ![
                    "enabled", "name", "type", "description", "content", "counters", "categories", "proto", "interface",
                ].contains(key)
            {
                return false
            }
            if resource == .host && key == "aliases" { return false }
            if intent.creating {
                let explicit = [
                    "enabled", "disabled", "action", "interface", "sequence", "ipprotocol", "direction", "protocol",
                    "source_net", "destination_net", "quick", "log", "name", "type", "rr",
                ]
                return value != schema.values[key] || (explicit.contains(key) && !value.isEmpty)
            }
            return value != original[key]
        }
    }
    var displayKeys: [String] {
        let order = [
            "enabled", "disabled", "description", "descr", "name", "action", "interface", "direction", "ipprotocol",
            "protocol", "source_net", "source_port", "destination_net", "destination_port", "sequence", "quick", "log",
        ]
        let keys = payload.keys.filter {
            !intent.creating || order.contains($0) || fields[$0] != schema.values[$0] || resource != .rule
        }
        return order.filter(keys.contains) + keys.filter { !order.contains($0) }.sorted()
    }
    func errors() -> [String] {
        if !intent.creating && UUID(uuidString: uuid ?? "") == nil { return ["This record has no editable ID."] }
        if intent == .remove { return [] }
        if payload.isEmpty { return ["Make a change before continuing."] }
        if intent.direct { return [] }
        if resource == .host {
            return fields.firstValue("domain").clean.isEmpty ? ["Enter a DNS domain."] : []
        }
        if resource == .blocklist {
            var failures: [String] = []
            if fields.firstValue("description").clean.isEmpty { failures.append("Name the blocklist.") }
            if ["type", "lists", "blocklists", "wildcards"].allSatisfy({ fields.firstValue($0).csv.isEmpty }) {
                failures.append("Choose at least one list, or enter a website to block.")
            }
            return failures
        }
        if resource == .alias {
            var failures: [String] = []
            if fields.firstValue("name").range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) == nil {
                failures.append(
                    "Use letters, digits and underscores for the alias name. Start with a letter or underscore.")
            }
            if fields.firstValue("content").csv.isEmpty { failures.append("Enter at least one alias member.") }
            if !["host", "port", "network", "mac", "networkgroup"].contains(fields["type"]) {
                failures.append("Choose a supported alias type.")
            }
            return failures
        }
        guard resource == .rule else { return [] }
        var issues: [String] = []
        if intent.creating && fields.firstValue("description").clean.isEmpty {
            issues.append("Name the rule so you can find it later.")
        }
        if let seq = fields["sequence"], !seq.numeric || !(1...999999).contains(Int(seq) ?? 0) {
            issues.append("Sequence must be between 1 and 999999.")
        }
        for key in ["action", "ipprotocol", "direction", "protocol"] {
            if fields.firstValue(key).isEmpty { issues.append("Choose a " + FormSchema.title(key).lowercased() + ".") }
        }
        if fields.flag("interfacenot") && fields.firstValue("interface").isEmpty {
            issues.append("Choose an interface to exclude.")
        }
        let proto = fields.firstValue("protocol").lowercased()
        for endpoint in ["source", "destination"] {
            let name = endpoint.capitalized
            let addresses = fields.firstValue(endpoint + "_net").csv
            if addresses.isEmpty { issues.append("Choose a \(endpoint) or enter Any.") }
            if addresses.contains("any") && (addresses.count > 1 || fields.flag(endpoint + "_not")) {
                issues.append("\(name) cannot combine Any with exclusions or other addresses.")
            }
            for value in addresses {
                if ["any", "(self)"].contains(value) || schema.networks.contains(where: { $0.id == value }) {
                    continue
                }
                if !intent.creating && original[endpoint + "_net"] == fields[endpoint + "_net"]
                    && original["ipprotocol"] == fields["ipprotocol"]
                {
                    continue
                }
                if let family = Self.addressFamily(value) {
                    if (family == AF_INET && fields["ipprotocol"] == "inet6")
                        || (family == AF_INET6 && fields["ipprotocol"] == "inet")
                    {
                        issues.append("\(name) does not match the IP version.")
                    }
                } else if !schema.networks.isEmpty
                    || value.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) == nil
                {
                    issues.append("\(name) needs an IP, subnet or known alias.")
                }
            }
            let port = fields.firstValue(endpoint + "_port").clean
            if !port.isEmpty && port != "any" {
                if !["tcp", "udp", "tcp/udp", "sctp"].contains(proto) {
                    issues.append("Choose a transport protocol for the \(endpoint) port or clear the port.")
                }
                if !Self.validPort(port, options: schema.ports)
                    && (intent.creating || original[endpoint + "_port"] != port)
                {
                    issues.append("Check the \(endpoint) port. Use 1–65535, a range like 8000-8100 or a port alias.")
                }
            }
        }
        return issues
    }
    static func addressFamily(_ value: String) -> Int32? {
        let parts = value.components(separatedBy: "/")
        guard parts.count <= 2, !value.utf8.contains(0) else { return nil }
        var bytes = in6_addr()
        for family in [AF_INET, AF_INET6] {
            if inet_pton(family, parts[0], &bytes) == 1 {
                if parts.count == 2
                    && (!parts[1].numeric || !(0...(family == AF_INET ? 32 : 128)).contains(Int(parts[1]) ?? -1))
                {
                    return nil
                }
                return family
            }
        }
        return nil
    }
    static func validPort(_ value: String, options: [Choice]) -> Bool {
        if options.contains(where: { $0.id == value }) { return true }
        let parts = value.components(separatedBy: "-")
        guard parts.count < 3, parts.allSatisfy({ $0.numeric && (1...65535).contains(Int($0) ?? 0) }) else {
            return false
        }
        return parts.count == 1 || Int(parts[0])! <= Int(parts[1])!
    }
    func orderWarning(among rules: [Row]) -> String? {
        guard resource == .rule, intent != .remove, fields["interface"] == "lan",
            !fields.flag("interfacenot"), fields["direction"] == "in",
            ["block", "reject"].contains(fields["action"]), let sequence = Int(fields.firstValue("sequence"))
        else { return nil }
        for rule in rules {
            guard let name = rule.defaultLANRule, rule["uuid"] != uuid, rule.isEnabled, rule.flag("quick"),
                rule["action"] == "pass", rule["interface"] == "lan", rule["direction"] == "in",
                !rule.flag("interfacenot"), let earlier = Int(rule.firstValue("sequence")), earlier <= sequence
            else { continue }
            let family = fields.firstValue("ipprotocol")
            if ["inet", "inet6"].contains(family), ["inet", "inet6"].contains(rule["ipprotocol"]),
                rule["ipprotocol"] != family { continue }
            return "“\(name.rawValue)” has sequence \(earlier) and stops on match. It may allow traffic before this rule can block it. Check the rule order and test a new connection."
        }
        return nil
    }

    var warnings: [String] {
        var list: [String] = []
        if intent == .remove { list.append("This will delete the record. Any dependent settings may be affected.") }
        if resource == .host && intent == .remove { list.append("OPNsense also deletes linked host aliases.") }
        if resource == .blocklist && intent != .remove && fields.isEnabled {
            list.append(
                "This works for devices that use this firewall for DNS. If a website stops working, add it to “Never block”.")
        }
        if resource == .alias && !intent.creating && original["name"] != fields["name"] {
            list.append("Renaming this alias may update existing references across the firewall.")
        }
        if resource == .rule {
            if fields.firstValue("interface").csv.count != 1 || fields.flag("interfacenot") {
                list.append("This floating rule can affect multiple interfaces, including management traffic.")
            }
            if fields["action"] == "pass" && fields["source_net"] == "any" && fields["destination_net"] == "any"
                && fields.isEnabled
            {
                list.append("This rule allows traffic from any source to any destination within its scope.")
            }
            if fields["action"] != "pass" && fields.isEnabled
                && fields.firstValue("destination_net", "destination") != ""
            {
                list.append("Check that this rule leaves your administration connection reachable.")
            }
            if fields["action"] == "pass" && (intent == .disable || intent == .remove) {
                list.append("Access that depends on this allow rule may stop working.")
            }
        }
        return list
    }
}
