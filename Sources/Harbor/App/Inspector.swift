import SwiftUI

struct Inspector: View {
    @Environment(Workspace.self) var ui
    @Environment(Monitor.self) var model
    let section: SectionID
    let row: Row
    var isPeer: Bool { [.devices, .leases, .logs].contains(section) }
    var source: String { row.firstValue("ip", "address", "src", "ip_address") }
    var rows: [(String, String)] {
        switch section {
        case .rules:
            return [
                ("Interface", model.displayInterface(row.ruleInterface)), ("Direction", direction),
                ("From", model.displayEndpoint(row, "source")), ("To", model.displayEndpoint(row, "destination")), ("Family", row.family),
                ("Protocol", row.firstValue("protocol", fallback: "Any").uppercased()),
                ("Action", row.field("action").capitalized), ("Logging", row.flag("log") ? "On" : "Off"),
            ]
        case .devices, .leases:
            return [
                ("Address", source), ("Hardware address", row.field("mac", "hwaddr", "hw_address")),
                ("Interface", row.field("intf_description", "if_descr", "if_name", "intf", "if")),
                ("Hostname", row.field("hostname")), ("Vendor", row.field("manufacturer", "mac_info")),
                ("Lease expires", section == .leases ? Format.date(row.field("expire", "expire_time")) : ""),
            ]
        case .interfaces:
            return [
                ("Device", row.field("device")), ("Address", row.field("addr4", "ipv4")),
                ("IPv6", row.field("addr6", "ipv6")), ("MTU", row.field("mtu")),
                ("Media", row.field("media", "link_type")), ("Hardware address", row.field("macaddr")),
            ]
        case .logs:
            return [
                ("Source", row.field("src")), ("Source port", row.field("srcport")), ("Destination", row.field("dst")),
                ("Destination port", row.field("dstport")), ("Interface", row.field("interface")),
                ("Direction", direction), ("Protocol", row.field("protoname").uppercased()),
                ("Time", row.field("__timestamp__")),
            ]
        case .gateways:
            return [
                ("Gateway", row.field("address")), ("Monitor", row.field("monitor")), ("Latency", row.field("delay")),
                ("Jitter", row.field("stddev")), ("Loss", row.field("loss")),
                ("State", row.field("status_translated", "status")),
            ]
        case .services:
            return [
                ("Purpose", row.field("description")), ("Process", row.field("name")),
                ("Status", row.flag("running") ? "Running" : "Stopped"),
                ("Controls", row.flag("locked") ? "Locked" : "Available"),
            ]
        case .aliases:
            return [
                ("Type", row.field("%type", "type").sentence), ("Notes", row.field("description")),
                ("Members", row.field("content", "current_items")),
            ]
        case .dns:
            return [
                ("Record", row.field("%rr", "rr")), ("Target", row.field("server", "txtdata", "mx")),
                ("TTL", row.field("ttl")), ("Notes", row.field("description")),
            ]
        case .blocklists:
            return [
                ("Lists", row.field("%type", "type")), ("Also block", row.field("blocklists")),
                ("Never block", row.field("allowlists")), ("Only for", row.field("source_nets")),
            ]
        case .nat, .outbound:
            return [
                ("Interface", model.displayInterface(row.ruleInterface)),
                ("Protocol", row.firstValue("protocol", fallback: "Any")), ("Source", model.displayEndpoint(row, "source")),
                ("Destination", model.displayEndpoint(row, "destination")), ("Target", row.field("target")),
                ("Target port", row.field("local-port", "target_port")),
            ]
        case .tunnels:
            return [
                ("Provider", row.field("provider")), ("Endpoint", row.field("endpoint", "remote_host")),
                ("State", row.field("status", "state")),
                ("Last handshake", row.field("latest-handshake", "connected_since")),
            ]
        default: return []
        }
    }
    var direction: String {
        ["in": "Inbound", "out": "Outbound", "any": "Both"][row.firstValue("direction", "dir")] ?? "—"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            actions.environment(\.tall, true)
            let items = rows.filter { !$0.1.isEmpty && $0.1 != "—" }
            VStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { i in
                    if i > 0 { Divider().padding(.horizontal, Touch.size(0, 16)) }
                    CopyLine(label: items[i].0, value: items[i].1)
                }
            }.panel(Touch.on ? 0 : 6, radius: 16)
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    let keys = row.keys.sorted().filter {
                        !(row[$0]?.isEmpty ?? true) && !$0.hasPrefix("%") && $0 != "harbor_export"
                    }
                    ForEach(keys, id: \.self) { key in
                        if key != keys.first { Divider() }
                        HStack(alignment: .top, spacing: 12) {
                            Text(FormSchema.title(key)).smallText().frame(width: Touch.size(92, 116), alignment: .leading)
                            Text(row[key] ?? "").font(.ui(12)).textSelection(.enabled)
                                .multilineTextAlignment(Touch.on ? .trailing : .leading)
                                .frame(maxWidth: .infinity, alignment: Touch.on ? .trailing : .leading)
                        }
                    }
                }.padding(.top, 12)
            } label: {
                Text("All fields").foregroundStyle(Touch.on ? Color.ink : Color.primary)
            }.panel(14, radius: 16)
        }
    }
    @ViewBuilder var actions: some View {
        if isPeer && Change.addressFamily(source) != nil {
            VStack(spacing: 8) {
                wide("Create rule", "plus", main: true) {
                    ui.new(.rule, seed: row.ruleSeed(section: section, interfaces: model.rows[.interfaces] ?? []))
                }.disabled(model.editRestriction(.rule) != nil)
                HStack(spacing: 8) {
                    if section != .logs {
                        wide("Activity", "waveform.path.ecg") { ui.go(.logs, query: source) }
                    }
                    wide(Touch.on ? "Rules" : "Find rules", "shield") { ui.go(.rules, query: source) }
                }
                if section != .logs && (try? model.home(of: source)) != nil {
                    let limit = model.limit(source)
                    wide(limit.map { "Speed limit: " + ($0.enabled ? $0.short : "paused") } ?? "Limit speed", SectionID.limits.icon) {
                        ui.sheet = .limit(model.limiting(source))
                    }.disabled(model.readOnly)
                }
            }
        } else if let resource = section.resource, resource.editable(row) {
            VStack(spacing: 8) {
                if !Touch.on || section == .aliases { edit(resource).disabled(model.editRestriction(resource) != nil) }
                HStack(spacing: 8) {
                    if Touch.on && section != .aliases { edit(resource).disabled(model.editRestriction(resource) != nil) }
                    wide(row.isEnabled ? "Disable" : "Enable", "power") {
                        ui.edit(EditRequest(resource: resource, intent: row.isEnabled ? .disable : .enable, row: row))
                    }.disabled(model.editRestriction(resource) != nil)
                    if section == .aliases {
                        wide(Touch.on ? "Rules" : "Find rules", "shield") { ui.go(.rules, query: row.field("name")) }
                    }
                }
            }
        } else if section == .services && !row.flag("locked") {
            HStack(spacing: 8) {
                ForEach(ServiceAction.available(for: row)) { action in
                    wide(action.rawValue.capitalized, action.icon) { ui.sheet = .service(row, action) }.disabled(model.readOnly)
                }
            }
        } else if section == .interfaces {
            HStack(spacing: 8) {
                wide("New rule", "plus", main: true) {
                    ui.new(.rule, seed: ["interface": row.field("identifier")])
                }.disabled(model.editRestriction(.rule) != nil)
                wide("Traffic", "chart.xyaxis.line") {
                    model.selectInterface(row.field("device"))
                    ui.go(.overview)
                }
            }
        }
    }
    func edit(_ resource: Resource) -> some View {
        wide("Edit", "pencil", main: true) { ui.edit(EditRequest(resource: resource, intent: .edit, row: row)) }
    }
    @ViewBuilder func wide(_ title: String, _ icon: String, main: Bool = false, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) { Label(title, systemImage: icon).lineLimit(1).frame(maxWidth: .infinity) }
        if main { button.buttonStyle(Primary()) } else { button.buttonStyle(Quiet()) }
    }
}

