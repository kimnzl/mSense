import SwiftUI

@main struct Harbor: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacDelegate.self) private var delegate
    #endif
    @State private var model = Monitor(historyRoot: ChangeHistoryStore.root)
    @State private var ui = Workspace()
    @AppStorage("showHarborMenu") private var menu = false
    #if os(iOS)
        init() { Watcher.start() }
    #endif
    var body: some Scene {
        #if os(macOS)
        Window("mSense", id: "main") {
            Dashboard(model: model, ui: ui).frame(minWidth: 990, minHeight: 660)
        }.defaultSize(width: 1280, height: 840)
            .windowToolbarStyle(.unified)
            .commands { HarborCommands(model: model, ui: ui) }
        MenuBarExtra("mSense", systemImage: "shield.lefthalf.filled", isInserted: $menu) {
            MenuExtra(model: model, ui: ui)
        }.menuBarExtraStyle(.window)
        #else
        WindowGroup { Dashboard(model: model, ui: ui).switches() }
            .commands { HarborCommands(model: model, ui: ui) }
            .backgroundTask(.appRefresh(Watcher.task)) { await Watcher.check() }
        #endif
    }
}

enum Sheet: Identifiable {
    case settings, migration, imports
    case edit(EditRequest)
    case service(Row, ServiceAction, ai: Bool = false)
    case about
    case firmware
    case vpn(VPNTask)
    case limit(LimitRequest)
    /// Lets an iPhone or iPad use the AIs on the Mac.
    case pairing
    case privacy
    /// Notifications on iPhone and iPad.
    case alerts
    var id: String {
        switch self {
        case .settings: "settings"
        case .migration: "migration"
        case .imports: "imports"
        case .edit(let req): req.id.uuidString
        case .service: "service"
        case .about: "about"
        case .firmware: "firmware"
        case .vpn(let task): "vpn-" + task.id
        case .limit(let request): request.id.uuidString
        case .pairing: "pairing"
        case .privacy: "privacy"
        case .alerts: "alerts"
        }
    }
}
@MainActor @Observable final class Workspace {
    var section: SectionID = .overview
    var query = ""
    var sheet: Sheet?
    /// The settings show an empty form for one more firewall.
    var adding = false
    func addFirewall() {
        adding = true
        sheet = .settings
    }
    /// Where to go once another firewall has opened, if not to the overview.
    @ObservationIgnored var landing: SectionID?
    var palette = false
    var inspected: Inspected? { didSet { if let inspected { lastInspected = inspected } } }
    @ObservationIgnored var lastInspected: Inspected?
    /// The assistant shares the side column with the details of a record.
    var assistant = false
    var choosingAI = false
    /// A question typed elsewhere, on its way to the assistant.
    var question: String?
    func ask(_ text: String? = nil) {
        palette = false
        inspected = nil
        question = text
        assistant = true
    }
    var findRequest = 0
    func inspect(_ section: SectionID, _ row: Row) {
        let item = Inspected(section: section, row: row)
        inspected = inspected == item ? nil : item
    }
    var ruleFilter: String = "Custom"
    var interface = ""
    var decision = ""
    var logFilter = ""
    var pendingLegacyRule: Row?
    var consolePath: String = "/"
    var findRule = ""
    @ObservationIgnored var migrationIndex: Int?
    func reviewMigration(_ row:Row) {
        migrationIndex = row.legacyIndex
        if row.flag("harbor_export"), let n = Int(row.firstValue("sequence")),n > 0 { migrationIndex = (n-1)/10 }
        sheet = .migration
    }
    var consoleID = UUID()
    var reload = UUID()
    func go(_ new: SectionID, query: String = "") {
        sheet = nil
        palette = false
        inspected = nil
        section = new
        self.query = query
        ruleFilter = "Custom"
        interface = ""
        decision = ""
        logFilter = ""
        reload = UUID()
    }
    func edit(_ request: EditRequest) {
        sheet = .edit(request)
    }
    func console(_ path: String, match: String = "") {
        findRule = match
        consolePath = path
        consoleID = UUID()
        go(.console)
    }
    func new(_ kind: Resource, seed: Row = [:]) {
        go(kind.section)
        edit(EditRequest(resource: kind, seed: seed))
    }
}

