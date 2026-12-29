import SwiftUI

struct RuleTools: View {
    @Environment(\.narrow) private var narrow
    @Environment(Workspace.self) var ui
    @Environment(Monitor.self) var model
    var rules: [Row] { model.rules(for: ui.ruleFilter) }
    var groups: [String] { ["Custom", "All", "Managed", "Legacy", "Automatic", "Disabled"] }
    var interfaces: [String] { Set(rules.flatMap { $0.ruleInterface.csv.map { model.displayInterface($0) } }).sorted() }
    func tabs(bare: Bool = false) -> some View {
        GlassTabs(
            items: groups.map { name in
                .init(
                    id: name, title: name == "Custom" ? "My rules" : name == "All" ? "Run order" : name,
                    count: model.rules(for: name).filter { Self.matches($0, group: name) }.count)
            },
            selection: Binding(
                get: { ui.ruleFilter },
                set: {
                    ui.ruleFilter = $0
                    ui.interface = ""
                }), bare: bare)
    }
    /// Tabs that scroll inside their capsule, with the filter beside them.
    var strip: some View {
        HStack(spacing: 8) {
            ScrollViewReader { page in
                ScrollView(.horizontal) { tabs(bare: true) }.scrollIndicators(.never)
                    .task(id: ui.ruleFilter) {
                        // The strip settles into its new width first.
                        try? await Task.sleep(for: .milliseconds(60))
                        withAnimation { page.scrollTo(ui.ruleFilter, anchor: .center) }
                    }
            }
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 28)
                }
            }
            .clipShape(.capsule).glazed(.regular, in: .capsule, fill: OLED.control)
            filters
        }
    }
    var body: some View {
        if narrow {
            strip
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    tabs()
                    Spacer(minLength: 0)
                    filters
                }
                if Touch.on {
                    strip
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        tabs()
                        filters
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView(.horizontal) { tabs() }.scrollIndicators(.never)
                        filters
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    /// The list already shows a migration card when older rules are present.
    var offersMigration: Bool {
        ui.ruleFilter != "Automatic" && rules.contains { $0.origin == .legacy || $0.origin == .linked }
    }
    var filtering: Bool { !ui.interface.isEmpty || !ui.decision.isEmpty }
    var filters: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Network", selection: Bindable(ui).interface) {
                    Text("All networks").tag("")
                    ForEach(interfaces, id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.inline)
                Picker("Action", selection: Bindable(ui).decision) {
                    Text("All actions").tag("")
                    ForEach(["pass", "block", "reject", "match"], id: \.self) { Text($0.capitalized).tag($0) }
                }.pickerStyle(.inline)
            } label: {
                Label(
                    filtering
                        ? [ui.interface, ui.decision.capitalized].filter { !$0.isEmpty }.joined(separator: " · ")
                        : "Filter", systemImage: "line.3.horizontal.decrease")
                    .labelStyle(FilterLabel(iconOnly: Touch.on, active: filtering))
            }.menuGlass(round: Touch.on).fixedSize()
                .accessibilityLabel("Filter").help("Filter by network or action")
            if filtering || !ui.query.isEmpty {
                Button("Clear filters", systemImage: "xmark") {
                    ui.interface = ""
                    ui.decision = ""
                    ui.query = ""
                }.labelStyle(.iconOnly).roundGlass().controlSize(.large)
                    .help("Clear filters")
            }
            if !narrow && (model.migrationPending || model.hasRecovery || !offersMigration) { Button(
                model.migrationPending ? "Resume migration" : model.hasRecovery ? "Recovery" : "Migrate",
                systemImage: "arrow.left.arrow.right"
            ) { ui.sheet = .migration }.buttonStyle(Quiet()).fixedSize().help("Bring older rules into mSense") }
        }
    }
    static func matches(_ row: Row, group: String) -> Bool {
        if group == "All" { return true }
        if group == "Custom" { return row.origin != .automatic || row.firstValue("uuid").hasPrefix("forward-") }
        if group == "Disabled" { return !row.isEnabled }
        if group == "Legacy" { return [.legacy, .linked].contains(row.origin) }
        return row.origin.rawValue == group
    }
}

