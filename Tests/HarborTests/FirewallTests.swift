import SwiftUI
import XCTest

@testable import Harbor

/// Several firewalls. Everything here uses a list in memory and an address where nothing answers.
@MainActor final class FirewallTests: XCTestCase {
    private var saved: [Profile] = []
    private func firewall(_ port: Int, _ name: String? = nil) -> Profile {
        Profile(address: "https://127.0.0.1:\(port)", key: "k\(port)", secret: "s", name: name)
    }
    private func monitor(_ list: [Profile]) async -> Monitor {
        saved = list
        let model = Monitor()
        model.keyring = Keyring(read: { self.saved }, write: { self.saved = $0 })
        await model.restore()
        return model
    }
    func testAddresses() {
        XCTAssertEqual(Profile(address: "https://Firewall.lan").id, Profile(address: "https://firewall.lan:443/").id)
        XCTAssertNotEqual(Profile(address: "https://firewall.lan").id, Profile(address: "https://firewall.lan:8443").id)
        XCTAssertEqual(Profile(address: "nonsense").id, "nonsense")
        XCTAssertEqual(firewall(1).title, "127.0.0.1:1")
        XCTAssertEqual(Profile(name: "", known: "fw").title, "fw")
    }
    func testStorage() throws {
        // A login saved by an earlier version.
        let old = Data(#"{"address":"https://a.test","key":"k","secret":"s","pin":"p"}"#.utf8)
        let list = try JSONDecoder().decode(Profile.Stored.self, from: old).list
        XCTAssertEqual(list, [Profile(address: "https://a.test", key: "k", secret: "s", pin: "p")])
        let both = list + [firewall(2, "Office")]
        let data = try JSONEncoder().encode(Profile.Stored(both))
        XCTAssertEqual(try JSONDecoder().decode(Profile.Stored.self, from: data).list, both)
        // An earlier version still finds the open one.
        let plain = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(plain?["address"] as? String, "https://a.test")
    }
    func testProfileSettingsAndHistoryFollowFirewall() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var home = firewall(1, "Home")
        home.apiVersion = .legacy
        home.known = "router"
        let office = firewall(2, "Office")
        saved = [home, office]
        let model = Monitor(historyRoot: root)
        model.keyring = Keyring(read: { self.saved }, write: { self.saved = $0 })
        await model.restore()
        let connection = model.permissions.id
        model.report("Home change", "")
        model.enforceReadOnly()
        home.readOnly = true
        let data = try JSONEncoder().encode(Profile.Stored(saved))
        XCTAssertEqual(try JSONDecoder().decode(Profile.Stored.self, from: data).list, [home, office])
        await model.open(office.id)
        XCTAssertNotEqual(connection, model.permissions.id)
        XCTAssertFalse(model.readOnly)
        XCTAssertTrue(model.history.isEmpty)
        model.report("Office change", "")
        await model.open(home.id)
        XCTAssertEqual(model.history.map(\.title), ["Home change"])
        await model.forget(home.id)
        XCTAssertEqual(model.history.map(\.title), ["Office change"])
        XCTAssertTrue(try ChangeHistoryStore(home.address, in: root).load().isEmpty)
        XCTAssertEqual(ChangeHistoryStore("https://HOME:443/", in: root).file, ChangeHistoryStore("https://home", in: root).file)
    }

    func testRollbackWithOnlySystemVersion() {
        let model = Monitor()
        model.live = true
        model.profile = firewall(3)
        model.firmware = ""
        let cache = APICompatibilityCache.shared
        defer { cache.reset(for: model.address) }
        cache.setVersion(OPNsenseVersion(major: 26, minor: 1), for: model.address)
        XCTAssertTrue(model.usesTimer(for: .rule))
        XCTAssertFalse(model.usesTimer(for: .forward))
        model.profile.apiVersion = .v26_7
        XCTAssertFalse(model.usesTimer(for: .rule))
        model.profile.apiVersion = .automatic
        model.firmware = "26.7.1"
        XCTAssertFalse(model.usesTimer(for: .rule))
    }

