#if os(iOS)
import BackgroundTasks
import SwiftUI
import UserNotifications
import WidgetKit

/// Looks after the firewall while mSense is closed: background checks, alerts and fresh widgets.
@MainActor enum Watcher {
    nonisolated static let task = Shelf.app + ".check"
    static func start() {
        Profile.share()
        UNUserNotificationCenter.current().delegate = Doorbell.shared
        #if DEBUG
            // The simulator never runs background tasks.
            if CommandLine.arguments.contains("--check") { Task { await check() } }
        #endif
    }
    /// Asks iOS for the next check. When it really happens is up to iOS.
    nonisolated static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: task)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
    nonisolated static func check() async {
        guard let list = try? Profile.all(), !list.isEmpty else { return }
        schedule()
        // Side by side, as iOS gives half a minute for all of them.
        await withTaskGroup(of: Void.self) { group in
            for profile in list {
                group.addTask { if await Probe.run(profile).trouble == nil { await look(profile) } }
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
    }
    /// The firewall only learns about new versions when asked. The answer is there at the next check.
    nonisolated private static func look(_ profile: Profile) async {
        guard !profile.readOnly else { return }
        let store = UserDefaults.standard
        let last = store.object(forKey: Monitor.lastCheck(profile.id)) as? Date ?? .distantPast
        guard store.object(forKey: Monitor.daily) as? Bool ?? true, Date().timeIntervalSince(last) > 86_400 else { return }
        let api = API(profile)
        defer { api.session.invalidateAndCancel() }
        // Never in the way of an update that is being installed.
        guard let state = try? API.object(await api.request("core/firmware/running")),
            JSONFields.text(state["status"]) == "ready"
        else { return }
        store.set(Date(), forKey: Monitor.lastCheck(profile.id))
        _ = try? await api.request("core/firmware/check", body: Data("{}".utf8))
    }
    /// Notes what the app has just read. Nobody needs an alert about what is on their screen.
    static func note(_ model: Monitor) {
        guard model.live, model.error.isEmpty, !model.updating, model.rows[.gateways] != nil else { return }
        let new = Snapshot(rows: model.rows.all, update: model.update, date: model.updated)
        let host = Network.number(URL(string: model.profile.address)?.host() ?? "") == nil ? nil : URL(string: model.profile.address)?.host()
        let kinds = Shelf.kinds
        Shelf.change(model.profile.address) {
            $0.host = host ?? $0.host
            _ = $0.take(new, kinds: kinds, watching: true)
        }
    }
    static func dress() {
        let store = UserDefaults.standard
        let accent = Accent(hex: store.string(forKey: Accent.key) ?? Accent.standard)
        let look = [
            Shelf.theme: store.string(forKey: Theme.key) ?? Theme.standard, Shelf.accentLight: accent.light.hex,
            Shelf.accentDark: accent.dark.hex,
        ]
        guard look.contains(where: { Shelf.settings.string(forKey: $0.key) != $0.value }) else { return }
        for (key, value) in look { Shelf.settings.set(value, forKey: key) }
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// Opens the right page after a tap on a notification or widget.
@MainActor @Observable final class Doorbell: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Doorbell()
    var section: SectionID?
    /// The firewall it was about.
    @ObservationIgnored var firewall: Profile.ID?
    // The versions with a completion handler: UIKit has to be answered on the main thread,
    // and the async ones answer from wherever they end.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler done: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let link = info["section"] as? String, firewall = info["firewall"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.firewall = firewall
                self.section = SectionID(link: link)
            }
            done()
        }
    }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
    ) { DispatchQueue.main.async { done([.banner, .sound, .list]) } }
}

