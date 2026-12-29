#if os(iOS)
import SwiftUI

/// Tab layout for iPhone, a closed iPhone Duo and narrow iPad windows. Wider ones use the same split view as the Mac.
struct PhoneShell: View {
    enum Place: Hashable { case section(SectionID), more, search }
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    let browser: ConsoleSession
    @State private var place = Place.section(.overview)
    @State private var path: [SectionID] = []
    static let tabs: [SectionID] = [.overview, .rules, .devices]
    var body: some View {
        TabView(selection: Binding(get: { place }, set: pick)) {
            Tab("Overview", systemImage: SectionID.overview.icon, value: Place.section(.overview)) {
                NavigationStack { PhoneSection(id: .overview, browser: browser) }
            }
            Tab("Rules", systemImage: SectionID.rules.icon, value: Place.section(.rules)) {
                NavigationStack { PhoneSection(id: .rules, browser: browser) }
            }
            Tab("Devices", systemImage: SectionID.devices.icon, value: Place.section(.devices)) {
                NavigationStack { PhoneSection(id: .devices, browser: browser) }
            }
            Tab("More", systemImage: "ellipsis", value: Place.more) {
                NavigationStack(path: $path) {
                    PhoneMore().navigationDestination(for: SectionID.self) { PhoneSection(id: $0, browser: browser) }
                }
            }
            Tab(value: Place.search, role: .search) { PhoneSearch() }
        }
        .onAppear { follow() }
        .onChange(of: ui.reload) { follow() }
        .onChange(of: ui.palette, initial: true) {
            if ui.palette {
                ui.palette = false
                place = .search
            }
        }
    }
    /// Every navigation goes through `Workspace.go`, so shortcuts, search and buttons all land here.
    private func follow() {
        if Self.tabs.contains(ui.section) {
            place = .section(ui.section)
        } else {
            place = .more
            if path != [ui.section] { path = [ui.section] }
        }
    }
    private func pick(_ new: Place) {
        guard new != place else {
            if new == .more { path = [] }
            ui.inspected = nil
            return
        }
        switch new {
        case .section(let id): ui.go(id)
        case .more:
            if let last = path.last { ui.go(last) } else { place = .more }
        case .search: place = .search
        }
    }
}

struct PhoneSection: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    let id: SectionID
    let browser: ConsoleSession
    private var newItems: some View {
        ForEach(Resource.allCases, id: \.self) { item in
            Button("New " + item.rawValue, systemImage: item.section.icon) { ui.new(item) }
                .disabled(model.editRestriction(item) != nil)
        }
    }

    var body: some View {
        Group {
            if id == .console { ConsoleView(browser: browser) } else { MainContent(fixed: id) }
        }
        .background {
            Ambient(tone: model.health.level == .good ? .accent : model.health.tone).ignoresSafeArea()
        }
        .overlay(alignment: .bottomTrailing) { if id != .console { AIButton().padding(16) } }
        .navigationTitle(
            id == .overview ? (model.live ? model.applianceName : "mSense") : id == .rules ? "Rules" : id.rawValue)
        .toolbarTitleDisplayMode(PhoneShell.tabs.contains(id) ? .inlineLarge : .inline)
        .toolbar {
            if id == .overview || id.resource != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    let kind = id.resource ?? .rule
                    if model.editRestriction(kind) != nil {
                        Menu("New", systemImage: "plus") { newItems }.tint(Color.ink).disabled(model.readOnly)
                    } else {
                        Menu { newItems } label: {
                            Label("New " + kind.rawValue, systemImage: "plus")
                        } primaryAction: {
                            ui.new(kind)
                        }.tint(Color.ink)
                    }
                }
            }
            if id == .limits {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New speed limit", systemImage: "plus") { ui.sheet = .limit(LimitRequest()) }.tint(Color.ink).disabled(model.readOnly)
                }
            }
            if id == .tunnels {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Set up VPN", systemImage: "lock.shield") { ui.sheet = .vpn(.create) }
                        Button("Import file", systemImage: "square.and.arrow.down") { ui.sheet = .vpn(.bringIn) }
                    } label: {
                        Label("New VPN", systemImage: "plus")
                    }.tint(Color.ink).disabled(model.vpnBlocked)
                }
            }
            if id == .overview && model.live && model.firewalls.count > 1 {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { FirewallItems(model: model, ui: ui) } label: {
                        Label("Switch firewall", systemImage: "rectangle.stack")
                    }.tint(Color.ink)
                }
            }
            if id == .overview {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { ui.sheet = .settings }.tint(Color.ink)
                }
            }
        }
        .navigationDestination(
            item: Binding(
                get: { ui.section == id ? ui.inspected : nil }, set: { if ui.section == id { ui.inspected = $0 } })
        ) { item in
            InspectorPanel(pushed: item).titleFade(strength: 1)
                .background { Ambient().ignoresSafeArea() }
                .navigationTitle(item.section.single)
                .toolbarTitleDisplayMode(.inline)
        }
    }
}

