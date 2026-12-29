import SwiftUI

struct MainContent: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    /// A tab shows its own section, whichever one is active.
    var fixed: SectionID?
    @FocusState private var searching: Bool
    @Environment(\.handset) private var handset
    var id: SectionID { fixed ?? ui.section }
    #if os(macOS)
        static let searchPlace = SearchFieldPlacement.toolbar
    #else
        static let searchPlace = SearchFieldPlacement.navigationBarDrawer(displayMode: .always)
    #endif
    var body: some View {
        content.modifier(Measured())
    }
    @ViewBuilder var content: some View {
        #if os(iOS)
            if id.filterable && !handset {
                // The system leaves its own search field out on the inside screen of an iPhone Duo.
                page.safeAreaBar(edge: .top) {
                    FilterField(hint: "Filter " + id.rawValue.midSentence, text: Bindable(ui).query)
                        .focused($searching)
                }
                .onChange(of: ui.findRequest) { searching = true }
                .onChange(of: ui.inspected) { searching = false }
            } else {
                standard
            }
        #else
            standard
        #endif
    }
    @ViewBuilder private var standard: some View {
        if id.filterable {
            page.searchable(text: Bindable(ui).query, placement: Self.searchPlace, prompt: "Filter " + id.rawValue.midSentence)
                .searchFocused($searching)
                .onChange(of: ui.findRequest) { searching = true }
        } else {
            page
        }
    }
    var page: some View { Page(id: id) }
}

#if os(iOS)
    private struct FilterField: View {
        @Environment(\.narrow) private var narrow
        let hint: String
        @Binding var text: String
        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.dim).accessibilityHidden(true)
                TextField(hint, text: $text).textFieldStyle(.plain).technical().submitLabel(.search)
                if !text.isEmpty {
                    Button("Clear filter", systemImage: "xmark.circle.fill") { text = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.dim)
                        .frame(width: 34, height: 44).contentShape(Rectangle())
                }
            }
            .padding(.leading, 15).padding(.trailing, 8).frame(minHeight: 44)
            .glazed(.regular, in: .capsule, fill: OLED.control)
            .padding(.horizontal, narrow ? 16 : 24).padding(.top, 6).padding(.bottom, 4)
        }
    }
#endif

private struct Page: View {
    /// Leaves the last row clear of the assistant's button.
    static let foot: CGFloat = 84
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @Environment(\.narrow) private var narrow
    let id: SectionID
    var gutter: CGFloat { narrow ? 16 : 24 }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.error.isEmpty && id != .overview || model.issues[id] != nil && id != .tunnels {
                    Adaptive {
                        Notice(
                            message: (model.issues[id] ?? model.error)
                                + (model.rows[id] != nil ? " Showing the last successful reading." : ""),
                            icon: "exclamationmark.triangle.fill", tint: .amber)
                        Button("Try again") { Task { await model.reload() } }.buttonStyle(Quiet()).wideOnPhone()
                            .disabled(model.fetching)
                    }
                }
                if let kind = id.resource, let reason = model.editRestriction(kind), model.issues[id] == nil {
                    Notice(message: reason, icon: "lock.fill", tint: .amber)
                }
                if model.pageBlocked(id) {
                    Button("Check API access in Settings") { ui.sheet = .settings }.buttonStyle(Quiet())
                } else if id.hasAPI && id != .overview && id != .tunnels && model.rows[id] == nil {
                    if model.issues[id] == nil && model.error.isEmpty { LoadingRows() }
                } else {
                    switch id {
                    case .overview: Overview()
                    case .rules: RuleList()
                    case .system: SystemView()
                    case .activity: ActivityView()
                    case .tunnels: VPNView()
                    case .limits: LimitsView()
                    default: ResourcesList(section: id)
                    }
                }
            }.gutter(gutter).padding(.bottom, Self.foot).padding(.top, 10).frame(maxWidth: 1480)
                .frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .refreshable { await model.reload() }
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            if narrow {
                TitleFade(tone: model.health.level == .good ? .accent : model.health.tone, strength: 1, depth: 24)
            }
        }
        #endif
        .scrollEdgeEffectStyle(.soft, for: .top)
        .safeAreaBar(edge: .top) {
            if id == .rules {
                RuleTools().gutter(gutter).padding(.vertical, 8)
            } else if id == .logs {
                HStack {
                    GlassTabs(
                        items: [
                            .init(id: "", title: "All"), .init(id: "pass", title: "Passed"),
                            .init(id: "block", title: "Blocked"),
                        ], selection: Bindable(ui).logFilter, fill: narrow)
                    RowSpacer()
                }.gutter(gutter).padding(.vertical, 8)
            }
        }
        .id(id)
    }
}

/// Placeholder rows keep the layout steady while a section loads.
struct LoadingRows: View {
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { i in
                HStack(spacing: 14) {
                    IconBox(name: "circle", tint: .dim)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Loading a record").fontWeight(.semibold)
                        Text("Details of the record").smallText()
                    }
                    Spacer()
                    Text("Status").smallText()
                }.padding(Touch.size(14, 16))
                if i < 5 { Divider().padding(.leading, Touch.rowText).padding(.trailing, 16) }
            }
        }.redacted(reason: .placeholder).panel(0)
            .accessibilityElement(children: .ignore).accessibilityLabel("Loading")
    }
}

extension Monitor {
    func checkConnection() async {
        guard live else {
            print("No accessible connection")
            return
        }
        let api = API(profile)
        defer { api.session.invalidateAndCancel() }
        await readUpdate()
        await readVPN()
        print("Update state:", update.map { "\($0.state)" } ?? "not readable")
        await readLimits()
        print("Speed limits:", shaperIssue.isEmpty ? "\(shaper?.limits.count ?? 0), other shaper rules \(shaper?.foreign.count ?? 0)" : shaperIssue)
        print("VPN:", vpnIssue.isEmpty ? "\(vpn?.tunnels.count ?? 0) tunnels" : vpnIssue)
        print("Firmware", firmware, update?.headline ?? "", update?.checked ?? "")
        for section in SectionID.network {
            if rows[section] == nil { await refresh(only: [section]) }
            print(section.rawValue, rows[section].map { String($0.count) } ?? issues[section] ?? "Unavailable")
        }
        print("Usable traffic interfaces", interfaces.count)
        print(
            "Rule origins", Dictionary(grouping: rows[.rules] ?? [], by: { $0.origin.rawValue }).mapValues { $0.count })
        do {
            let legacy = try await api.legacyRules()
            let schema = try await PolicyClient(api: api).read(.rule)
            let supported = legacy.compactMap { try? LegacyExport.draft($0, schema: schema) }
            print(
                "Legacy drafts compatible", supported.count, "of", legacy.count, "disabled",
                legacy.filter { !$0.isEnabled }.count, "custom inventory", customRules.count)
        } catch { print("Legacy export", error.localizedDescription) }
        for kind in Resource.allCases {
            do {
                let form = try await PolicyClient(api: api).prepare(EditRequest(resource: kind))
                print(
                    kind.rawValue, "editor fields", form.fields.keys.sorted().joined(separator: ","), "interfaces",
                    form.schema.options["interface"]?.count ?? 0, "networks", form.schema.networks.count, "ports",
                    form.schema.ports.count)
                if kind == .rule {
                    print(
                        "Protocols",
                        ["TCP", "UDP", "TCP/UDP", "any"].compactMap { form.schema.key("protocol", matching: $0) })
                }
            } catch { print(kind.rawValue, error.localizedDescription) }
        }
    }
}