    func testSwitching() async {
        let model = await monitor([firewall(1, "Home"), firewall(2, "Office")])
        XCTAssertEqual(model.firewalls.map(\.title), ["Home", "Office"])
        XCTAssertEqual(model.applianceName, "Home")
        model.rows[.rules] = [["description": "Home rule"]]
        model.report("Changed at home", "")
        await model.open("127.0.0.1:2")
        XCTAssertEqual(model.profile.title, "Office")
        XCTAssertEqual(saved.map(\.title), ["Office", "Home"], "Opens again at the next launch")
        XCTAssertNil(model.rows[.rules], "Nothing of the other firewall stays on screen")
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertEqual(model.notice, "")
        await model.open("127.0.0.1:1")
        XCTAssertEqual(model.history.map(\.title), ["Changed at home"])
        model.tryDemo()
        XCTAssertTrue(model.history.isEmpty)
        await model.returnFromDemo()
        XCTAssertEqual(model.history.map(\.title), ["Changed at home"])
        await model.open("unknown")
        XCTAssertEqual(model.profile.title, "Home")
    }
    #if os(macOS)
        func testSettingsFitTheScreen() async throws {
            _ = NSApplication.shared
            let model = await monitor((1...10).map { firewall($0) })
            let host = NSHostingView(rootView: ConnectionSheet(model: model, draft: model.profile).environment(model).environment(Workspace()))
            let screen = try XCTUnwrap(NSScreen.main, "Needs a display").visibleFrame.height
            XCTAssertGreaterThan(host.fittingSize.height, 470)
            XCTAssertLessThanOrEqual(host.fittingSize.height, max(480, screen - 70))
        }
    #endif
    func testNoSwitchDuringAChange() async {
        let model = await monitor([firewall(1), firewall(2)])
        model.writing = true
        await model.open("127.0.0.1:2")
        await model.forget("127.0.0.1:1")
        XCTAssertEqual(model.profile.id, "127.0.0.1:1")
        model.writing = false
        model.updating = true
        await model.open("127.0.0.1:2")
        XCTAssertEqual(model.profile.id, "127.0.0.1:1")
        XCTAssertEqual(saved.count, 2)
    }
    func testQuickSwitchingEndsAtTheLast() async {
        let model = await monitor([firewall(1), firewall(2), firewall(3)])
        async let first: Void = model.open("127.0.0.1:2")
        async let second: Void = model.open("127.0.0.1:3")
        _ = await (first, second)
        XCTAssertEqual(model.profile.id, saved[0].id)
        XCTAssertEqual(Set(saved.map(\.id)), ["127.0.0.1:1", "127.0.0.1:2", "127.0.0.1:3"])
    }
    func testNamesAndForgetting() async {
        let model = await monitor([firewall(1, "Home"), firewall(2, "Home")])
        XCTAssertEqual(model.label(model.firewalls[0]), "Home (127.0.0.1:1)")
        model.rename("127.0.0.1:2", "  Office ")
        XCTAssertEqual(saved[1].name, "Office")
        XCTAssertEqual(model.label(model.firewalls[0]), "Home")
        model.rename("127.0.0.1:1", "")
        XCTAssertEqual(model.profile.title, "127.0.0.1:1")
        await model.forget("127.0.0.1:1")
        XCTAssertEqual(model.profile.title, "Office", "The next one opens")
        XCTAssertTrue(model.live)
        await model.forget("127.0.0.1:2")
        XCTAssertFalse(model.live)
        XCTAssertTrue(saved.isEmpty && model.firewalls.isEmpty)
    }
    func testFromTheMac() async {
        let model = await monitor([])
        XCTAssertFalse(model.live)
        var answer = await model.adopt([firewall(1), firewall(2)])
        XCTAssertEqual(answer.added.count, 2)
        XCTAssertNotNil(answer.issue, "Nothing answers there")
        XCTAssertTrue(model.live)
        XCTAssertEqual(model.profile.id, "127.0.0.1:1")
        model.rename("127.0.0.1:2", "Mine")
        var other = firewall(2, "Theirs")
        other.key = "other"
        answer = await model.adopt([firewall(3), other])
        XCTAssertEqual(answer.added.map(\.id), ["127.0.0.1:3"])
        XCTAssertEqual(model.profile.id, "127.0.0.1:1", "The open one stays open")
        XCTAssertEqual(saved.map(\.id), ["127.0.0.1:1", "127.0.0.1:2", "127.0.0.1:3"])
        XCTAssertEqual(saved[1].title, "Mine")
        XCTAssertEqual(saved[1].key, "k2")
    }
    func testAFailedNewOneChangesNothing() async {
        let model = await monitor([firewall(1, "Home")])
        await model.refresh(connecting: firewall(2), adding: true)
        XCTAssertFalse(model.error.isEmpty)
        XCTAssertEqual(saved.map(\.title), ["Home"])
        XCTAssertEqual(model.profile.title, "Home")
    }
}
