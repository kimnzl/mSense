import XCTest

@testable import Harbor

final class WatchTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let all = Set(Warning.Kind.allCases)
    func reading(
        _ minutes: Double, wan: String = "Online", services: [String: Bool] = ["Unbound": true, "SSH": false],
        macs: [String] = ["aa"], update: String = "", bytes: Double = 0
    ) -> Snapshot {
        var info = FirmwareInfo()
        info.version = "26.1"
        info.state = update.isEmpty ? .current : .update
        info.target = update
        return Snapshot(
            rows: [
                .gateways: [
                    ["name": "WAN", "status_translated": wan, "delay": "8.43 ms", "loss": "0.0 %"],
                    ["name": "LTE", "status_translated": "Online"],
                ],
                .services: services.sorted { $0.key < $1.key }.map { ["description": $0.key, "running": $0.value ? "1" : "0"] },
                .devices: macs.map { ["mac": $0, "ip": "192.168.1.9", "hostname": "Box " + $0, "intf_description": "LAN"] }
                    + [["mac": "ff", "ip": "192.0.2.1", "intf_description": "WAN"]],
                .system: [["name": "fw", "uptime": "1 day", "used": "25", "total": "100"]],
                .overview: [
                    ["name": "igb1", "label": "LAN", "received-bytes": "9e12", "sent-bytes": "9e12"],
                    ["name": "igb0", "label": "WAN", "received-bytes": String(bytes), "sent-bytes": String(bytes / 10)],
                ],
            ], update: info, date: start.addingTimeInterval(minutes * 60))
    }
    func testReading() {
        let s = reading(0, wan: "Offline", update: "26.1.1")
        XCTAssertEqual(s.headline, "WAN is down")
        XCTAssertEqual(s.level, .down)
        XCTAssertEqual(s.memory, 0.25)
        XCTAssertEqual(s.deviceCount, 2)
        XCTAssertEqual(s.devices?.map(\.mac), ["aa"], "The provider’s side is not a device of the user")
        XCTAssertEqual(s.wan?.name, "igb0")
        XCTAssertEqual(s.update, "26.1.1")
        XCTAssertEqual(reading(0).gate?.delay, "8.4 ms")
        XCTAssertEqual(reading(0, wan: "Offline (forced)").level, .attention)
        XCTAssertNil(Snapshot(rows: [:], update: nil).gateways)
    }
    func testFirstReadingIsNoNews() {
        var ledger = Ledger(address: "a")
        XCTAssertEqual(ledger.take(reading(0, wan: "Offline", update: "26.1.1"), kinds: all), [])
        XCTAssertEqual(ledger.take(reading(1, wan: "Offline", update: "26.1.1"), kinds: all), [])
    }
    func testGateway() {
        var ledger = Ledger(address: "a")
        _ = ledger.take(reading(0), kinds: all)
        XCTAssertTrue(ledger.doubts(reading(1, wan: "Offline")))
        XCTAssertEqual(ledger.take(reading(1, wan: "Offline"), kinds: all).map(\.title), ["WAN is down"])
        XCTAssertFalse(ledger.doubts(reading(2, wan: "Offline")))
        XCTAssertEqual(ledger.take(reading(2, wan: "Offline"), kinds: all), [])
        XCTAssertEqual(ledger.take(reading(3, wan: "Packetloss"), kinds: all), [])
        XCTAssertEqual(ledger.take(reading(4, wan: "Offline"), kinds: all), [], "Still the same outage")
        XCTAssertEqual(ledger.take(reading(5), kinds: all).map(\.title), ["WAN is back"])
        XCTAssertEqual(ledger.take(reading(6, wan: "Offline (forced)"), kinds: all), [])
    }
    func testServicesUpdatesAndDevices() {
        var ledger = Ledger(address: "a")
        _ = ledger.take(reading(0), kinds: all)
        let news = ledger.take(
            reading(1, services: ["Unbound": false, "SSH": false], macs: ["aa", "bb"], update: "26.1.1"), kinds: all)
        XCTAssertEqual(news.map(\.title), ["Unbound stopped", "OPNsense 26.1.1 is ready", "New device on your network"])
        XCTAssertEqual(news.map(\.section), [.services, .system, .devices])
        XCTAssertEqual(
            ledger.take(reading(2, services: ["Unbound": false, "SSH": false], macs: ["bb"], update: "26.1.1"), kinds: all), [])
        XCTAssertEqual(ledger.take(reading(3, macs: ["aa", "bb"], update: "26.1.2"), kinds: all).count, 1)
    }
    func testChoicesAndWatching() {
        var ledger = Ledger(address: "a")
        _ = ledger.take(reading(0), kinds: [.internet])
        XCTAssertEqual(ledger.take(reading(1, macs: ["aa", "bb"], update: "2"), kinds: [.internet]), [])
        XCTAssertEqual(ledger.take(reading(2, macs: ["aa", "bb"], update: "2"), kinds: all), [], "Switching on starts from now")
        XCTAssertEqual(ledger.take(reading(3, wan: "Offline", macs: ["aa", "bb", "cc"], update: "2"), kinds: all, watching: true), [])
        XCTAssertEqual(
            ledger.take(reading(4, wan: "Offline", macs: ["aa", "bb", "cc"], update: "2"), kinds: all).map(\.kind), [.device],
            "An outage was on screen. A new device is easy to miss there.")
        XCTAssertEqual(ledger.take(reading(1), kinds: all), [], "Older than what is known")
    }
    func testSilence() {
        var ledger = Ledger(address: "a")
        _ = ledger.take(reading(0), kinds: all)
        XCTAssertEqual(ledger.miss("x", near: false, kinds: all), [])
        XCTAssertEqual(ledger.miss("x", near: false, kinds: all), [])
        XCTAssertEqual(ledger.miss("x", near: true, kinds: all), [])
        XCTAssertEqual(ledger.miss("x", near: true, kinds: all).count, 1)
        XCTAssertEqual(ledger.miss("x", near: true, kinds: all), [])
        XCTAssertEqual(ledger.trouble, "x")
        XCTAssertEqual(ledger.latest?.headline, "Online", "The last state stays")
        XCTAssertEqual(ledger.take(reading(9), kinds: all).map(\.title), ["Your firewall is answering again"])
        XCTAssertNil(ledger.trouble)
    }
    func testMissingPartsKeepTheirLastValue() {
        var ledger = Ledger(address: "a")
        _ = ledger.take(reading(0), kinds: all)
        _ = ledger.take(Snapshot(rows: [.system: [["uptime": "2 days"]]], update: nil, date: start.addingTimeInterval(60)), kinds: all)
        XCTAssertEqual(ledger.latest?.gateways?.count, 2)
        XCTAssertEqual(ledger.latest?.uptime, "2 days")
        XCTAssertEqual(ledger.take(reading(2, wan: "Offline"), kinds: all).count, 1)
    }
    func testTraffic() {
        var ledger = Ledger(address: "a")
        for i in 0...4 { _ = ledger.take(reading(Double(i) * 30, bytes: Double(i) * 1.8e9), kinds: []) }
        XCTAssertEqual(ledger.spans.count, 4)
        XCTAssertEqual(ledger.spans[0].rates.down, 8, accuracy: 0.001)
        let end = start.addingTimeInterval(7200)
        let steps = ledger.steps(24, end: end)
        XCTAssertNil(steps[0])
        XCTAssertEqual(steps[23]!.received, 3.6e9, accuracy: 1)
        XCTAssertEqual(ledger.steps(1, end: end)[0]!.received, 7.2e9, accuracy: 1)
        _ = ledger.take(reading(150, bytes: 5), kinds: [])
        XCTAssertEqual(ledger.spans.count, 4, "A restart of the counters is not traffic")
        _ = ledger.take(reading(151, bytes: 10), kinds: [])
        _ = ledger.take(reading(152, bytes: 15), kinds: [])
        XCTAssertEqual(ledger.spans.count, 5, "Short readings are joined")
    }
    func testStoreTellsOnce() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(atPath: file.path + ".lock")
        }
        Shelf.change("a", file: file) { _ = $0.take(reading(0), kinds: all) }
        let told = NSLock()
        nonisolated(unsafe) var count = 0
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            let news = Shelf.change("a", file: file) { $0.take(reading(Double(i + 1), wan: "Offline"), kinds: all) }.1
            told.withLock { count += news.count }
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(Shelf.read("a", file: file)?.address, "a")
        Shelf.change("b", file: file) { _ in }
        XCTAssertNil(Shelf.read("b", file: file)?.latest, "Another firewall starts empty")
        XCTAssertNotNil(Shelf.read("a", file: file)?.latest, "and leaves the first alone")
        Shelf.clear("a", file: file)
        XCTAssertNil(Shelf.read("a", file: file))
        XCTAssertNotNil(Shelf.read("b", file: file))
        // The file of the version before, with one firewall.
        var old = Ledger(address: "c")
        _ = old.take(reading(0), kinds: all)
        try JSONEncoder().encode(old).write(to: file)
        XCTAssertEqual(Shelf.read("c", file: file), old)
    }
    func testNetworkAndLinks() {
        XCTAssertTrue(Network.same("192.168.1.20", "192.168.1.1", mask: "255.255.255.0"))
        XCTAssertFalse(Network.same("192.168.2.20", "192.168.1.1", mask: "255.255.255.0"))
        XCTAssertFalse(Network.same("10.0.0.1", "firewall.local", mask: "255.0.0.0"))
        for id in SectionID.allCases { XCTAssertEqual(SectionID(link: id.url.host()), id) }
        XCTAssertNil(SectionID(link: nil))
        XCTAssertTrue(Probe.unanswered(URLError(.timedOut)))
        XCTAssertFalse(Probe.unanswered(URLError(.cannotConnectToHost, userInfo: ["_kCFStreamErrorCodeKey": 61])))
        XCTAssertFalse(Probe.unanswered(URLError(.notConnectedToInternet)))
        XCTAssertEqual(API.extendedTimeouts[Resource.blocklist.applyPath], 180)
        XCTAssertEqual(API.extendedTimeouts["trafficshaper/service/reconfigure"], 180)
    }
    #if os(iOS)
        func testOldLoginMovesToWidgets() throws {
            guard try Profile.read() == nil else { throw XCTSkip("A firewall is connected here") }
            defer { try? Profile.forget() }
            var old = Profile.query
            old[kSecValueData as String] = try JSONEncoder().encode(Profile(address: "https://old.test", key: "k", secret: "s"))
            old[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            old[kSecAttrAccessGroup as String] = try ownGroup()
            XCTAssertEqual(SecItemAdd(old as CFDictionary, nil), errSecSuccess)
            for _ in 0..<2 {
                Profile.share()
                XCTAssertEqual(try groups(), [Shelf.group])
                XCTAssertEqual(try Profile.read()?.address, "https://old.test")
            }
            try Profile.keep([Profile(address: "https://new.test", key: "k", secret: "s")])
            XCTAssertEqual(try Profile.read()?.address, "https://new.test")
            XCTAssertEqual(try groups(), [Shelf.group])
            try Profile.forget()
            XCTAssertNil(try Profile.read())
            try Profile.keep([Profile(address: "https://new.test", key: "k", secret: "s")])
            XCTAssertEqual(try groups(), [Shelf.group])
        }
        /// The group the app’s own items land in when none is named.
        private func ownGroup() throws -> String {
            var probe: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "watch-tests", kSecValueData as String: Data(),
            ]
            probe[kSecReturnAttributes as String] = true
            var found: CFTypeRef?
            SecItemAdd(probe as CFDictionary, &found)
            probe[kSecValueData as String] = nil
            probe[kSecReturnAttributes as String] = nil
            SecItemDelete(probe as CFDictionary)
            return try XCTUnwrap((found as? [String: Any])?[kSecAttrAccessGroup as String] as? String)
        }
        private func groups() throws -> [String] {
            var q = Profile.query
            q[kSecReturnAttributes as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitAll
            var found: CFTypeRef?
            SecItemCopyMatching(q as CFDictionary, &found)
            return (found as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccessGroup as String] as? String }
        }
    #endif
}