struct Watched: ViewModifier {
    let model: Monitor
    let ui: Workspace
    let ready: Bool
    @Environment(\.scenePhase) private var phase
    @AppStorage(Theme.key) private var style = Theme.standard
    @AppStorage(Accent.key) private var accent = Accent.standard
    func body(content: Content) -> some View {
        content
            .background { Pulse(model: model) }
            .onChange(of: style + accent, initial: true) { Watcher.dress() }
            .onChange(of: model.live) { WidgetCenter.shared.reloadAllTimelines() }
            .onChange(of: phase) {
                guard phase == .background, model.live else { return }
                Watcher.note(model)
                Watcher.schedule()
                WidgetCenter.shared.reloadAllTimelines()
            }
            .onOpenURL { url in
                Doorbell.shared.firewall = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "firewall" }?.value
                Doorbell.shared.section = SectionID(link: url.host())
            }
            .onChange(of: ready, initial: true) { answer() }
            .onChange(of: Doorbell.shared.section) { answer() }
    }
    /// An open form keeps its place. Nobody loses a half-made change to a tap elsewhere.
    private func answer() {
        guard ready, let section = Doorbell.shared.section else { return }
        let firewall = Doorbell.shared.firewall
        Doorbell.shared.section = nil
        Doorbell.shared.firewall = nil
        guard ui.sheet == nil && !model.writing else { return }
        if let firewall, firewall != model.profile.id, model.firewalls.contains(where: { $0.id == firewall }) {
            // The page of another firewall would be the wrong answer.
            guard model.canSwitch else { return }
            ui.landing = section
            Task { await model.open(firewall) }
        } else {
            ui.go(section)
        }
    }
}
/// Follows the readings on its own, so the rest of the window isn’t redrawn with them.
private struct Pulse: View {
    let model: Monitor
    @State private var last = Date.distantPast
    var body: some View {
        Color.clear.onChange(of: model.updated) {
            guard model.live, Date().timeIntervalSince(last) > 60 else { return }
            last = Date()
            Watcher.note(model)
        }
    }
}

struct AlertsSheet: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var open
    @AppStorage(Shelf.alerts, store: Shelf.settings) private var on = false
    @State private var blocked = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: Binding(get: { on }, set: { $0 ? ask() : (on = false) })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Alerts").fontWeight(.medium)
                        Text(model.firewalls.count > 1 ? "Notifications about all your firewalls" : "Notifications about your firewall").smallText()
                    }
                }.disabled(!model.live && !on)
                if !model.live {
                    Notice(message: "Connect your firewall first. Sample data has no alerts.")
                }
                if blocked {
                    Notice(
                        message: "Notifications for mSense are turned off in the Settings app.", icon: "bell.slash.fill", tint: .amber)
                    settings
                } else if on && UIApplication.shared.backgroundRefreshStatus != .available {
                    Notice(
                        message: "Background App Refresh is off, so mSense can’t check while it’s closed.",
                        icon: "exclamationmark.triangle.fill", tint: .amber)
                    settings
                }
            }.panel()
            VStack(alignment: .leading, spacing: 14) {
                Text("Tell me about").titleFont()
                ForEach(Warning.Kind.allCases, id: \.self) { kind in
                    KindRow(kind: kind)
                    if kind != Warning.Kind.allCases.last { Divider() }
                }
            }.panel().disabled(!on).opacity(on ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 8) {
                Text("How it works").titleFont()
                Text(
                    "This \(Touch.phone ? "iPhone" : "iPad") checks your \(model.firewalls.count > 1 ? "firewalls" : "firewall") by itself, without a server in between. iOS decides when it may check, so an alert can take a while to arrive. If you close mSense from the app switcher, it stops checking until you open it again. A widget on your Home Screen checks as well, also then\(model.firewalls.count > 1 ? ", but only the firewall it shows" : "")."
                ).smallText()
                Text("It has to reach your firewall: on your home network, or away from home through your VPN.").smallText()
                if model.live, let ledger = Shelf.read(model.profile.address), let date = ledger.tried {
                    Text(
                        "Last check: " + date.formatted(.relative(presentation: .named))
                            + (ledger.trouble == nil ? "" : ", no answer from the firewall")
                    ).smallText()
                }
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).panel()
        }.switches().sheetFit(545, padding: 23, height: 760).sheetBar("Alerts") { ui.sheet = nil }
            .task(id: phase) {
                let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                blocked = on && status == .denied
            }
    }
    private var settings: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { open(url) }
        }.buttonStyle(Quiet()).wideOnPhone()
    }
    private func ask() {
        Task {
            let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            blocked = !allowed
            on = allowed
            // What is true right now is the starting point. Only changes after this are news.
            if allowed { Watcher.note(model) }
        }
    }
}
private struct KindRow: View {
    let kind: Warning.Kind
    @AppStorage private var on: Bool
    init(kind: Warning.Kind) {
        self.kind = kind
        _on = AppStorage(wrappedValue: kind.standard, kind.key, store: Shelf.settings)
    }
    var body: some View {
        Toggle(isOn: $on) {
            HStack(spacing: 13) {
                Image(systemName: kind.icon).symbolRenderingMode(.hierarchical).foregroundStyle(Color.accent).frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(kind.title).fontWeight(.medium)
                    Text(kind.detail).smallText()
                }
            }
        }
    }
}
#endif