/// Everything that isn't a tab.
struct PhoneMore: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    var body: some View {
        List {
            Section {
                Button { ui.sheet = .settings } label: {
                    HStack(spacing: 13) {
                        AppMark()
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.live ? model.applianceName : "Demo network").fontWeight(.semibold)
                                .foregroundStyle(Color.ink)
                            HStack(spacing: 6) {
                                Circle().fill(model.live ? model.health.tone : Color.amber).frame(width: 8, height: 8)
                                Text(model.live ? model.health.headline : "Sample data. Tap to connect.").smallText()
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Opens settings")
                ForEach(model.live ? model.firewalls.filter { $0.id != model.profile.id } : []) { item in
                    FirewallRow(item: item, lead: 34)
                }
            }.cardRow()
            Section {
                Button { ui.ask() } label: {
                    HStack(spacing: 13) {
                        ShieldTiles(width: 20).frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ask AI").foregroundStyle(Color.ink)
                            Text("Ask or describe a change").smallText()
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.cardRow()
            ForEach(SectionID.groups.indices, id: \.self) { index in
                Section(SectionID.groups[index].0) {
                    ForEach(SectionID.groups[index].1.filter { !PhoneShell.tabs.contains($0) }) { id in
                        line(id.rawValue, id.icon, issue: model.issues[id], update: id == .system && model.update?.available == true) { ui.go(id) }
                            .disabled(model.pageBlocked(id))
                    }
                    if index == 1 {
                        line("Rule Migration", "arrow.left.arrow.right") { ui.sheet = .migration }
                    }
                }.cardRow()
            }
            Section("mSense") {
                line("Settings", "gearshape") { ui.sheet = .settings }
                line("Pair with Your Mac", "laptopcomputer") { ui.sheet = .pairing }
                line("Alerts", "bell") { ui.sheet = .alerts }
                line("mSense Guide", "book") { ui.sheet = .about }
                line("Privacy Policy", "hand.raised") { ui.sheet = .privacy }
                Link(destination: URL(string: "https://docs.opnsense.org/manual.html")!) {
                    HStack {
                        Label("OPNsense Handbook", systemImage: "safari").labelStyle(MoreLabel())
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }.foregroundStyle(Color.ink)
            }.cardRow()
        }
        .contentMargins(.top, 10, for: .scrollContent)
        .titleFade(strength: 1).scrollContentBackground(.hidden).background { Ambient().ignoresSafeArea() }
        .navigationTitle("More").toolbarTitleDisplayMode(.inlineLarge)
    }
    func line(_ title: String, _ icon: String, issue: String? = nil, update: Bool = false, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack {
                Label(title, systemImage: icon).labelStyle(MoreLabel())
                Spacer()
                if issue != nil {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.amber)
                        .accessibilityLabel("Unavailable")
                }
                if update { Badge(title: "Update", tone: .ice) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Color.ink)
    }
}
private struct CardRow: ViewModifier {
    @AppStorage(Theme.key) private var style = Theme.standard
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let oled = dark && style == Theme.oled.rawValue
        content.listRowBackground(oled ? OLED.card : dark ? Color(white: 0.115) : Color.white.opacity(0.78))
            .listRowInsets(.horizontal, Touch.inset).listRowSeparatorTint(Color.primary.opacity(0.14))
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}
extension View {
    /// List rows with the margins and fill of the cards on the other pages.
    fileprivate func cardRow() -> some View { modifier(CardRow()) }
}
extension SectionID {
    /// The title above one record.
    var single: String {
        switch self {
        case .rules: "Rule"
        case .devices: "Device"
        case .interfaces: "Interface"
        case .gateways: "Gateway"
        case .aliases: "Alias"
        case .nat: "Port Forward"
        case .outbound: "Outbound NAT"
        case .logs: "Log Event"
        case .leases: "DHCP Lease"
        case .dns: "DNS Override"
        case .blocklists: "DNS Blocklist"
        case .services: "Service"
        default: rawValue
        }
    }
}
private struct MoreLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 13) {
            configuration.icon.foregroundStyle(Color.accent).symbolRenderingMode(.hierarchical).frame(width: 26, height: 22)
            configuration.title
        }
    }
}

/// Quick search as a tab.
struct PhoneSearch: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @State private var query = ""
    var body: some View {
        let items = QuickSearch.hits(query, model: model)
        NavigationStack {
            List {
                Section { ForEach(items.indices, id: \.self) { i in
                    let item = items[i]
                    Button { QuickSearch.open(item, ui: ui) } label: {
                        HStack(spacing: 13) {
                            Image(systemName: item.create ? "plus" : item.ask.isEmpty ? item.section.icon : "bubble.left")
                                .symbolRenderingMode(.hierarchical).foregroundStyle(Color.accent).frame(width: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).foregroundStyle(Color.ink).lineLimit(1)
                                if let row = item.row {
                                    let detail = item.section.middle(row, model: model).0
                                    Text(item.section.rawValue + (detail.isEmpty ? "" : " · " + detail)).smallText()
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                } }.cardRow()
            }
            .contentMargins(.top, 18, for: .scrollContent)
            .titleFade(strength: 1).scrollContentBackground(.hidden).background { Ambient().ignoresSafeArea() }
            .overlay { if items.isEmpty { ContentUnavailableView.search(text: query) } }
            .navigationTitle("Search").toolbarTitleDisplayMode(.inlineLarge)
        }
        .searchable(text: $query, prompt: "Pages, devices, rules, addresses")
        .autocorrectionDisabled().textInputAutocapitalization(.never)
    }
}

/// The space the app has right now, and whether the screen is partly folded.
struct Room: Equatable {
    var size = CGSize.zero
    var folded = false
    /// Too small for a sidebar, a list and its details side by side.
    var tight: Bool { size.width > 0 && size.width < 1050 }
    /// Held like a book: the fold runs down the middle.
    var bent: Bool { folded && size.width > size.height }
    /// Upright and too narrow for two columns, so details go below the list.
    var stacked: Bool { size.width < 700 }
    var half: CGFloat { max(300, (size.width / 2).rounded()) }
}
/// A page, and the details of the selected record in the other half of the window.
/// The two meet in the exact middle, which is where an iPhone Duo folds.
struct Halves: View {
    let room: Room
    let split: Bool
    @Environment(Workspace.self) private var ui
    @State private var frame = CGRect.zero
    /// How wide the details are when they start in the middle.
    private var side: CGFloat { max(280, frame.maxX - room.size.width / 2) }
    /// An open sidebar leaves no room for the list, so the details cover it.
    /// A conversation needs the height that a list above it would take, most of all with the keyboard up.
    private var cover: Bool {
        guard split else { return false }
        if room.stacked { return ui.assistant && ui.inspected == nil }
        return frame.width > 0 && frame.width - side < 260
    }
    var body: some View {
        let layout =
            cover
            ? AnyLayout(ZStackLayout())
            : room.stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        ZStack {
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            layout {
                MainContent().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(cover ? 0 : 1).allowsHitTesting(!cover).accessibilityHidden(cover)
                if split {
                    SideContent().environment(\.covering, cover)
                        .frame(minWidth: room.stacked || cover ? nil : side, maxWidth: room.stacked || cover ? .infinity : side)
                        .frame(height: room.stacked && !cover ? max(240, frame.maxY - room.size.height / 2) : nil)
                        .overlay(alignment: .top) { if room.stacked && !cover { Divider() } }
                        .transition(.opacity)
                }
            }
        }
    }
}
struct RoomReader: ViewModifier {
    @Binding var room: Room
    func body(content: Content) -> some View {
        let measured = content.onGeometryChange(for: CGSize.self) { area in
            // The whole window, so the halves line up with the fold when a bar takes up one side.
            CGSize(
                width: area.size.width + area.safeAreaInsets.leading + area.safeAreaInsets.trailing,
                height: area.size.height + area.safeAreaInsets.top + area.safeAreaInsets.bottom)
        } action: { room.size = $0 }
        if #available(iOS 27.1, *) {
            measured.onHingeChange { _, now in room.folded = now.hinge?.status == .partiallyOpen }
        } else {
            measured
        }
    }
}
/// Keeps a message clear of the tab bar, which can also stand at the side.
struct AboveTabs: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) { content.modifier(Beside()) } else { content.padding(.bottom, 58) }
    }
    @available(iOS 27.1, *) private struct Beside: ViewModifier {
        @Environment(\.toolbarVerticalEdge) private var edge
        func body(content: Content) -> some View { content.padding(.bottom, edge == nil ? 58 : 0) }
    }
}

/// Asks iOS for a little time when the app is left while a change is being written or an answer
/// is on its way, so neither is cut off halfway.
@MainActor final class Lifeline {
    private var task = UIBackgroundTaskIdentifier.invalid
    func follow(_ phase: ScenePhase, writing: Bool) {
        if phase == .background && writing && task == .invalid {
            task = UIApplication.shared.beginBackgroundTask(withName: "Finish firewall request") { [weak self] in
                MainActor.assumeIsolated { self?.release() }
            }
        } else if phase == .active {
            release()
        }
    }
    func release() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
#endif