struct Dashboard: View {
    var model: Monitor
    var ui: Workspace
    @State private var browser = ConsoleSession()
    @State private var assistant = Assistant()
    /// The assistant is a sheet on a phone. That only changes while no review is open, so an iPhone Duo
    /// can be folded and opened in the middle of one.
    @State private var overlaid = false
    @AppStorage("auto") private var auto = true
    @AppStorage("harborStyle") var style = Theme.standard
    @AppStorage(Accent.key) private var accentHex = Accent.standard
    @State private var ready = false
    @State private var showNotice = false
    @Environment(\.accessibilityReduceMotion) private var still
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var widthClass
        @Environment(\.scenePhase) private var phase
        @State private var lifeline = Lifeline()
        @State private var room = Room()
        @State private var columns = NavigationSplitViewVisibility.automatic
        var phone: Bool { widthClass == .compact }
    #else
        let phone = false
    #endif
    var opening: some View {
        VStack(spacing: 16) {
            AppMark().scaleEffect(1.6).padding(14)
            ProgressView().controlSize(.small)
            Text("Opening mSense…").smallText()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    /// A list and its details share a small window evenly, without the sidebar. On an open iPhone Duo they meet at the fold.
    var sidebarWidth: (CGFloat, CGFloat, CGFloat) {
        #if os(iOS)
            if room.bent { return (room.half, room.half, room.half) }
        #endif
        return (Touch.size(200, 250), Touch.size(224, 290), Touch.size(270, 340))
    }
    /// Quick search starts higher on a low screen, to leave space for the keyboard.
    var searchTop: CGFloat {
        #if os(iOS)
            if room.size.height < 700 { return 16 }
        #endif
        return 70
    }
    /// Whether details sit in their own half of the window rather than in the system's side column,
    /// which would slide over the list when space is short.
    var halves: Bool {
        #if os(iOS)
            room.tight || room.bent
        #else
            false
        #endif
    }
    #if os(iOS)
        /// The sidebar until someone opens or closes it: beside the page on a large iPad, away while details need the space.
        var resting: NavigationSplitViewVisibility {
            if halves && (ui.inspected != nil || ui.assistant) { return .detailOnly }
            return room.size.width >= 1000 ? .all : .automatic
        }
    #endif
    @ViewBuilder var splitView: some View {
        #if os(iOS)
            NavigationSplitView(columnVisibility: $columns) { sidebar } detail: { detail }
                .onChange(of: resting, initial: true) { _, new in
                    withAnimation(still ? nil : .snappy) { columns = new }
                }
        #else
            NavigationSplitView { sidebar } detail: { detail }
        #endif
    }
    var sidebar: some View {
        Sidebar().navigationSplitViewColumnWidth(min: sidebarWidth.0, ideal: sidebarWidth.1, max: sidebarWidth.2)
    }
    @ViewBuilder var shell: some View {
        #if os(iOS)
            if phone {
                Group {
                    if ready { PhoneShell(browser: browser) } else { opening.background { Ambient().ignoresSafeArea() } }
                }.overlay(alignment: .bottom) {
                    // Clear of the assistant's button as well.
                    toast.padding(.bottom, 56).modifier(AboveTabs())
                }
            } else {
                split
            }
        #else
            split
        #endif
    }
    var split: some View { splitView }
    var detail: some View {
            Group {
                if !ready {
                    opening
                } else if ui.section == .console {
                    ConsoleView(browser: browser)
                } else {
                    #if os(iOS)
                        Halves(room: room, split: halves && (ui.inspected != nil || ui.assistant && !overlaid))
                    #else
                        MainContent()
                    #endif
                }
            }
            .background {
                Ambient(tone: model.health.level == .good ? .accent : model.health.tone).ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.8), value: model.health.level)
            }
            .overlay(alignment: .bottom) { toast }
            .overlay(alignment: .bottomTrailing) {
                if ready && ui.section != .console && (!ui.assistant || ui.inspected != nil) {
                    AIButton().padding(20).transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            .animation(still ? nil : .snappy(duration: 0.25), value: ui.assistant)
            .navigationTitle(ui.section.rawValue)
            .navigationSubtitle(ui.section.subtitle)
            #if os(iOS)
                // A large title would scroll away with either half.
                .toolbarTitleDisplayMode(.inlineLarge)
            #endif
            .toolbar { tools }
            .toolbarBackgroundVisibility(style == Theme.oled.rawValue ? .hidden : .automatic, for: Self.bar)
            .inspector(
                // On iPhone and iPad only the close button ends it. The system would also close it while the window changes size.
                isPresented: Binding(
                    get: { (ui.inspected != nil || ui.assistant && !overlaid) && !halves },
                    set: { if !$0 && !Touch.on { ui.inspected = nil; ui.assistant = false } })
            ) {
                SideColumn()
            }
    }
    #if os(macOS)
        static let bar = ToolbarPlacement.windowToolbar
    #else
        static let bar = ToolbarPlacement.navigationBar
    #endif
    var body: some View {
        shell
        .overlay {
            if ui.palette && !phone {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.22).ignoresSafeArea().onTapGesture { ui.palette = false }
                        .accessibilityHidden(true)
                    QuickSearch().padding(.top, searchTop).padding(.bottom, 12)
                }.transition(.opacity)
            }
        }
        .animation(still ? nil : .snappy(duration: 0.2), value: ui.palette)
        .tint(Color.accent)
        .modifier(Appearance(style: style))
        .sheet(item: front) { item in
            Group {
                switch item {
                case .assistant:
                    #if os(iOS)
                        AssistantSheet { sheet($0) }
                    #endif
                case .page(let item): sheet(item)
                }
            }.environment(ui).environment(model).environment(assistant).environment(\.handset, phone).tint(Color.accent)
        }
        .modifier(LegacyRuleConfirmation(ui: ui, model: model, inSheet: false))
        .modifier(Remembers(assistant: assistant, model: model))
        .onChange(of: phone, initial: true) { settle() }
        .onChange(of: ui.sheet == nil) { settle() }
        .environment(model).environment(ui).environment(\.handset, phone).environment(assistant)
        #if os(iOS)
        .modifier(RoomReader(room: $room))
        .modifier(Watched(model: model, ui: ui, ready: ready))
        #endif
        .onChange(of: style) { Look.shared.sync() }
        .onChange(of: accentHex) { Look.shared.sync() }
        .onChange(of: model.profile.address) {
            browser.reset()
            startOver()
        }
        .onChange(of: model.live) {
            browser.reset()
            if ready { startOver() }
        }
        #if os(iOS)
        .sensoryFeedback(.success, trigger: showNotice) { _, shown in shown }
        .onChange(of: phase) {
            lifeline.follow(phase, writing: model.writing || assistant.busy)
            if phase == .active && ready && auto && ui.sheet == nil { Task { await model.refresh() } }
        }
        .onChange(of: model.writing || assistant.busy) { _, working in if !working { lifeline.release() } }
        #endif
        .task(id: model.notice) {
            if !model.notice.isEmpty {
                withAnimation(.snappy) { showNotice = true }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                withAnimation(.snappy) { showNotice = false }
                model.notice = ""
            }
        }
        .task(id: ui.reload) { if ready { await model.ensureLoaded(ui.section) } }
        .task {
            #if os(macOS)
            if CommandLine.arguments.contains("--migration-check") {
                await MigrationCheck.run()
                fflush(stdout)
                NSApplication.shared.terminate(nil)
                return
            }
            #endif
            if !model.live && !model.previewMode && !CommandLine.arguments.contains("--demo") { await model.restore() }
            #if os(macOS)
            if CommandLine.arguments.contains("--check-connection") {
                await model.checkConnection()
                fflush(stdout)
                NSApplication.shared.terminate(nil)
                return
            }
            #endif
            ready = true
            #if DEBUG && os(iOS)
            await Shots.stage(ui: ui, model: model, assistant: assistant)
            #endif
            if !model.error.isEmpty { ui.sheet = .settings }
            var index = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                if auto && foreground && ui.sheet == nil && ui.section != .console {
                    index += 1
                    await model.tick(index)
                }
            }
        }
    }
}