/// A labelled value that copies on click.
struct CopyLine: View {
    let label: String
    let value: String
    @State private var over = false
    @State private var copied = false
    var body: some View {
        Button {
            Clipboard.copy(value)
            copied = true
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label).smallText()
                Spacer(minLength: 6)
                Text(value).font(.ui(12.5, .medium)).monospacedDigit().multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                if copied || !Touch.on {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.ui(10))
                        .foregroundStyle(copied ? Color.lime : Color.dim).opacity(over || copied ? 1 : 0)
                        .accessibilityLabel(copied ? "Copied" : "")
                }
            }.padding(.horizontal, Touch.size(8, 16)).padding(.vertical, Touch.size(10, 13)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over = $0 }.help("Copy \(label.lowercased())")
            .accessibilityHint("Copies this value")
            #if os(iOS)
            .contextMenu { Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(value) } }
            .sensoryFeedback(.success, trigger: copied) { _, now in now }
            #endif
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
    }
}

extension Dictionary where Key == String, Value == String {
    func ruleSeed(section: SectionID, interfaces: [Row]) -> Row {
        let address = firstValue("ip", "address", "src", "ip_address")
        var seed = [
            "source_net": address, "description": "Traffic from " + (section == .logs ? address : section.title(self)),
            "ipprotocol": address.contains(":") ? "inet6" : "inet",
        ]
        let label = firstValue("interface", "intf_description", "if_descr")
        if let match = interfaces.first(where: {
            ($0["device"] == self["intf"] && self["intf"] != nil) || $0["description"] == label || $0["device"] == label
        }) {
            seed["interface"] = match["identifier"]
        }
        if section == .logs {
            seed["direction"] = self["dir"]
            seed["destination_net"] = self["dst"]
            if ["tcp", "udp"].contains(firstValue("protoname").lowercased()) {
                seed["protocol"] = self["protoname"]
                seed["destination_port"] = self["dstport"]
            }
        }
        return seed
    }
}
