import XCTest

@testable import Harbor

final class DiagnosticsTests: XCTestCase {
    func testHistoryFilterCombinesTermsSourceAndOutcome() {
        let failed = HistoryEntry(title: "Edit rule", details: "HTTP 500", success: false, ai: true, stage: "Save")
        var unknown = failed
        unknown.unconfirmed = true
        var manual = failed
        manual.ai = false
        let entries = [unknown, manual, failed]
        var filter = HistoryFilter(query: "save  500 RULE", outcome: .failed, aiOnly: true)
        XCTAssertEqual(entries.filter(filter.matches).map(\.status), ["Failed"])
        filter.outcome = .unconfirmed
        XCTAssertEqual(entries.filter(filter.matches).map(\.status), ["Unconfirmed"])
        filter.outcome = .all
        filter.aiOnly = false
        XCTAssertEqual(entries.filter(filter.matches).count, 3)
        filter.query = "Apply"
        XCTAssertTrue(entries.filter(filter.matches).isEmpty)
    }
}