extension Dashboard {
    enum Front: Identifiable {
        case assistant, page(Sheet)
        var id: String {
            switch self {
            case .assistant: "assistant"
            case .page(let item): "page-" + item.id
            }
        }
    }
    /// One sheet at a time. The assistant on a phone shows reviews itself.
    var front: Binding<Front?> {
        Binding(
            get: { ui.assistant && overlaid ? .assistant : ui.sheet.map(Front.page) },
            set: {
                guard $0 == nil else { return }
                if ui.assistant && overlaid { ui.assistant = false } else { ui.sheet = nil }
            })
    }
    /// Another firewall: back to the start. Pairing stays open, as it brought the firewall and still has to say so.
    func startOver() {
        ui.pendingLegacyRule = nil
        let (sheet, assistant) = (ui.sheet, ui.assistant)
        ui.go(ui.landing ?? .overview)
        ui.landing = nil
        if case .pairing? = sheet { (ui.sheet, ui.assistant) = (sheet, assistant) }
    }
    func settle() { if ui.sheet == nil { overlaid = phone } }
    func sheet(_ item: Sheet) -> some View {
        Group {
            switch item {
            case .settings: ConnectionSheet(model: model, draft: model.profile)
            case .edit(let req): Editor(request: req)
            case .migration: MigrationSheet()
            case .imports: LegacyBrowser()
            case .service(let service, let action, let ai): ServiceSheet(service: service, action: action, ai: ai)
            case .about: Guide()
            case .firmware: FirmwareSheet()
            case .vpn(let task): VPNSheet(task: task)
            case .limit(let request): LimitSheet(request: request)
            case .pairing: PairingSheet()
            case .privacy: PrivacySheet()
            case .alerts:
                #if os(iOS)
                    AlertsSheet()
                #endif
            }
        }.environment(ui).environment(model).environment(\.handset, phone).tint(Color.accent)
    }
    var foreground: Bool {
        #if os(iOS)
            UIApplication.shared.applicationState != .background
        #else
            true
        #endif
    }
    @ViewBuilder var toast: some View {
        if showNotice && !model.notice.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.lime)
                Text(model.notice).fontWeight(.medium).lineLimit(2)
                Button("Dismiss", systemImage: "xmark") { withAnimation { showNotice = false } }
                    .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(Color.dim)
            }.padding(.horizontal, 18).padding(.vertical, 12).glazed(.regular, in: .capsule)
                .padding(Touch.on ? 12 : 24).transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    @ViewBuilder private var newItems: some View {
        ForEach(Resource.allCases, id: \.self) { item in
            Button("New " + item.rawValue, systemImage: item.section.icon) { ui.new(item) }
                .disabled(model.editRestriction(item) != nil)
        }
        Button("New speed limit", systemImage: SectionID.limits.icon) { ui.sheet = .limit(LimitRequest()) }
            .disabled(model.readOnly)
        Button("New VPN", systemImage: SectionID.tunnels.icon) { ui.sheet = .vpn(.create) }
            .disabled(model.vpnBlocked)
    }

    @ToolbarContentBuilder var tools: some ToolbarContent {
        if !model.live {
            ToolbarItem {
                Button {
                    if model.previewMode { Task { await model.returnFromDemo() } } else { ui.sheet = .settings }
                } label: {
                    Label(model.previewMode ? "Leave demo" : "Demo", systemImage: "sparkles").labelStyle(.titleAndIcon)
                        .fontWeight(.semibold).foregroundStyle(Color.amber)
                }.help(
                    model.previewMode
                        ? "Sample data. Return to your firewall" : "Sample data. Connect your firewall")
            }
            ToolbarSpacer(.fixed)
        }
        if model.live {
            ToolbarItem {
                Button { Task { await model.reload() } } label: {
                    if model.fetching {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }.disabled(model.fetching || model.writing).help("Refresh  ⌘R")
            }
            ToolbarSpacer(.fixed)
        }
        ToolbarItem {
            Button("Quick search", systemImage: "sparkle.magnifyingglass") { ui.palette.toggle() }
                .help("Go anywhere  ⌘K")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            let kind = ui.section.resource ?? .rule
            let title = ui.section == .tunnels ? "New VPN" : ui.section == .limits ? "New speed limit" : "New " + kind.rawValue
            let blocked = ui.section == .tunnels ? model.vpnBlocked
                : ui.section == .limits ? model.readOnly : model.editRestriction(kind) != nil
            if blocked {
                Menu("New", systemImage: "plus") { newItems }
            } else {
                Menu {
                    newItems
                } label: {
                    Label(title, systemImage: "plus").labelStyle(.titleAndIcon).fontWeight(.semibold)
                } primaryAction: {
                    switch ui.section {
                    case .tunnels: ui.sheet = .vpn(.create)
                    case .limits: ui.sheet = .limit(LimitRequest())
                    default: ui.new(kind)
                    }
                }.help(title + ". Hold for more")
            }
        }
    }
}

