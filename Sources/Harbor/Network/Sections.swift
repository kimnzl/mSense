import Foundation

enum SectionID: String, CaseIterable, Identifiable, Sendable, Codable {
    case overview = "Overview"
    case interfaces = "Interfaces"
    case gateways = "Gateways"
    case devices = "Devices"
    case rules = "Firewall Rules"
    case aliases = "Aliases"
    case nat = "Port Forwards"
    case outbound = "Outbound NAT"
    case logs = "Live Log"
    case limits = "Speed Limits"
    case leases = "DHCP Leases"
    case dns = "DNS Overrides"
    case blocklists = "DNS Blocklists"
    case services = "Services"
    case tunnels = "VPN"
    case system = "System"
    case activity = "Change History"
    case console = "OPNsense Console"
    var id: Self { self }
    static let groups: [(String, [Self])] = [
        ("Network", [.overview, .interfaces, .gateways, .devices]),
        ("Firewall", [.rules, .aliases, .nat, .outbound, .logs, .limits]),
        ("Services", [.leases, .dns, .blocklists, .tunnels, .services]),
        ("Management", [.system, .activity, .console]),
    ]

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .interfaces: return "cable.connector.horizontal"
        case .gateways: return "network"
        case .devices: return "desktopcomputer"
        case .rules: return "shield.lefthalf.filled"
        case .aliases: return "tag"
        case .nat: return "arrow.triangle.turn.up.right.diamond"
        case .outbound: return "arrow.up.forward.square"
        case .logs: return "waveform.path.ecg"
        case .leases: return "clock.arrow.circlepath"
        case .limits: return "gauge.with.dots.needle.33percent"
        case .dns: return "globe"
        case .blocklists: return "hand.raised"
        case .services: return "gearshape.2"
        case .tunnels: return "lock.shield"
        case .system: return "server.rack"
        case .activity: return "list.bullet.clipboard"
        case .console: return "macwindow"
        }
    }

    var path: String {
        switch self {
        case .overview: return "diagnostics/interface/getInterfaceStatistics"
        case .interfaces: return "interfaces/overview/interfacesInfo"
        case .gateways: return "routes/gateway/status"
        case .devices: return "diagnostics/interface/getArp"
        case .rules: return "firewall/filter/searchRule"
        case .aliases: return "firewall/alias/searchItem"
        case .nat: return "firewall/d_nat/searchRule"
        case .outbound: return "firewall/source_nat/searchRule"
        case .logs: return "diagnostics/firewall/log"
        case .leases: return "dnsmasq/leases/search"
        case .dns: return "unbound/settings/searchHostOverride"
        case .blocklists: return "unbound/settings/searchDnsbl"
        case .tunnels: return "wireguard/service/show"
        case .services: return "core/service/search"
        case .system: return "diagnostics/system/systemTime"
        case .activity, .console, .limits: return ""
        }
    }
    var filterable: Bool { ![.overview, .system, .activity, .console, .tunnels, .limits].contains(self) }
    var hasAPI: Bool { !path.isEmpty }
    static let network = allCases.filter(\.hasAPI)
    static let primary: [Self] = [.overview, .interfaces, .devices, .gateways, .rules, .services, .system]
    var subtitle: String {
        switch self {
        case .overview: return "Health and activity"
        case .interfaces: return "Links, addresses and live traffic"
        case .gateways: return "Availability, latency and packet loss"
        case .devices: return "Recently seen on your network"
        case .rules: return "What’s allowed and what’s blocked"
        case .aliases: return "Reusable groups of hosts and ports"
        case .nat: return "Inbound port mappings"
        case .outbound: return "Source address translation"
        case .logs: return "Latest 300 filter events"
        case .leases: return "From Dnsmasq and Kea"
        case .limits: return "How fast a device may go"
        case .dns: return "Local host records"
        case .blocklists: return "Ads, trackers and unwanted websites"
        case .services: return "Background services"
        case .tunnels: return "WireGuard and OpenVPN"
        case .system: return "Appliance and software"
        case .activity: return "Recent actions on this device"
        case .console: return "Full management interface"
        }
    }
}

typealias Object = [String: Any]
extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
extension Dictionary where Key == String, Value == String {
    func firstValue(_ keys: String..., fallback: String = "") -> String {
        for key in keys { if let v = self[key], !v.isEmpty { return v } }
        return fallback
    }
    func flag(_ name: String) -> Bool { ["1", "true", "yes", "on"].contains(self[name]?.lowercased() ?? "") }
    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            values.contains { $0.localizedCaseInsensitiveContains(String(term)) }
        }
    }
}

enum JSONFields {
    static let hidden: Set<String> = [
        "password", "passwd", "secret", "key", "privatekey", "publickey", "pubkey", "privkey", "presharedkey", "token",
        "username", "config", "authorization", "apikey", "apisecret",
    ]
    static func visible(_ name: String) -> Bool {
        let key = name.lowercased().filter(\.isLetter)
        return !hidden.contains(key)
            && !["password", "secret", "privatekey", "presharedkey", "token"].contains(where: key.hasSuffix)
    }
    static func text(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let items = v as? [String] { return items.joined(separator: ", ") }
        if let items = v as? [NSNumber] { return items.map(\.stringValue).joined(separator: ", ") }
        return nil
    }
    static func row(_ object: Object, section: SectionID) -> Row {
        var result: Row = [:]
        for (key, value) in object where visible(key) {
            if key.hasPrefix("alias_meta_"), let items = value as? [Object] {
                let labels = items.compactMap { $0["%value"] as? String }
                if !labels.isEmpty { result["%" + key.dropFirst(11)] = labels.joined(separator: ", ") }
            } else if let string = text(value) {
                result[key] = string
            } else if section == .interfaces, let array = value as? [Object] {
                result[key] = array.compactMap { $0["ipaddr"] as? String ?? $0["address"] as? String }.joined(
                    separator: ", ")
            } else if section == .rules, key == "category_colors", let cats = value as? [Object] {
                result["categories_display"] = cats.compactMap { $0["name"] as? String }.joined(separator: ", ")
            }
        }
        if section == .aliases, !["host", "port", "network", "mac", "networkgroup"].contains(result["type"]) {
            // URL aliases may include embedded credentials or bearer tokens.
            result["content"] = nil
        }
        return result
    }
}
