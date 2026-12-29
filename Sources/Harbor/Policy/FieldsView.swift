import SwiftUI

struct RuleSentence: View {
    let change: Change
    var fields: Row { change.fields }
    var body: some View {
        HStack(spacing: 12) {
            IconBox(
                name: fields["action"] == "pass" ? "checkmark.shield.fill" : "shield.slash.fill",
                tint: fields["action"] == "pass" ? .lime : .coral, size: 39)
            VStack(alignment: .leading, spacing: 5) {
                Text(sentence).font(.ui(13, .semibold)).fixedSize(horizontal: false, vertical: true)
                if change.startsDisabled {
                    Text("This rule will be saved disabled and won’t affect traffic.")
                        .font(.ui(13, .semibold)).foregroundStyle(Color.amber)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("After saving, use the switch in Firewall Rules to enable the rule when you’re ready.")
                        .font(.ui(12)).fixedSize(horizontal: false, vertical: true)
                } else if fields.isEnabled {
                    Text(fields.flag("quick") ? "First match decides" : "Continue evaluating rules").smallText()
                } else {
                    Text("Disabled · won’t affect traffic until enabled").smallText()
                }
            }
            Spacer(minLength: 0)
        }.panel(14)
    }
    var sentence: String {
        let s = change.schema
        func network(_ key: String) -> String {
            let site = s.label(key + "_net", fields.firstValue(key + "_net", fallback: "any"))
            let port = fields.firstValue(key + "_port")
            return (fields.flag(key + "_not") ? "all except " : "") + site + (port.isEmpty ? "" : " port " + port)
        }
        let action = fields.firstValue("action", fallback: "match").capitalized
        let direction =
            ["in": "inbound", "out": "outbound", "any": "both directions"][fields.firstValue("direction")] ?? ""
        let proto =
            fields.firstValue("protocol").lowercased() == "any" ? "traffic" : fields.firstValue("protocol").uppercased()
        let iface =
            (fields.flag("interfacenot") ? "all except " : "") + s.label("interface", fields.firstValue("interface"))
        return
            "\(action) \(direction) \(fields.family) \(proto) on \(iface) from \(network("source")) to \(network("destination"))."
    }
}