/// Keeps the assistant's conversations with the firewall they are about.
private struct Remembers: ViewModifier {
    let assistant: Assistant
    let model: Monitor
    func body(content: Content) -> some View {
        content.onChange(of: model.address, initial: true) { assistant.open(ChatStore(model.address)) }
            .onChange(of: model.completed) { assistant.settle(model) }
            .onChange(of: model.history.first?.date) { assistant.settle(model) }
    }
}

/// Applies the chosen theme. On iPhone and iPad this goes through the window, so open sheets
/// follow along and "System" takes effect immediately.
struct Appearance: ViewModifier {
    let style: String
    func body(content: Content) -> some View {
        #if os(macOS)
            content.preferredColorScheme(Theme.scheme(style))
        #else
            content.background { WindowStyle(scheme: Theme.scheme(style)).frame(width: 0, height: 0).accessibilityHidden(true) }
        #endif
    }
}

#if os(iOS)
    struct WindowStyle: UIViewRepresentable {
        let scheme: ColorScheme?
        final class Probe: UIView {
            var style = UIUserInterfaceStyle.unspecified { didSet { window?.overrideUserInterfaceStyle = style } }
            override func didMoveToWindow() {
                super.didMoveToWindow()
                window?.overrideUserInterfaceStyle = style
            }
        }
        func makeUIView(context: Context) -> Probe { Probe() }
        func updateUIView(_ view: Probe, context: Context) {
            view.style = scheme == .dark ? .dark : scheme == .light ? .light : .unspecified
        }
    }