struct FilterLabel: LabelStyle {
    var iconOnly: Bool
    var active: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon.foregroundStyle(active ? Color.accent : Color.ink)
        } else {
            Label { configuration.title } icon: { configuration.icon }
        }
    }
}

struct RuleList: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    var all: [Row] { model.rules(for: ui.ruleFilter) }
    var filtered: [Row] {
        all.filter { row in
            RuleTools.matches(row, group: ui.ruleFilter) && (ui.decision.isEmpty || row["action"] == ui.decision)
                && (ui.interface.isEmpty
                    || row.ruleInterface.csv.map { model.displayInterface($0) }.contains(ui.interface))
                && (row.matches(ui.query)
                    || model.displayInterface(row.ruleInterface).localizedCaseInsensitiveContains(ui.query)
                    || model.displayEndpoint(row, "source").localizedCaseInsensitiveContains(ui.query)
                    || model.displayEndpoint(row, "destination").localizedCaseInsensitiveContains(ui.query))
        }
    }
    var body: some View {
        let list = filtered
        VStack(spacing: 14) {
            if model.migrationPending {
                Adaptive {
                    Notice(message:"Migration in progress. Finish or recover it before editing. Staged copies may appear alongside your originals.",icon:"clock.arrow.circlepath",tint:.amber)
                    Button("Resume"){ui.sheet = .migration}.buttonStyle(Quiet()).wideOnPhone()
                }
            } else if all.contains(where: { $0.origin == .legacy || $0.origin == .linked }) && ui.ruleFilter != "Automatic" {
                Adaptive {
                    HStack(spacing: Touch.size(12, 14)) {
                    IconBox(name: "rectangle.on.rectangle", tint: .ice, size: Touch.size(32, 36))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ui.ruleFilter == "All" ? "Rules in the order they run" : "Bring saved rules into mSense").fontWeight(
                            .semibold)
                        Text(
                            ui.ruleFilter == "All"
                                ? "This feed can omit saved legacy entries. See Legacy for their inventory."
                                : "Review the full set, including disabled rules. Migration starts with a read-only check."
                        ).smallText()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    }
                    Button("Review migration") { ui.sheet = .migration }.buttonStyle(Quiet()).wideOnPhone()
                }.panel(14)
            }
            LazyVStack(spacing: 0) {
                if list.isEmpty {
                    EmptyCard(
                        image: "shield",
                        title: ui.ruleFilter == "Managed" && model.managed.isEmpty
                            ? "No managed rules yet" : "No rules to display",
                        hint: ui.ruleFilter == "Managed"
                            ? "Use New rule to create your first API-managed rule."
                            : "Choose Run order to include automatic rules, or create a new rule.")
                    if ui.ruleFilter == "Managed" {
                        Button("New rule", systemImage: "plus") { ui.new(.rule) }.disabled(model.editRestriction(.rule) != nil).buttonStyle(Primary()).padding(
                            .bottom, 24)
                    }
                }
                ForEach(list.indices, id: \.self) { i in
                    if i > 0 { Divider().padding(.leading, Touch.rowText).padding(.trailing, 16) }
                    PolicyRow(row: list[i])
                }
            }.padding(.vertical, 6).panel(0)
        }
    }
}

