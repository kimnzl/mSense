import XCTest

@testable import Harbor

final class DiagnosticsTests: XCTestCase {
    func testEditorChecksOnlyReadBlankForms() async throws {
        for kind in Resource.allCases {
            let client = PolicyClient { path, body in
                XCTAssertNil(body)
                XCTAssertEqual(path, kind.root + "/get" + kind.noun)
                throw AccessDenied(privileges: ["Test privilege"], write: false, endpoint: path)
            }
            let result = try await APICheck.read(kind, from: client)
            XCTAssertEqual(result.status, "Access denied")
            XCTAssertTrue(result.message.contains("Test privilege"))
        }
    }

    func testReadableUnavailableAndFailedChecks() async throws {
        let accessible = PolicyClient { _, _ in Data(#"{"alias":{"enabled":"1"}}"#.utf8) }
        let unavailable = PolicyClient { path, _ in throw try XCTUnwrap(API.unavailableFeature(path)) }
        let broken = PolicyClient { _, _ in throw Problem("Private firewall.example.test") }
        let results = try await [
            APICheck.read(.alias, from: accessible), APICheck.read(.forward, from: unavailable),
            APICheck.read(.host, from: broken),
        ]
        XCTAssertEqual(results.map(\.status), ["Readable", "Unavailable", "Check failed"])
        let report = APICheck.report(results, firmware: "26.1.6_2", mode: .automatic)
        XCTAssertTrue(report.contains("26.1"))
        XCTAssertTrue(report.contains("firewall/d_nat/getRule"))
        XCTAssertFalse(report.contains("firewall.example.test"))
    }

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

extension DiagnosticsTests {
    @MainActor func testPermissionRefreshIsScopedAndDemoResetsIt() async throws {
        let model = Monitor()
        model.live = true
        let denied = AccessDenied(privileges: ["Firewall: Alias: Edit"], write: false)
        let client = PolicyClient { _, _ in throw denied }
        model.permissions.record(try await APICheck.read(.alias, from: client))
        XCTAssertNotNil(model.editRestriction(.alias))
        XCTAssertFalse(model.pageBlocked(.aliases))
        XCTAssertNil(model.editRestriction(.rule))
        model.permissions.record(.aliases, error: denied)
        XCTAssertTrue(model.pageBlocked(.aliases))
        model.permissions.record(.aliases, error: URLError(.timedOut))
        XCTAssertTrue(model.pageBlocked(.aliases))
        model.permissions.record(.aliases, error: nil)
        XCTAssertFalse(model.pageBlocked(.aliases))
        let ok = PolicyClient { _, _ in Data(#"{"alias":{"enabled":"1"}}"#.utf8) }
        model.permissions.record(try await APICheck.read(.alias, from: ok))
        XCTAssertNil(model.editRestriction(.alias))
        model.permissions.record(.rules, error: URLError(.timedOut))
        XCTAssertFalse(model.pageBlocked(.rules))
        model.permissions.record(.nat, error: API.unavailableFeature("firewall/d_nat/searchRule"))
        XCTAssertTrue(model.pageBlocked(.nat))
        model.tryDemo()
        XCTAssertTrue(model.permissions.pages.isEmpty)
        XCTAssertNil(model.editRestriction(.forward))
    }

    @MainActor func testExplicitReadOnlyVersusUnexplained500() async throws {
        let model = Monitor()
        model.live = true
        let path = "firewall/filter/setRule"
        let generic = API.firewallError(Data(), code: 500, path: path, write: true)
        model.recordWriteFailure(generic, resource: .rule)
        XCTAssertFalse(model.readOnly)
        let denied = API.accessDenied(for: path, body: Data())
        model.recordWriteFailure(denied, resource: .rule)
        XCTAssertNotNil(model.editRestriction(.rule))
        XCTAssertNil(model.editRestriction(.alias))
        let marker = Data(#"{"errorMessage":"User denied for write access (user-config-readonly set)"}"#.utf8)
        let error = API.firewallError(marker, code: 500, path: path, write: true)
        model.recordWriteFailure(
            CommitFailure(message: "Save", revision: nil, started: nil, permissionFailure: error), resource: .rule)
        XCTAssertTrue(model.readOnly)
        XCTAssertTrue(model.vpnBlocked)
        XCTAssertTrue(model.updatesBlocked)
        XCTAssertTrue(Resource.allCases.allSatisfy { model.editRestriction($0) != nil })
        let saved = try JSONEncoder().encode(model.profile)
        XCTAssertTrue(try JSONDecoder().decode(Profile.self, from: saved).readOnly)
        XCTAssertFalse(try JSONDecoder().decode(Profile.self, from: Data("{}".utf8)).readOnly)
        let proposal = Proposal(step: .change(EditRequest(resource: .alias)), reason: "Example")
        XCTAssertNotNil(proposal.previewReason(model))
        let context = try AIContext.data(model, refs: AIRefs(), forms: [:], extra: [])
        let root = try API.object(Data(context.utf8))
        XCTAssertEqual(root["readOnly"] as? Bool, true)
        XCTAssertTrue((root["previewOnly"] as? [String])?.contains("alias") == true)
        do {
            _ = try await model.prepare(EditRequest(resource: .alias))
            XCTFail("Opened a writable editor")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Read-only")) }
    }

    func testReadOnlyBlocksPostsBeforeOpeningConnection() async throws {
        var profile = Profile(address: "https://127.0.0.1:1")
        profile.readOnly = true
        let api = API(profile)
        defer { api.session.invalidateAndCancel() }
        for path in [
            "firewall/filter/setRule", "firewall/d_nat/toggleRule", "wireguard/general/set",
            "core/service/restart/test", "core/firmware/update", "core/backup/revertBackup",
        ] {
            do {
                _ = try await api.request(path, body: Data())
                XCTFail("Unexpected write")
            } catch { XCTAssertTrue(error.localizedDescription.contains("Read-only")) }
        }
    }

    func testSuggestedDifferencesOnlyShowChangesAndNormalizeForwardState() throws {
        let schema = try FormSchema(
            ["rule": ["disabled": "0", "descr": "Before", "interface": "wan"]], resource: .forward)
        var request = EditRequest(resource: .forward, intent: .edit, seed: ["descr": "After", "interface": "wan"])
        var changes = SuggestedField.differences(request, schema: schema)
        XCTAssertEqual(changes.map(\.id), ["descr"])
        XCTAssertEqual(changes.first?.current, "Before")
        XCTAssertEqual(changes.first?.proposed, "After")
        request.intent = .disable
        changes = SuggestedField.differences(request, schema: schema)
        XCTAssertEqual(changes.first?.current, "Enabled")
        XCTAssertEqual(changes.first?.proposed, "Disabled")
        XCTAssertEqual(SuggestedField.differences(request, schema: nil).first?.current, "Unknown")
        request.intent = .enable
        XCTAssertTrue(SuggestedField.differences(request, schema: schema).isEmpty)
    }
}