#endif

struct HarborCommands: Commands {
    var model: Monitor
    var ui: Workspace
    @AppStorage("auto") private var auto = true
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
    #endif
    private var blocked: Bool { ui.sheet != nil || model.writing }
    private func run(_ action: () -> Void) {
        #if os(macOS)
            openWindow(id: "main")
        #endif
        action()
    }
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { run { ui.sheet = .settings } }.keyboardShortcut(",").disabled(blocked)
            Button(Touch.on ? "Pair with Your Mac…" : "Pair iPhone or iPad…") { run { ui.sheet = .pairing } }.disabled(blocked)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Rule") { run { ui.new(.rule) } }.keyboardShortcut("n").disabled(blocked || model.editRestriction(.rule) != nil)
            Menu("New") {
                ForEach(Resource.allCases.filter { $0 != .rule }, id: \.self) { kind in
                    Button("New " + kind.rawValue) { run { ui.new(kind) } }.disabled(model.editRestriction(kind) != nil)
                }
            }.disabled(blocked)
        }
        CommandGroup(after: .textEditing) {
            Button("Filter List") { ui.findRequest += 1 }.keyboardShortcut("f").disabled(
                blocked || !ui.section.filterable)
        }
        CommandGroup(before: .sidebar) {
            Button("Refresh") { Task { await model.reload() } }.keyboardShortcut("r").disabled(blocked || !model.live)
            Toggle("Refresh Automatically", isOn: $auto)
            Divider()
        }
        CommandMenu("Firewall") {
            FirewallItems(model: model, ui: ui) { run {} }.disabled(blocked)
        }
        CommandMenu("Go") {
            Button("Quick Search…") { run { ui.palette.toggle() } }.keyboardShortcut("k").disabled(blocked)
            Button("Ask AI") {
                run { if ui.assistant && ui.inspected == nil { ui.assistant = false } else { ui.ask() } }
            }.keyboardShortcut("j").disabled(blocked)
            Divider()
            ForEach(Array(SectionID.groups.flatMap { $0.1 }.enumerated()), id: \.element) { index, id in
                if index < 9 {
                    Button(id.rawValue) { run { ui.go(id) } }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1)))).disabled(blocked || model.pageBlocked(id))
                } else {
                    Button(id.rawValue) { run { ui.go(id) } }.disabled(blocked || model.pageBlocked(id))
                }
            }
        }
        CommandGroup(replacing: .help) {
            Button("mSense Guide") { run { ui.sheet = .about } }.disabled(blocked)
            Divider()
            Link("OPNsense Handbook", destination: URL(string: "https://docs.opnsense.org/manual.html")!)
            Link("Firewall Rule Guide", destination: URL(string: "https://docs.opnsense.org/manual/firewall.html")!)
        }
    }
}

