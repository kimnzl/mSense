import Foundation
import XCTest

@testable import Harbor

@MainActor final class ChangeHistoryTests: XCTestCase {
    func testRestoreAndSwitch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Monitor(historyRoot: root)
        XCTAssertTrue(first.historyIssue.isEmpty)
        first.report("Demo only", "Simulated")
        first.profile.address = "https://Firewall.local"
        first.live = true
        first.openHistory()
        XCTAssertTrue(first.history.isEmpty)
        first.report("Applied", "DNS rule", ai: true)
        first.logFailure("Add rule", stage: "Verify", reason: "Timeout", ai: true, unconfirmed: true)
        XCTAssertTrue(first.historyIssue.isEmpty, first.historyIssue)
        let reopened = Monitor(historyRoot: root)
        XCTAssertEqual(reopened.history.map(\.title), ["Demo only"])
        reopened.live = true
        reopened.profile.address = "https://firewall.local"
        reopened.openHistory()
        XCTAssertEqual(reopened.history.map(\.id), first.history.map(\.id))
        XCTAssertEqual(reopened.history.map(\.date), first.history.map(\.date))
        XCTAssertEqual(reopened.history.map(\.diagnostic), first.history.map(\.diagnostic))
        XCTAssertEqual(reopened.history.map(\.status), ["Unconfirmed", "Succeeded"])
        reopened.tryDemo()
        XCTAssertEqual(reopened.history.map(\.title), ["Demo only"])
        try ChangeHistoryStore(first.address, in: root).erase()
        first.openHistory()
        XCTAssertTrue(first.history.isEmpty)
        XCTAssertEqual(Monitor(historyRoot: root).history.count, 1)
    }

    func testRetentionAndUnreadableFile() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChangeHistoryStore("Demo firewall", in: root)
        try store.erase()
        let entries = (0...200).map { HistoryEntry(title: String($0), details: "", success: true) }
        try store.save(entries)
        XCTAssertEqual(try store.load().map(\.id), entries.prefix(200).map(\.id))
        let damaged = Data("unreadable".utf8)
        try damaged.write(to: store.file)
        let model = Monitor(historyRoot: root)
        XCTAssertFalse(model.historyIssue.isEmpty)
        model.report("New action", "Local")
        XCTAssertEqual(model.history.count, 1)
        XCTAssertEqual(try Data(contentsOf: store.file), damaged)
    }
}
