#if os(macOS)
import SwiftUI
import XCTest

@testable import Harbor

/// Renders only synthetic test fixtures in an offscreen host. No Keychain or
/// network access. Run with HARBOR_PREVIEWS=1 swift test --filter PreviewTests.
@MainActor final class PreviewTests: XCTestCase {
    func draw<V: View>(_ view: V, _ name: String, _ width: CGFloat, _ height: CGFloat, dark: Bool = false) throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(
            rootView: view.frame(width: width, height: height).tint(Color.accent).environment(
                \.colorScheme, dark ? .dark : .light))
        window.contentView = host
        window.setContentSize(NSSize(width: width, height: height))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/\(name).png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        window.close()
    }
    func sheetHeight() -> CGFloat {min(716,max(510,(NSScreen.main?.visibleFrame.height ?? 810)-115))}
    func testViews() async throws {
        guard ProcessInfo.processInfo.environment["HARBOR_PREVIEWS"] == "1" else {
            throw XCTSkip("Opt-in preview generation")
        }
        _ = NSApplication.shared
        let m = Monitor()
        let ui = Workspace()
        let request = EditRequest(intent: .edit, row: Demo.rules[0])
        let change = try await m.prepare(request)
        let page = HStack(spacing: 0) {
            Sidebar().frame(width: 224)
            MainContent().background { Ambient() }
        }.environment(m).environment(ui)
        try draw(page, "home", 1210, 780)
        try draw(page, "dark", 1190, 812, dark: true)
        try draw(ConnectionSheet(model: m, draft: m.profile), "settings", 545, 600, dark: true)
        let access = Monitor()
        access.live = true
        access.profile.readOnly = true
        access.permissions.checked = Date()
        for kind in Resource.allCases {
            let error = kind == .alias ? API.accessDenied(for: "firewall/alias/getItem") : nil
            access.permissions.record(APICheck(resource: kind, result: AccessResult(error, path: kind.section.path)))
        }
        try draw(ConnectionSheet(model: access, draft: access.profile).environment(access).environment(ui), "connected-settings", 545, 1010, dark: true)
        try draw(APICheckPanel().environment(access), "api-access", 510, 700, dark: true)
        let fields = [
            SuggestedField(id: "description", label: "Description", current: "Office", proposed: "Allow office VPN to firewall"),
            SuggestedField(id: "destination_port", label: "Destination port", current: "Any", proposed: "41641"),
            SuggestedField(id: "state", label: "State", current: "Disabled", proposed: "Enabled"),
        ]
        try draw(SuggestedChanges(fields: fields), "suggested-fields", 596, 300, dark: true)
        let add = try await m.prepare(EditRequest())
        try draw(
            Editor(request: EditRequest(), change: add).environment(m).environment(ui), "create", 730, 730)
        var lan = Demo.rules[0]
        lan["description"] = DefaultLANRule.ipv6.rawValue
        let protected = EditRequest(intent: .disable, row: lan)
        let guarded = try await m.prepare(protected)
        try draw(
            Editor(request: protected, change: guarded, reviewing: true).environment(m).environment(ui),
            "lan-warning", 490, 320, dark: true)
        let toggle = try await m.prepare(EditRequest(intent: .disable, row: Demo.rules[0]))
        try draw(
            Editor(request: EditRequest(intent: .disable, row: Demo.rules[0]), change: toggle, reviewing: true)
                .environment(m).environment(ui), "review", 730, 730, dark: true)
        let forward = try XCTUnwrap(m.rows[.nat]?.first)
        let linked = EditRequest(resource: .forward, intent: .enable, row: forward)
        let pair = try await m.prepare(linked)
        try draw(Editor(request: linked, change: pair, reviewing: true).environment(m).environment(ui),
                 "pair-review", 730, 730, dark: true)
        ui.go(.rules)
        let linkedRule = try XCTUnwrap(m.rules(for: "Custom").first { m.linkedForward($0) != nil })
        try draw(VStack {
            PolicyRow(row: Demo.rules[0])
            PolicyRow(row: linkedRule)
        }.environment(m).environment(ui), "linked-switches", 840, 170, dark: true)
        try draw(page, "rules", 1210, 790, dark: true)
        try draw(page, "compact", 990, 640)
        try draw(
            Editor(request: request, change: change).environment(m).environment(ui), "editor", 730, 730,
            dark: true)
        let migration = MigrationFlow()
        migration.plan = Rehearsal.plan
        migration.demo = true
        migration.selectAttention()
        for (screen,name,dark) in [
            (MigrationFlow.Page.review,"migration",true),(.review,"migration-light",false),(.backup,"protection",false),
            (.staged,"staging",true),(.trial,"trial",false),(.retire,"switch",true),(.done,"migrated",false)
        ] {
            migration.page = screen
            migration.seconds = 43
            let sheet = MigrationScreen(flow:migration).environment(m).environment(ui)
            try draw(sheet,name,846,sheetHeight(),dark:dark)
        }
        try draw(MenuExtra(model: m, ui: ui).background(Color.page), "menu", 330, 440, dark: true)
        ui.go(.devices)
        try draw(page, "devices", 1000, 660)
        ui.go(.limits)
        m.shaper?.limits.append(SpeedLimit(address: "192.168.1.24", name: "iPhone", halves: [
            .down: .init(rate: 50_000, enabled: false, interface: "lan", sequence: 1), .up: .init(rate: 10_000, enabled: false, interface: "lan", sequence: 1),
        ]))
        m.shaper?.foreign = [.init(name: "Bufferbloat", interface: "wan", sequence: 1)]
        try draw(page, "limits", 1210, 700, dark: true)
        try draw(page, "limits-light", 1000, 600)
        var limit = LimitRequest(address: "192.168.1.25", name: "NAS", down: 20_000)
        limit.proposed = "Keeps the NAS from using up your connection."
        for (name, request) in [("limit-new", LimitRequest()), ("limit-ai", limit), ("limit-delete", LimitRequest(.remove, m.shaper!.limits[0]))] {
            try draw(LimitSheet(request: request).environment(m).environment(ui).background(Color.page), name, 460, 470, dark: true)
        }
    }
    func testFirewallViews() async throws {
        guard ProcessInfo.processInfo.environment["HARBOR_PREVIEWS"] == "1" else {
            throw XCTSkip("Opt-in preview generation")
        }
        _ = NSApplication.shared
        // In memory, at addresses where nothing answers.
        let list = [
            Profile(address: "https://127.0.0.1:1", key: "k", secret: "s", pin: "AB", name: "Home"),
            Profile(address: "https://127.0.0.1:2", key: "k", secret: "s", known: "office.lan"),
        ]
        let m = Monitor()
        m.keyring = Keyring(read: { list }, write: { _ in })
        await m.restore()
        let ui = Workspace()
        try draw(ConnectionCard().background(Color.page).environment(m).environment(ui), "firewalls-card", 300, 460, dark: true)
        try draw(
            ConnectionSheet(model: m, draft: m.profile).environment(m).environment(ui), "firewalls-settings", 545, 1010,
            dark: true)
        ui.adding = true
        try draw(
            ConnectionSheet(model: m, draft: Profile()).environment(m).environment(ui), "firewalls-add", 545, 700, dark: true)
    }
    func testAssistantViews() async throws {
        guard ProcessInfo.processInfo.environment["HARBOR_PREVIEWS"] == "1" else {
            throw XCTSkip("Opt-in preview generation")
        }
        _ = NSApplication.shared
        let chosen = UserDefaults.standard.string(forKey: AIProvider.key)
        let agreed = UserDefaults.standard.bool(forKey: AIProvider.claude.consentKey)
        defer {
            UserDefaults.standard.set(chosen, forKey: AIProvider.key)
            UserDefaults.standard.set(agreed, forKey: AIProvider.claude.consentKey)
        }
        let model = Monitor()
        let ui = Workspace()
        let assistant = Assistant()
        // With a store, so the button for earlier conversations is drawn as well.
        let chats = FileManager.default.temporaryDirectory.appending(path: "chats-" + UUID().uuidString)
        let store = ChatStore("preview", in: chats)
        assistant.open(store)
        defer {
            store.remember(nil)
            try? FileManager.default.removeItem(at: chats)
        }
        ui.section = .rules
        func panel(_ name: String, dark: Bool = true) throws {
            try draw(
                AssistantPanel().background(Color.page).environment(model).environment(ui).environment(assistant),
                name, 390, 760, dark: dark)
        }
        UserDefaults.standard.removeObject(forKey: AIProvider.key)
        try panel("ai-choose")
        UserDefaults.standard.set("claude", forKey: AIProvider.key)
        UserDefaults.standard.set(false, forKey: AIProvider.claude.consentKey)
        try panel("ai-consent")
        UserDefaults.standard.set(true, forKey: AIProvider.claude.consentKey)
        try panel("ai-welcome")
        assistant.answer = { _, _ in
            """
            {"message":"I suggest one rule on **IoT** that stops the TV before any other rule applies. Its apps and updates stop working too.","read":[],"actions":[{"kind":"add","target":"alias","id":"","reason":"Gives the TV a name you can use in rules.","fields":[{"name":"name","value":"Living_Room_TV"},{"name":"type","value":"host"},{"name":"content","value":"192.168.30.23"}]},{"kind":"add","target":"rule","id":"","reason":"Blocks everything the TV sends through the firewall.","fields":[{"name":"description","value":"Block living room TV"},{"name":"action","value":"block"},{"name":"interface","value":"opt2"},{"name":"direction","value":"in"},{"name":"source_net","value":"Living_Room_TV"},{"name":"destination_net","value":"any"},{"name":"sequence","value":"50"}]}]}
            """
        }
        assistant.send("Block the living room TV from the internet", provider: .claude, model: model, page: "Devices")
        while assistant.busy { try await Task.sleep(for: .milliseconds(50)) }
        try panel("ai-answer")
        try panel("ai-answer-light", dark: false)
        let button = HStack(spacing: 30) {
            AIButton()
            ShieldTiles(width: 60)
            ShieldTiles(width: 60, apart: true)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.page).environment(ui).environment(
            assistant)
        try draw(button, "ai-button", 460, 130, dark: true)
        try draw(button, "ai-button-light", 460, 130)
    }
}
#endif