struct Sidebar: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @State private var showConnection = false
    func count(_ id: SectionID) -> Int {
        guard let rows = model.rows[id] else { return 0 }
        return id == .rules ? model.customRules.count : id == .devices ? rows.count : 0
    }
    var body: some View {
        // Buttons rather than List selection, which always uses the system accent when focused.
        List {
            ForEach(SectionID.groups.indices, id: \.self) { index in
                Section(SectionID.groups[index].0) {
                    ForEach(SectionID.groups[index].1) { id in
                        let active = ui.section == id
                        Button { ui.go(id) } label: {
                            Label {
                                HStack {
                                    Text(id.rawValue).fontWeight(active ? .semibold : .regular).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if model.pageBlocked(id) {
                                        Image(systemName: "lock.fill").foregroundStyle(Color.amber)
                                    } else if let issue = model.issues[id] {
                                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.amber)
                                            .help(issue).accessibilityLabel("Unavailable")
                                    }
                                    if id == .system && model.update?.available == true {
                                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.ice)
                                            .help("Update available").accessibilityLabel("Update available")
                                    }
                                }
                            } icon: {
                                Image(systemName: id.icon).symbolRenderingMode(.hierarchical)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(model.pageBlocked(id))
                            .help(model.pageBlocked(id) ? "Unavailable. Check Settings → API access." : id.rawValue)
                            .badge(count(id)).listItemTint(Color.accent)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .listRowBackground(
                                RoundedRectangle(cornerRadius: Touch.size(9, 14), style: .continuous)
                                    .fill(active ? Color.pick(0.18) : .clear).padding(.horizontal, Touch.size(10, 0)))
                    }
                }
            }
        }.listStyle(.sidebar).oledBackdrop()
            .safeAreaBar(edge: .bottom, spacing: 0) { footer }.scrollEdgeEffectStyle(.soft, for: .bottom)
    }
    var footer: some View {
        HStack(spacing: 4) {
            Button { showConnection.toggle() } label: {
                HStack(spacing: 10) {
                    AppMark()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.live ? model.applianceName : "Demo network").font(.ui(13, .semibold))
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Circle().fill(model.live ? model.health.tone : Color.amber).frame(width: 7, height: 7)
                            Text(model.live ? status : "Sample data").smallText().lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Connection details")
                // On iPad the system finds the side with room. The trailing one there would mean off the screen.
                .popover(isPresented: $showConnection, arrowEdge: Touch.on ? nil : .trailing) { ConnectionCard() }
            Button("Settings", systemImage: "gearshape") { ui.sheet = .settings }.labelStyle(.iconOnly)
                .buttonStyle(.plain).foregroundStyle(Color.dim).frame(width: Touch.size(26, 40), height: Touch.size(26, 40))
                .contentShape(Rectangle()).help("Settings  ⌘,")
        }.padding(10).glazed(.regular, in: .rect(cornerRadius: 18)).padding(10)
    }
    var status: String {
        switch model.health.level {
        case .good: "Online"
        case .attention: "Needs attention"
        case .offline: "Not reachable"
        case .waiting: "Connecting…"
        }
    }
}

struct ConnectionCard: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @AppStorage("auto") private var auto = true
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                IconBox(name: model.live ? model.health.icon : "sparkles", tint: model.live ? model.health.tone : .amber, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.live ? model.health.headline : "You’re exploring a demo").titleFont(15)
                    Text(model.live ? model.health.detail : "Changes never reach a real firewall.").smallText()
                        .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.live {
                Divider()
                LabeledContent("Address", value: model.profile.address.replacingOccurrences(of: "https://", with: ""))
                    .textSelection(.enabled)
                LabeledContent("OPNsense", value: model.firmware.isEmpty ? "—" : model.firmware)
                LabeledContent("Updated", value: model.updated.formatted(date: .omitted, time: .standard))
                Toggle("Refresh automatically", isOn: $auto).toggleStyle(.switch).controlSize(.small)
                if model.firewalls.count > 1 {
                    Divider()
                    ForEach(model.firewalls) { FirewallRow(item: $0, small: true) { dismiss() } }
                }
            }
            Button {
                dismiss()
                if model.previewMode { Task { await model.returnFromDemo() } } else { ui.sheet = .settings }
            } label: {
                Text(model.live ? "Connection settings" : model.previewMode ? "Return to firewall" : "Connect firewall")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(Primary())
            if model.live {
                Button {
                    dismiss()
                    ui.addFirewall()
                } label: { Text("Add firewall").frame(maxWidth: .infinity) }.buttonStyle(Quiet()).disabled(!model.canSwitch)
            }
        }.font(.ui(12.5)).padding(18).frame(width: Touch.size(300, 340))
    }
}