struct PolicyRow: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @Environment(\.compact) var compact
    @Environment(\.narrow) var narrow
    let row: Row
    var selected: Bool {
        guard let item = ui.inspected, item.section == .rules else { return false }
        return item.isSame(row)
    }
    var managed: Bool { row.origin == .managed }
    var color: Color { Self.color(row) }
    var symbol: String { Self.symbol(row) }
    static func color(_ row: Row) -> Color {
        row["action"] == "pass" ? .lime : row["action"] == "block" ? .coral : row["action"] == "reject" ? .amber : .dim
    }
    static func symbol(_ row: Row) -> String {
        row["action"] == "pass"
            ? "checkmark" : row["action"] == "block" ? "nosign" : row["action"] == "reject" ? "xmark" : "circle"
    }
    var action: String { row.firstValue("action", fallback: "System").capitalized }
    var source: String { model.displayEndpoint(row, "source") }
    var destination: String { model.displayEndpoint(row, "destination") }
    var protocolName: String {
        let name = row.firstValue("%protocol", "protocol", fallback: "any").uppercased()
        return row.family + (name == "ANY" ? "" : " " + name)
    }
    var flow: some View {
        HStack(spacing: 7) {
            endpoint(source)
            Image(systemName: "arrow.right").font(.ui(10, .bold)).foregroundStyle(color)
            endpoint(destination)
            if narrow && row.flag("log") {
                Image(systemName: "list.bullet.rectangle").font(.ui(12)).foregroundStyle(Color.dim)
                    .accessibilityLabel("Logged")
            }
        }
    }
    func endpoint(_ name: String) -> some View {
        Text(name).font(.ui(12, .medium)).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 9).padding(.vertical, 4).background(Color.dim.opacity(0.12), in: Capsule())
    }
    func edit(_ intent: Intent) { ui.edit(intent, row, pending: model.migrationPending) }
    var menu: some View { RuleMenu(row: row) }
    var body: some View {
        RowHover(selected: selected) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 12) {
                    Button {
                        if managed && !Touch.on && model.editRestriction(.rule) == nil { edit(.edit) } else { ui.inspect(.rules, row) }
                    } label: {
                        label
                    }.buttonStyle(.plain).help(tooltip)
                    control.frame(width: Touch.size(62, 64), alignment: Touch.on ? .trailing : .center)
                        .disabled(managed && !model.migrationPending && (model.editRestriction(.rule) != nil || model.writing))
                    if !narrow {
                        Menu { menu } label: { Image(systemName: "ellipsis").frame(width: 22, height: 24) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 24)
                            .help("Rule actions")
                    }
                }
                if narrow {
                    // An empty control column on the right would only squeeze the addresses.
                    flow.padding(.leading, 50).opacity(row.isEnabled ? 1 : 0.6)
                        .onTapGesture { ui.inspect(.rules, row) }
                }
            }
        }.contextMenu { menu }
    }
    var tooltip: String {
        row.ruleTitle + (managed ? " · Sequence " + row.field("sequence") : "") + " · " + source + " → " + destination
    }
    var label: some View {
        HStack(spacing: 14) {
            IconBox(name: symbol, tint: row.isEnabled ? color : .dim, size: 36)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(row.ruleTitle).font(.ui(13.5, .semibold)).lineLimit(1)
                    // On a phone the switch, lock or Review button already says this, and names need the room.
                    if !row.isEnabled && !(narrow && managed) { Badge(title: "Off", tone: .dim) }
                    if !managed && !narrow { Badge(title: model.linkedForward(row) == nil ? row.origin.rawValue : "Linked", tone: .ice) }
                }.frame(minHeight: 20)
                if narrow { summary } else { facts }
                if compact && !narrow { flow }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !compact && !narrow { flow.frame(maxWidth: .infinity, alignment: .leading) }
        }.opacity(row.isEnabled ? 1 : 0.6).contentShape(Rectangle())
    }
    var way: String {
        ["in": "into", "out": "out of", "any": "in and out of"][row.firstValue("direction", fallback: "in")] ?? "on"
    }
    var facts: some View {
        HStack(spacing: 5) {
            Text(action).foregroundStyle(color).fontWeight(.semibold)
            Text(way)
            Text(model.displayInterface(row.ruleInterface)).fontWeight(.medium)
            Text("·")
            Text(protocolName)
            if row.flag("log") {
                Image(systemName: "list.bullet.rectangle").help("Logging enabled").accessibilityLabel("Logged")
            }
        }.font(.ui(12)).foregroundStyle(Color.dim).lineLimit(1)
    }
    /// The same facts as one sentence.
    var summary: some View {
        let verb = Text(action).foregroundStyle(color).fontWeight(.semibold)
        // The protocol moves to its own line when both do not fit.
        let place = " " + way + " " + model.displayInterface(row.ruleInterface)
        return ViewThatFits(in: .horizontal) {
            Text("\(verb)\(place) · \(protocolName)")
            VStack(alignment: .leading, spacing: 2) {
                Text("\(verb)\(place)")
                Text(protocolName)
            }
        }.font(.ui(12)).foregroundStyle(Color.dim).lineLimit(1)
    }
    @ViewBuilder var control: some View {
        if let owner = model.linkedForward(row) {
            ForwardToggle(row: owner)
        } else if managed && model.migrationPending {
            Button("Resume") { ui.sheet = .migration }.buttonStyle(.plain).foregroundStyle(Color.amber)
        } else if managed {
            Toggle("Enabled", isOn: Binding(get: { row.isEnabled }, set: { edit($0 ? .enable : .disable) }))
                .toggleStyle(HarborSwitch(compact: true)).help("Review state change")
        } else if row.origin == .legacy || row.origin == .linked {
            Button("Review") { ui.reviewMigration(row) }.buttonStyle(.plain).fixedSize()
                .font(.ui(12, .medium)).foregroundStyle(Color.accent)
        } else {
            Image(systemName: "lock.fill").foregroundStyle(Color.dim).help("Read-only rule")
                .accessibilityLabel("Automatic, read-only")
        }
    }
}

