import SwiftUI

extension SectionID {
    var resource: Resource? { Resource.allCases.first { $0.section == self } }
    func title(_ row: Row) -> String {
        if let resource { return resource.title(row) }
        switch self {
        case .devices: return row.field("hostname", "ip")
        case .leases: return row.field("hostname", "address", "ip", "ip_address")
        case .interfaces: return row.field("description", "identifier", "device")
        case .logs: return row.field("label", "reason", "action")
        case .tunnels: return row.field("name", "description", "common_name", "interface", "type", "provider")
        default: return row.field("name", "id", "description")
        }
    }
    func secondary(_ row: Row) -> String {
        switch self {
        case .devices: return row.field("manufacturer", "mac")
        case .leases: return row.field("hwaddr", "mac", "hw_address")
        case .gateways: return row.field("address", "gateway")
        case .interfaces: return [row.field("device"), row.field("media", "link_type")].joined(separator: " · ")
        case .services: return row.field("description")
        case .blocklists: return row.field("%source_nets", "source_nets") == "—" ? "All networks" : row.field("%source_nets", "source_nets")
        case .dns, .aliases: return row.firstValue("description", "type", "rr")
        case .nat, .outbound: return row.field("%interface", "interface")
        case .tunnels: return row.field("provider")
        case .rules: return row.endpoint("source") + " → " + row.endpoint("destination")
        default: return row.field("description")
        }
    }
    func middle(_ row: Row) -> (String, String) {
        switch self {
        case .devices: return (row.field("ip"), row.field("mac"))
        case .leases: return (row.field("address", "ip", "ip_address"), row.firstValue("if_descr", "if_name", "if"))
        case .interfaces: return (row.field("addr4", "ipv4", "addr6"), "MTU " + row.field("mtu"))
        case .gateways: return (row.field("delay", "rtt") + " latency", row.field("loss") + " loss")
        case .aliases: return (row.field("%type", "type").sentence, row.firstValue("content", "current_items"))
        case .dns: return (row.field("server", "txtdata", "mx"), row.field("%rr", "rr"))
        case .blocklists: return (row.field("%type", "type", "blocklists", "wildcards"), "")
        case .nat, .outbound:
            return (
                row.endpoint("source") + " → " + row.endpoint("destination"),
                row.firstValue("target", "target.network", "%protocol", "protocol")
            )
        case .tunnels:
            return (
                row.field("endpoint", "remote_host", "virtual_addr", "device", "if"),
                row.firstValue("latest-handshake", "connected_since")
            )
        default: return ("", "")
        }
    }
    func status(_ row: Row) -> (String, Color) {
        switch self {
        case .services: return row.flag("running") ? ("Running", .lime) : ("Stopped", .dim)
        case .devices: return row.flag("expired") ? ("Expired", .dim) : (row.field("intf_description", "intf"), .ice)
        case .leases: return (row.field("provider"), .ice)
        case .interfaces, .gateways, .tunnels:
            let value = row.firstValue("status_translated", "status", "state", "type", fallback: "Unknown")
            return (
                value.capitalized,
                ["online", "up", "active", "connected", "running"].contains(value.lowercased()) ? .lime : .amber
            )
        default:
            if row.flag("is_automatic") { return ("Automatic", .dim) }
            return row.isEnabled ? ("Enabled", .lime) : ("Disabled", .dim)
        }
    }
}
struct ResourcesList: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @Environment(\.compact) var compact
    @Environment(\.narrow) var narrow
    let section: SectionID
    /// The icon a record has in its list, on its own page and in the inspector.
    static func icon(_ section: SectionID, _ row: Row) -> (String, Color) {
        switch section {
        case .devices: (deviceIcon(row), .ice)
        case .rules: (PolicyRow.symbol(row), row.isEnabled ? PolicyRow.color(row) : .dim)
        case .gateways: (section.icon, Health.online(row) ? .lime : .amber)
        default: (section.icon, .accent)
        }
    }
    enum Order: String, CaseIterable { case firewall = "Firewall order", name = "Name", address = "Details", status = "Status" }
    @State private var order = Order.firewall
    var records: [Row] {
        let list = matching
        func key(_ row: Row) -> String {
            order == .name ? section.title(row) : order == .address ? middle(row).0 : section.status(row).0
        }
        guard order != .firewall else { return list }
        return list.map { (key($0), $0) }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }.map(\.1)
    }
    func secondary(_ row: Row) -> String {
        section == .nat || section == .outbound
            ? model.displayInterface(row.ruleInterface) : section.secondary(row)
    }
    func middle(_ row: Row) -> (String, String) { section.middle(row, model: model) }
    var matching: [Row] {
        (model.rows[section] ?? []).filter { row in
            (section != .logs || ui.logFilter.isEmpty || row["action"] == ui.logFilter) && row.matches(ui.query)
        }
    }
    var body: some View {
        let list = records
        VStack(alignment: .leading, spacing: 14) {
            if section == .interfaces { Traffic().panel(20) }
            if section == .logs { balance(list) }
            LazyVStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(section.count(list.count)).font(.ui(12, .semibold))
                        .foregroundStyle(Color.dim)
                    UpdatedTime(section: section)
                    Spacer()
                    if section != .logs {
                        Menu {
                            Picker("Sort by", selection: $order) {
                                ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.inline)
                        } label: {
                            Label(order == .firewall ? "Sort" : order.rawValue, systemImage: "arrow.up.arrow.down")
                                .font(.ui(12, .medium))
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                }.padding(.horizontal, 16).padding(.top, Touch.size(12, 14)).padding(.bottom, 6)
                if list.isEmpty {
                    EmptyCard(
                        image: section.icon, title: ui.query.isEmpty ? "Nothing here yet" : "No matches",
                        hint: ui.query.isEmpty
                            ? "No entries were returned for this view. Check Console for additional firewall settings."
                            : "Try a shorter search or clear the filters.")
                }
                ForEach(list.indices, id: \.self) { index in
                    let row = list[index]
                    if index > 0 { Divider().padding(.leading, section == .logs ? 16 : Touch.rowText).padding(.trailing, 16) }
                    RowHover(selected: isSelected(row)) {
                        HStack(spacing: 9) {
                            if section == .nat && Resource.forward.editable(row) {
                                ForwardToggle(row: row)
                            }
                            Button {
                                ui.inspect(section, row)
                            } label: {
                                if section == .logs { logRow(row) } else { standardRow(row) }
                            }.buttonStyle(.plain)
                            if section != .logs && !narrow {
                                Menu {
                                    ResourceMenu(section: section, row: row)
                                } label: {
                                    Image(systemName: "ellipsis").frame(width: 26, height: 26)
                                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            }
                        }
                    }.contextMenu { ResourceMenu(section: section, row: row) }
                }
            }.padding(.bottom, 6).panel(0)
        }
    }
    func isSelected(_ row: Row) -> Bool {
        guard let item = ui.inspected, item.section == section else { return false }
        return item.isSame(row)
    }
    /// How much of the visible traffic was let through.
    func balance(_ list: [Row]) -> some View {
        let passed = list.filter { $0["action"] == "pass" }.count
        let blocked = list.filter { $0["action"] == "block" }.count
        let total = max(1, passed + blocked)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 22) {
                tally(passed, "passed", .lime)
                tally(blocked, "blocked", .coral)
                Spacer()
                if !narrow { Text("Select an event to see details or draft a rule").smallText() }
            }
            if passed + blocked > 0 {
                GeometryReader { area in
                    HStack(spacing: 3) {
                        if passed > 0 {
                            Capsule().fill(Color.lime.gradient).frame(
                                width: max(6, (area.size.width - 3) * CGFloat(passed) / CGFloat(total)))
                        }
                        if blocked > 0 { Capsule().fill(Color.coral.gradient) }
                    }
                }.frame(height: 8).accessibilityHidden(true)
            }
        }.panel(16)
    }
    func tally(_ count: Int, _ label: String, _ tone: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(String(count)).font(.ui(24, .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(tone)
            Text(label).smallText()
        }
    }
    func standardRow(_ row: Row) -> some View {
        let state = section.status(row)
        let middle = self.middle(row)
        return HStack(spacing: 14) {
            IconBox(name: Self.icon(section, row).0, tint: Self.icon(section, row).1)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(section.title(row)).fontWeight(.semibold).lineLimit(1)
                    if section == .nat && row["pass"] == "rule" {
                        Image(systemName: "link").foregroundStyle(Color.ice).help("Linked firewall rule")
                    }
                }
                if narrow && section != .services && middle.0 != "—" {
                    Text(middle.0).font(.ui(13)).monospacedDigit().lineLimit(1).truncationMode(.middle)
                }
                if !["", "—"].contains(secondary(row)) { Text(secondary(row)).smallText().lineLimit(1) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if section != .services && !narrow {
                VStack(alignment: .leading, spacing: 4) {
                    Text(middle.0).monospacedDigit().lineLimit(1).truncationMode(.middle)
                    if !middle.1.isEmpty { Text(middle.1).smallText().lineLimit(1) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Badge(
                title: state.0, tone: state.1, icon: state.1 == .lime || state.1 == .amber ? "circle.fill" : nil
            ).fixedSize(horizontal: narrow, vertical: false).frame(width: narrow ? nil : compact ? 92 : 112, alignment: .trailing)
        }.contentShape(Rectangle())
    }
    /// A best guess from the hostname, used only as decoration.
    static func deviceIcon(_ row: Row) -> String {
        let name = (row.firstValue("hostname") + " " + row.firstValue("manufacturer")).lowercased()
        for (words, icon) in [
            (["iphone", "phone", "pixel", "galaxy"], "iphone"), (["ipad", "tablet"], "ipad"),
            (["macbook", "laptop", "thinkpad"], "laptopcomputer"), (["printer", "epson", "brother"], "printer"),
            (["appletv", "apple-tv", "living room tv", "roku", "chromecast"], "tv"),
            (["speaker", "sonos", "homepod"], "hifispeaker"), (["nas", "synology", "qnap", "server"], "externaldrive.connected.to.line.below"),
            (["hub", "homeassistant", "hue"], "homekit"), (["cam", "camera"], "video"),
        ] where words.contains(where: { word in
            word.count > 3 ? name.contains(word) : name.split(whereSeparator: { !$0.isLetter }).contains(Substring(word))
        }) { return icon }
        return "desktopcomputer"
    }
    @ViewBuilder func logRow(_ row: Row) -> some View {
        let stamp = row.firstValue("__timestamp__", "timestamp")
        if narrow {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Badge(title: row.field("action").capitalized, tone: row["action"] == "pass" ? .lime : .coral)
                    Text(row.field("interface") + " · " + row.field("protoname", "protonum").uppercased()).font(.ui(13, .semibold))
                    Spacer(minLength: 4)
                    Text(stamp).monospacedDigit().smallText()
                }.lineLimit(1)
                Text(
                    row.field("src") + " → " + row.field("dst")
                        + (row.firstValue("dstport").isEmpty ? "" : " · " + row.field("dstport"))
                ).font(.ui(13)).monospacedDigit().lineLimit(2)
                Text(row.field("label", "reason")).smallText().lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        } else {
        HStack(spacing: 12) {
            Badge(title: row.field("action").capitalized, tone: row["action"] == "pass" ? .lime : .coral).frame(
                width: 61, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.field("interface")).fontWeight(.semibold)
                Text(row.field("protoname", "protonum").uppercased()).smallText()
            }.frame(width: 90, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    row.field("src") + " → " + row.field("dst")
                        + (row.firstValue("dstport").isEmpty ? "" : " · " + row.field("dstport"))
                ).monospacedDigit().lineLimit(1).truncationMode(.middle)
                Text(row.field("label", "reason")).smallText().lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(stamp).monospacedDigit().smallText().lineLimit(compact ? 2 : 1)
                .frame(maxWidth: compact ? 84 : 165, alignment: .trailing)
        }.contentShape(Rectangle())
        }
    }
}

struct ResourceMenu: View {
    @Environment(Workspace.self) var ui
    @Environment(Monitor.self) var model
    let section: SectionID
    let row: Row
    var from: String { row.firstValue("ip", "address", "src", "ip_address") }
    func launch(_ resource: Resource, _ intent: Intent) {
        ui.edit(EditRequest(resource: resource, intent: intent, row: row))
    }
    @ViewBuilder var body: some View {
        if let resource = section.resource, resource.editable(row) {
            Group {
                Button("Edit", systemImage: "pencil") { launch(resource, .edit) }
                Button(row.isEnabled ? "Disable" : "Enable", systemImage: "power") {
                    launch(resource, row.isEnabled ? .disable : .enable)
                }
                Button("Duplicate", systemImage: "plus.square.on.square") { launch(resource, .duplicate) }
            }.disabled(model.editRestriction(resource) != nil)
            if section == .aliases {
                Button("Find rules using this alias", systemImage: "shield") { ui.go(.rules, query: row.firstValue("name")) }
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { launch(resource, .remove) }.disabled(model.editRestriction(resource) != nil)
        } else if section == .services && !row.flag("locked") {
            ForEach(ServiceAction.available(for: row)) { action in
                Button(action.rawValue.capitalized, systemImage: action.icon) { ui.sheet = .service(row, action) }.disabled(model.readOnly)
            }
        } else if [.devices, .logs, .leases].contains(section), Change.addressFamily(from) != nil {
            Button("Create rule for this address", systemImage: "plus") {
                ui.new(.rule, seed: row.ruleSeed(section: section, interfaces: model.rows[.interfaces] ?? []))
            }.disabled(model.editRestriction(.rule) != nil)
            if section != .logs && (try? model.home(of: from)) != nil {
                Button(model.limit(from) == nil ? "Limit speed" : "Change speed limit", systemImage: SectionID.limits.icon) {
                    ui.sheet = .limit(model.limiting(from))
                }.disabled(model.readOnly)
            }
            Button("Find rules for this address", systemImage: "shield") { ui.go(.rules, query: from) }
            Button("Find log events", systemImage: "waveform.path.ecg") { ui.go(.logs, query: from) }
            Button("Copy address", systemImage: "doc.on.doc") { Clipboard.copy(from) }
        } else if section == .interfaces {
            Button("Show traffic", systemImage: "chart.xyaxis.line") {
                model.selectInterface(row.field("device"))
                ui.go(.overview)
            }
            Button("New rule for interface", systemImage: "plus") {
                ui.new(.rule, seed: ["interface": row.field("identifier")])
            }.disabled(model.editRestriction(.rule) != nil)
            Button("Find interface rules", systemImage: "shield") {
                ui.go(.rules)
                ui.interface = row.field("description")
            }
        } else if section == .rules && [.legacy,.linked].contains(row.origin) {
            Button("Review migration", systemImage: "arrow.left.arrow.right.square"){ui.reviewMigration(row)}
            Button("Open legacy editor", systemImage: "macwindow") {
                ui.openLegacyRule(row, interfaces: model.rows[.interfaces] ?? [])
            }
        } else {
            Button("Open console", systemImage: "macwindow") { ui.console("/") }
        }
    }
}

extension SectionID {
    /// "8 devices"
    func count(_ total: Int) -> String {
        let noun =
            switch self {
            case .devices: "device"
            case .interfaces: "interface"
            case .gateways: "gateway"
            case .aliases: "alias"
            case .nat: "forward"
            case .outbound: "rule"
            case .logs: "event"
            case .leases: "lease"
            case .dns: "override"
            case .blocklists: "blocklist"
            case .services: "service"
            case .tunnels: "tunnel"
            default: "record"
            }
        return "\(total) " + (total == 1 ? noun : noun == "alias" ? "aliases" : noun + "s")
    }
}
extension ServiceAction {
    var icon: String { self == .stop ? "stop.fill" : self == .start ? "play.fill" : "arrow.clockwise" }
}
extension SectionID {
    /// The same as `middle(_:)`, with the interface names the user gave instead of `opt1`.
    @MainActor func middle(_ row: Row, model: Monitor) -> (String, String) {
        let plain = middle(row)
        guard [.rules, .nat, .outbound].contains(self) else { return plain }
        return (model.displayEndpoint(row, "source") + " → " + model.displayEndpoint(row, "destination"), plain.1)
    }
}