struct FieldsView: View {
    @Environment(Monitor.self) var model
    @Environment(\.narrow) private var narrow
    @State private var multipleFields = Set<String>()
    @State private var initialized = false
    @Binding var change: Change
    @Binding var page: Int
    @State private var advancedSearch = ""
    var schema: FormSchema { change.schema }
    var kind: Resource { change.resource }
    var fields: Row { change.fields }
    var gutter: CGFloat { narrow ? 16 : 22 }
    let primary = [
        "description", "enabled", "action", "interface", "direction", "ipprotocol", "protocol", "source_net",
        "source_port", "destination_net", "destination_port", "source_not", "destination_not", "quick", "log",
        "sequence", "interfacenot",
    ]
    let groups: [(String, [String])] = [
        (
            "Routing",
            [
                "gateway", "replyto", "disablereplyto", "received-on", "received-on-not", "sched", "categories",
                "divert-to",
            ]
        ),
        (
            "State handling",
            [
                "statetype", "state-policy", "statetimeout", "nosync", "nopfsync", "allowopts", "udp-first",
                "udp-multiple", "udp-single",
            ]
        ),
        (
            "Limits",
            [
                "max", "max-src-nodes", "max-src-states", "max-src-conn", "max-src-conn-rate", "max-src-conn-rates",
                "overload", "adaptivestart", "adaptiveend",
            ]
        ),
        (
            "Packet matching",
            ["icmptype", "icmp6type", "tos", "tcpflags_any", "tcpflags1", "tcpflags2", "tag", "tagged"]
        ),
        ("Traffic shaping", ["shaper1", "shaper2", "prio", "set-prio", "set-prio-low"]),
    ]
    var body: some View {
        VStack(spacing: 0) {
            if kind == .rule && !narrow { header.padding(.horizontal, gutter).padding(.top, 12).padding(.bottom, 3) }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if kind == .rule && narrow { header }
                    if Touch.on && page == 0 { enabledCard }
                    if kind == .rule {
                        if page == 0 { basic } else { advanced }
                    } else {
                        other
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, gutter).padding(.vertical, 14)
            }.id(narrow ? 0 : page)
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
        }.onAppear {
            guard !initialized else { return }
            initialized = true
            multipleFields = Set(schema.many.filter { fields[$0]?.csv.count ?? 0 > 1 })
        }
    }
    /// On the Mac this switch sits in the title bar.
    var enabledCard: some View {
        Toggle(
            isOn: Binding(
                get: { fields.isEnabled },
                set: { change.fields[kind.enabledKey] = (kind == .forward ? !$0 : $0) ? "1" : "0" })
        ) { Text("Enabled").fontWeight(.medium) }.panel(16)
    }
    var header: some View {
        VStack(spacing: 10) {
            RuleSentence(change: change)
            HStack(spacing: 12) {
                GlassTabs(
                    items: [.init(id: 0, title: "Rule"), .init(id: 1, title: "Advanced")], selection: $page, fill: narrow)
                RowSpacer()
                if change.intent == .add {
                    Menu {
                        ForEach(["DNS to firewall", "HTTPS", "Block source"], id: \.self) { label in
                            Button(label) {
                                template(label)
                                page = 0
                            }
                        }
                    } label: {
                        Label("Start from a template", systemImage: "sparkles").labelStyle(TemplateLabel(iconOnly: narrow))
                    }.menuGlass(round: narrow).fixedSize()
                        .accessibilityLabel("Start from a template")
                }
            }
        }
    }
    @ViewBuilder var basic: some View {
        VStack(alignment: .leading, spacing: Touch.size(10, 14)) {
            Adaptive(alignment: .top, spacing: 14) {
                field("description", placeholder: "Give this rule a name")
                field("sequence").frame(width: narrow ? nil : 110).help("Lower values run first within the same priority group.")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Action").font(Touch.on ? .ui(12.5, .medium) : .body.weight(.medium))
                if narrow { choices } else { Adaptive(spacing: 9) {
                    ForEach(schema.optionsFor("action")) { option in
                        let selected = fields["action"] == option.id
                        let tone: Color = option.id == "pass" ? .lime : option.id == "block" ? .coral : .amber
                        Button {
                            change.fields["action"] = option.id
                        } label: {
                            HStack(spacing: 9) {
                                Image(
                                    systemName: option.id == "pass"
                                        ? "checkmark" : option.id == "block" ? "nosign" : "xmark"
                                ).font(.ui(17, .semibold)).frame(width: 24)
                                    .foregroundStyle(selected ? tone : .dim)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(option.name).fontWeight(.semibold)
                                    Text(
                                        [
                                            "pass": "Allow traffic", "block": "Drop silently",
                                            "reject": "Send a refusal",
                                        ][option.id] ?? option.name
                                    ).smallText().lineLimit(1)
                                }
                                Spacer(minLength: 2)
                            }.padding(10).background(
                                selected ? tone.opacity(0.14) : Color.soft.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(selected ? tone : .hair.opacity(0.8), lineWidth: selected ? 1.5 : 1))
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                } }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .leading), count: narrow ? 2 : 4), spacing: narrow ? 12 : nil) {
                field("interface")
                field("direction")
                field("ipprotocol")
                field("protocol")
            }
            if narrow { Divider() }
            Adaptive(spacing: 18) {
                flag("log")
                flag("quick")
                flag("interfacenot")
            }
        }.panel(16)
        VStack(alignment: .leading, spacing: 11) {
            ForEach(["source", "destination"], id: \.self) { key in
                Adaptive(alignment: .top, spacing: 14) {
                    field(key + "_net", placeholder: "IP, network or alias")
                    field(key + "_port", placeholder: "Any port").frame(width: narrow ? nil : 158)
                    flag(key + "_not", label: narrow ? "Match everything except this " + key : "Invert").frame(width: narrow ? nil : Touch.size(73, 112)).padding(.top, narrow ? 0 : Touch.size(27, 34))
                    if narrow && key == "source" { Divider() }
                }
            }
            Text(
                "Use an address, a CIDR network or an alias. Separate networks with commas. For port ranges use 8000-8100."
            ).smallText().fixedSize(horizontal: false, vertical: true)
        }.panel(16)
        Text(
            "Lower sequence numbers run earlier within the same priority group. Multiple or empty interfaces create a floating rule."
        ).smallText().fixedSize(horizontal: false, vertical: true)
    }
    /// Three equal tiles, with what the chosen one does written underneath.
    var choices: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(schema.optionsFor("action")) { option in
                    let selected = fields["action"] == option.id
                    let tone: Color = option.id == "pass" ? .lime : option.id == "block" ? .coral : .amber
                    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                    Button { change.fields["action"] = option.id } label: {
                        VStack(spacing: 5) {
                            Image(systemName: option.id == "pass" ? "checkmark" : option.id == "block" ? "nosign" : "xmark")
                                .font(.ui(17, .semibold)).foregroundStyle(selected ? tone : .dim).frame(height: 22)
                            Text(option.name).font(.ui(13, .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }.padding(.vertical, 10).padding(.horizontal, 4).frame(maxWidth: .infinity)
                            .background(selected ? tone.opacity(0.14) : .soft, in: shape)
                            .overlay(
                                shape.strokeBorder(selected ? tone : .hair.opacity(0.8), lineWidth: selected ? 1.5 : 1))
                            .contentShape(shape)
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(
                [
                    "pass": "Allows matching traffic.", "block": "Drops matching traffic silently.",
                    "reject": "Refuses matching traffic and tells the sender.",
                ][fields.firstValue("action")] ?? "Marks matching traffic for later rules."
            ).smallText()
        }
    }
    @ViewBuilder var advanced: some View {
        SearchBox(text: $advancedSearch, hint: "Find an advanced field")
        let grouped = Set(groups.flatMap { $0.1 } + primary)
        let other = schema.values.keys.filter { !grouped.contains($0) }.sorted()
        let sections = groups + [("Additional options", other)]
        ForEach(sections.indices, id: \.self) { i in
            let keys = sections[i].1.filter {
                schema.values[$0] != nil
                    && (advancedSearch.isEmpty || FormSchema.title($0).localizedCaseInsensitiveContains(advancedSearch)
                        || $0.localizedCaseInsensitiveContains(advancedSearch))
            }
            if !keys.isEmpty { fieldsGroup(sections[i].0, keys: keys) }
        }
    }
    @ViewBuilder var other: some View {
        let ordered = [
            "name", "type", "hostname", "domain", "rr", "server", "ttl", "addptr", "description", "descr", "interface",
            "sequence", "ipprotocol", "protocol", "source.network", "source.port", "destination.network",
            "destination.port", "target", "local-port", "log",
        ]
        let hidden = ["disabled", "enabled", "content", "aliases"]
        let shown = ordered.filter { schema.values[$0] != nil }
        let rest = schema.values.keys.filter { !ordered.contains($0) && !hidden.contains($0) }.sorted()
        // On iPhone and iPad the sheet title already says what this is.
        fieldsGroup(Touch.on ? "" : kind.rawValue.capitalized, keys: shown)
        if kind == .alias {
            VStack(alignment: .leading, spacing: 8) {
                Text("Members").titleFont(14)
                Text("Enter one address, network, port or alias per line.").smallText()
                TextEditor(
                    text: Binding(
                        get: { fields.firstValue("content").replacingOccurrences(of: ",", with: "\n") },
                        set: { change.fields["content"] = $0.replacingOccurrences(of: "\n", with: ",") })
                )
                .technical().font(.body.monospaced()).scrollContentBackground(.hidden).padding(9).frame(minHeight: 120)
                .fieldSurface()
            }.panel(16)
        } else if !rest.isEmpty {
            fieldsGroup("Additional options", keys: rest)
        }
    }
    func fieldsGroup(_ label: String, keys: [String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !label.isEmpty { Text(label).titleFont(15) }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .leading), count: narrow ? 1 : 2), alignment: .leading, spacing: 14
            ) {
                ForEach(keys, id: \.self) { key in field(key) }
            }
        }.panel(16)
    }
    func flag(_ key: String, label: String? = nil) -> some View {
        Toggle(
            label ?? FormSchema.title(key),
            isOn: Binding(get: { fields.flag(key) }, set: { change.fields[key] = $0 ? "1" : "0" })
        ).font(.ui(Touch.size(12, 12.5)))
    }
    /// "LAN network" next to a field that holds the raw value "lan".
    func meaning(_ key: String, _ value: String) -> String {
        guard Touch.on, key.hasSuffix("_net") || key.hasSuffix(".network"), !value.isEmpty else { return "" }
        let name = schema.label(key, value)
        return name.caseInsensitiveCompare(value) == .orderedSame ? "" : name
    }
    @ViewBuilder func field(_ key: String, placeholder: String = "") -> some View {
        if FormSchema.booleans.contains(key) {
            flag(key)
        } else {
            let items = schema.optionsFor(key).filter { item in
                kind != .alias || key != "type" || ["host", "network", "port", "mac", "networkgroup"].contains(item.id)
            }
            let value = fields[key] ?? ""
            let free =
                key.hasSuffix("_net") || key.hasSuffix("_port") || key.hasSuffix(".network") || key.hasSuffix(".port")
            let multiple = multipleFields.contains(key)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(FormSchema.title(key, in: kind)).font(.ui(12.5, .medium)).lineLimit(1)
                    if !meaning(key, value).isEmpty {
                        Spacer(minLength: 8)
                        Text(meaning(key, value)).smallText().lineLimit(1)
                    }
                }
                HStack(spacing: 4) {
                    if free || items.isEmpty {
                        TextField(
                            placeholder, text: Binding(get: { fields[key] ?? "" }, set: { change.fields[key] = $0 })
                        ).textFieldStyle(.plain).modifier(EntryKind(text: ["description", "descr"].contains(key)))
                            .accessibilityLabel(FormSchema.title(key, in: kind))
                    }
                    if !items.isEmpty {
                        Menu {
                            if schema.many.contains(key) {
                                Toggle(
                                    "Select multiple",
                                    isOn: Binding(
                                        get: { multipleFields.contains(key) },
                                        set: { enabled in
                                            if enabled {
                                                multipleFields.insert(key)
                                            } else {
                                                multipleFields.remove(key)
                                            }
                                        }))
                                Divider()
                            }
                            if !["action", "direction", "protocol", "ipprotocol", "statetype", "type", "rr"].contains(
                                key)
                            {
                                Button(
                                    key == "interface" ? "All interfaces" : (key.hasSuffix("_net") ? "Any" : "Clear")
                                ) { change.fields[key] = key.hasSuffix("_net") ? "any" : "" }
                                Divider()
                            }
                            if key.hasSuffix("_net") && !(model.rows[.devices] ?? []).isEmpty {
                                Menu("Known devices") {
                                    let peers = (model.rows[.devices] ?? []).filter { !$0.firstValue("ip").isEmpty }
                                    ForEach(peers.indices, id: \.self) { i in
                                        let ip = peers[i].field("ip")
                                        Button(
                                            peers[i].firstValue("hostname", "manufacturer", fallback: "Device")
                                                + "  ·  " + ip
                                        ) {
                                            choose(key, ip, multiple: multiple, free: free)
                                        }
                                    }
                                }
                                Divider()
                            }
                            if key == "protocol" {
                                ForEach(["any", "TCP", "UDP", "TCP/UDP", "ICMP"], id: \.self) { p in
                                    if let selected = schema.key(key, matching: p) {
                                        Button(p.uppercased()) { change.fields[key] = selected }
                                    }
                                }
                                Divider()
                            }
                            ForEach(items) { item in
                                let chosen = value.csv.contains(item.id)
                                Button {
                                    choose(key, item.id, multiple: multiple, free: free)
                                } label: {
                                    if chosen { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                                }
                            }
                        } label: {
                            HStack {
                                if !free {
                                    Text(schema.label(key, value)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(Color.dim)
                            }.contentShape(Rectangle())
                        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(
                            horizontal: free, vertical: true
                        ).help(schema.label(key, value))
                            .accessibilityLabel(free ? "Suggestions" : schema.label(key, value))
                    }
                }.padding(.horizontal, Touch.size(10, 13)).frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: Touch.size(32, 44)).fieldSurface()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    func choose(_ key: String, _ id: String, multiple: Bool, free: Bool) {
        let existing = change.fields.firstValue(key).csv
        if multiple && !id.isEmpty && id != "any" {
            var set = existing.filter { $0 != "any" && $0 != id }
            if !existing.contains(id) { set.append(id) }
            change.fields[key] = set.isEmpty && free ? "any" : set.joined(separator: ",")
        } else {
            change.fields[key] = id
        }
    }
    func template(_ title: String) {
        let block = title == "Block source"
        let dns = title == "DNS to firewall"
        let proto = dns ? "TCP/UDP" : (block ? "any" : "TCP")
        let network = fields.firstValue("interface")
        var values = [
            "description": title, "action": block ? "block" : "pass",
            "protocol": schema.key("protocol", matching: proto) ?? proto, "destination_net": dns ? "(self)" : "any",
            "destination_port": dns ? "53" : block ? "" : "443", "source_port": "", "log": block ? "1" : "0",
            "enabled": "0", "destination_not": "0", "source_not": "0",
        ]
        if requestSourceMissing {
            values["source_net"] = block ? "" : schema.networks.first(where: { $0.id == network })?.id ?? "any"
        }
        change.fields.merge(values) { _, new in new }
    }
    var requestSourceMissing: Bool {
        fields.firstValue("source_net") == "any" || fields.firstValue("source_net").isEmpty
    }
}

/// Names keep the usual keyboard help. Addresses, ports and numbers don't get autocorrected.
private struct TemplateLabel: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly { configuration.icon } else { Label { configuration.title } icon: { configuration.icon } }
    }
}
private struct EntryKind: ViewModifier {
    let text: Bool
    func body(content: Content) -> some View { if text { content } else { content.technical() } }
}