extension Workspace {
    func edit(_ intent: Intent, _ row: Row, pending: Bool) {
        if pending { sheet = .migration } else { edit(EditRequest(intent: intent, row: row)) }
    }
}

struct RuleMenu: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    let row: Row
    var managed: Bool { row.origin == .managed }
    func edit(_ intent: Intent) { ui.edit(intent, row, pending: model.migrationPending) }
    @ViewBuilder var body: some View {
        if let owner = model.linkedForward(row) {
            Button(owner.isEnabled ? "Disable both" : "Enable both", systemImage: "link") {
                ui.edit(EditRequest(resource: .forward, intent: owner.isEnabled ? .disable : .enable, row: owner))
            }.disabled(model.editRestriction(.forward) != nil || model.migrationPending)
            Button("Inspect port forward", systemImage: "info.circle") { ui.inspect(.nat, owner) }
        } else if managed {
            Group {
                Button("Edit rule", systemImage: "pencil") { edit(.edit) }
                Button(row.isEnabled ? "Disable" : "Enable", systemImage: "power") {
                    edit(row.isEnabled ? .disable : .enable)
                }
                Button(row.flag("log") ? "Stop logging" : "Log matches", systemImage: "list.bullet.rectangle") {
                    edit(.log)
                }
                Button("Duplicate", systemImage: "plus.square.on.square") { edit(.duplicate) }
            }.disabled(model.editRestriction(.rule) != nil)
        } else if row.origin == .legacy {
            Button("Review migration",systemImage:"arrow.left.arrow.right.square"){ui.reviewMigration(row)}
            if row.flag("harbor_export") {
                Button("Copy to native draft", systemImage: "doc.on.doc") { ui.edit(EditRequest(legacySource: row)) }.disabled(model.editRestriction(.rule) != nil)
            }
            Button("Open legacy editor", systemImage: "macwindow") {
                ui.openLegacyRule(row, interfaces: model.rows[.interfaces] ?? [])
            }
        } else if row.origin == .linked {
            Button("Review NAT reference",systemImage:"link"){ui.reviewMigration(row)}
            Button("Port forwards",systemImage:"arrow.triangle.turn.up.right.diamond"){ui.go(.nat)}
        }
        if ui.inspected == nil {
            Button("Inspect rule", systemImage: "info.circle") { ui.inspect(.rules, row) }
        }
        Button("View matching logs", systemImage: "waveform.path.ecg") {
            ui.go(.logs, query: row.firstValue("description", "descr", "uuid"))
        }
        if managed {
            Divider()
            Button("Delete rule", systemImage: "trash", role: .destructive) { edit(.remove) }.disabled(model.editRestriction(.rule) != nil)
        }
    }
}
