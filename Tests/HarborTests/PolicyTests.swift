import XCTest

@testable import Harbor

/// In-memory OPNsense model. Only synthetic data is used in write tests.
private actor ApplianceDouble {
    enum Failure {
        case none, validation, lostApply, badSavepoint, missingUUID, wrongReadback, denied, missingConfirmation
        case rejectedSave, lostSave
    }
    private let fail: Failure
    private var records: [String: Row] = [Demo.uuid(1): Demo.rules[0]]
    private var point: [String: Row]?
    var requests: [String] = []
    var payload: Row = [:]
    init(fail: Failure = .none) { self.fail = fail }
    nonisolated func client() -> PolicyClient { PolicyClient { try await self.handle($0, $1) } }
    func concurrentChange(_ title: String = "Someone else's edit") { records[Demo.uuid(1)]?["description"] = title }
    func object(_ row: Row) -> Object {
        var fields: Object = row
        fields["uuid"] = nil
        let schema = Demo.schema(.rule, rows: Demo.rows)
        for (key, choices) in schema.options {
            var items: Object = [:]
            for option in choices {
                items[option.id] =
                    ["value": option.name, "selected": (row[key] ?? "").csv.contains(option.id) ? 1 : 0] as Object
            }
            fields[key] = items
        }
        return ["rule": fields]
    }
    func handle(_ path: String, _ data: Data?) throws -> Data {
        let components = path.split(separator: "/").map(String.init)
        let operation = components[2]
        let id = components.count > 3 ? components[3] : ""
        requests.append((data == nil ? "GET " : "POST ") + path)
        func pack(_ object: Object) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        if path == "core/backup/backups/this", data == nil {
            return try pack(["items":[["id":"config-1726231234.0097.xml","time":"1726231234.01","filesize":8000]]])
        }
        guard components.prefix(2).elementsEqual(["firewall", "filter"]) else { throw Problem("Unexpected resource") }
        if data == nil {
            switch operation {
            case "getRule":
                if id.isEmpty { return try pack(object(Demo.schema(.rule, rows: Demo.rows).values)) }
                guard var record = records[id] else { return try pack([:]) }
                if fail == .wrongReadback && point != nil { record["description"] = "Not the proposed value" }
                return try pack(object(record))
            case "searchRule": return try pack(["rows": Array(records.values)])
            case "listNetworkSelectOptions":
                return try pack(["networks": ["items": ["any": "Any", "lan": "LAN network"]]])
            case "listPortSelectOptions": return try pack(["ports": ["items": ["https": "HTTPS"]]])
            default: throw Problem("Unexpected read")
            }
        }
        if fail == .denied { throw Problem("Denied") }
        switch operation {
        case "savepoint":
            point = records
            return try pack([
                "status": "ok", "retention": fail == .badSavepoint ? "0" : "10", "revision": "1726231234.01",
            ])
        case "addRule", "setRule":
            if fail == .validation {
                return try pack([
                    "result": "failed", "validations": ["rule.destination_port": ["Invalid port", "Use an alias"]],
                ])
            }
            guard let rule = try API.object(data!)["rule"] as? Row else { throw Problem("No rule in request") }
            payload = rule
            if fail == .rejectedSave { throw Problem("HTTP 500") }
            let target = id.isEmpty ? Demo.uuid(2) : id
            var result = records[target] ?? Demo.schema(.rule, rows: Demo.rows).values
            result.merge(rule) { _, new in new }
            result["uuid"] = target
            records[target] = result
            if fail == .lostSave { throw Problem("HTTP 500") }
            return try pack(["result": "saved", "uuid": fail == .missingUUID ? "" : target])
        case "toggleRule":
            guard components.count == 5, ["0", "1"].contains(components[4]) else {
                throw Problem("Explicit target state required")
            }
            records[id]?["enabled"] = components[4]
            return try pack(["result": components[4] == "1" ? "Enabled" : "Disabled"])
        case "delRule":
            records[id] = nil
            return try pack(["result": "deleted"])
        case "apply":
            if fail == .lostApply { throw URLError(.timedOut) }
            return try pack(["status": "OK\n"])
        case "cancelRollback":
            if fail == .missingConfirmation { return try pack([:]) }
            point = nil
            return try pack(["status": ""])
        case "revert":
            if let point { records = point }
            return try pack(["status": "ok"])
        default: throw Problem("Unrecognized change")
        }
    }
}

final class PolicyTests: XCTestCase {
    func testDefaultLANRuleProtection() async throws {
        XCTAssertEqual(["descr": "  default ALLOW LAN  to any rule  "].defaultLANRule, .ipv4)
        XCTAssertEqual(["label": "Default allow LAN IPv6 to any rule"].defaultLANRule, .ipv6)
        XCTAssertNil(["description": "Default allow LAN to any rule copy"].defaultLANRule)
        for rule in DefaultLANRule.allCases {
            let appliance = ApplianceDouble()
            let client = appliance.client()
            let row = Demo.rules[0]
            // The list and a saved suggestion can both predate the protected name.
            await appliance.concurrentChange(rule.rawValue)
            for intent in [Intent.edit, .disable, .remove, .log] {
                var change = try await client.prepare(EditRequest(intent: intent, row: row))
                if intent == .edit { change.fields["description"] = "Renamed" }
                XCTAssertEqual(change.protectedLANRule, rule)
                for timed in [false, true] {
                    do {
                        _ = try await client.commit(change, timed: timed)
                        XCTFail("Changed a protected rule without confirmation")
                    } catch { XCTAssertEqual(error.localizedDescription, rule.warning) }
                }
            }
            do {
                _ = try await client.prepare(EditRequest(intent: .disable, row: row, proposed: "Old suggestion"))
                XCTFail("Accepted a stale AI action")
            } catch { XCTAssertEqual(error.localizedDescription, rule.aiRefusal) }
            let calls = await appliance.requests
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST") })

            let copy = try await client.prepare(EditRequest(intent: .duplicate, row: row))
            XCTAssertNil(copy.protectedLANRule)
            XCTAssertTrue(copy.startsDisabled)
            let disable = try await client.prepare(EditRequest(intent: .disable, row: row))
            XCTAssertFalse(disable.startsDisabled)
            _ = try await client.commit(disable, timed: false, lockoutConfirmed: true)
            var disabled = row
            disabled["enabled"] = "0"
            let enable = try await client.prepare(EditRequest(intent: .enable, row: disabled))
            XCTAssertEqual(enable.protectedLANRule, rule)
            _ = try await client.commit(enable, timed: true, lockoutConfirmed: true)
        }
    }

    func testCreateAndKeep() async throws {
        let appliance = ApplianceDouble()
        let client = appliance.client()
        var change = try await client.prepare(EditRequest())
        XCTAssertFalse(change.fields.isEnabled)
        XCTAssertEqual(change.reviewState, "Starts disabled")
        change.fields["enabled"] = "1"
        XCTAssertFalse(change.startsDisabled)
        XCTAssertEqual(change.reviewState, "Will be enabled")
        change.fields["enabled"] = "0"
        XCTAssertEqual(change.fields["action"], "block")
        XCTAssertEqual(change.fields["interface"], "lan")
        XCTAssertFalse(change.errors().isEmpty)
        change.fields["description"] = "Guest DNS"
        change.fields["destination_net"] = "(self)"
        change.fields["destination_port"] = "53"
        change.fields["protocol"] = "UDP"
        let receipt = try await client.commit(change, timed: true)
        XCTAssertEqual(receipt.uuid, Demo.uuid(2))
        let calls = await appliance.requests
        XCTAssertEqual(
            Array(calls.suffix(5)),
            [
                "POST firewall/filter/savepoint", "GET core/backup/backups/this", "POST firewall/filter/addRule",
                "POST firewall/filter/apply/1726231234.0097", "GET firewall/filter/getRule/" + Demo.uuid(2),
            ])
        XCTAssertFalse(calls.contains { $0.contains("cancelRollback") })
        try await client.keep(XCTUnwrap(receipt.revision))
        let last = await appliance.requests.last
        XCTAssertEqual(last, "POST firewall/filter/cancelRollback/1726231234.0097")
    }
    func testAIRenameAfterServerError() async throws {
        let name = "Allow Tailscale to firewall – TCP/UDP 41641"
        let request = EditRequest(intent: .edit, row: Demo.rules[0], seed: ["description": name], proposed: "Rename")
        for failure in [ApplianceDouble.Failure.none, .rejectedSave, .lostSave] {
            let appliance = ApplianceDouble(fail: failure)
            let client = appliance.client()
            let change = try await client.prepare(request).filled(with: request.seed)
            do {
                _ = try await client.commit(change, timed: false)
                XCTAssertEqual(failure, .none)
            } catch let error as CommitFailure {
                XCTAssertEqual(error.stage, "Save")
                XCTAssertTrue(error.message.contains("HTTP 500"))
                XCTAssertTrue(error.message.contains("Description"))
                XCTAssertTrue(error.message.contains(failure == .lostSave ? "match the proposal" : "unchanged"))
            }
            let calls = await appliance.requests
            let patch = await appliance.payload
            XCTAssertEqual(patch, ["description": name])
            XCTAssertEqual(calls.filter { $0.contains("/setRule/") }.count, 1)
            XCTAssertEqual(calls.filter { $0.contains("/apply") }.count, failure == .none ? 1 : 0)
            XCTAssertEqual(calls.last, "GET firewall/filter/getRule/" + Demo.uuid(1))
        }
    }

    func testGenericSaveErrorSuggestsCheckingReadOnlyAccess() {
        for (path, code, write, expected) in [
            ("firewall/filter/set_rule", 500, true, true),
            ("firewall/d_nat/toggleRule", 500, true, true),
            ("firewall/filter/get_rule", 500, false, false),
            ("firewall/filter/searchRule", 500, true, false),
            ("firewall/filter/set_rule", 503, true, false),
        ] {
            let issue = API.firewallError(Data(), code: code, path: path, write: write)
            XCTAssertEqual(issue.localizedDescription.contains("System: Deny config write"), expected)
        }
    }

    func testFirewallHTTPDiagnosticsExcludeRawServerData() {
        let path = "firewall/filter/set_rule/" + Demo.uuid(1)
        for (body, expected) in [
            (#"{"errorMessage":"User PRIVATE denied for write access (user-config-readonly set)"}"#, "read-only"),
            (#"{"message":"No space left on device PRIVATE"}"#, "storage"),
            (#"{"error":"validation failed PRIVATE"}"#, "validation"),
            ("<html>PRIVATE</html>", "system logs"),
        ] {
            let problem = API.firewallError(Data(body.utf8), code: 500, path: path, write: true)
            XCTAssertTrue(problem.localizedDescription.contains("POST /api/firewall/filter/set_rule"))
            XCTAssertTrue(problem.localizedDescription.contains(expected))
            XCTAssertFalse(problem.localizedDescription.contains("PRIVATE"))
            XCTAssertFalse(problem.localizedDescription.contains(Demo.uuid(1)))
        }
    }

    func testEditPatchOnlyAndRestore() async throws {
        let appliance = ApplianceDouble()
        let client = appliance.client()
        var change = try await client.prepare(EditRequest(intent: .edit, row: Demo.rules[0]))
        change.fields["description"] = "New name"
        let receipt = try await client.commit(change, timed: true)
        let patch = await appliance.payload
        XCTAssertEqual(patch, ["description": "New name"])
        try await client.revert(XCTUnwrap(receipt.revision))
        let restored = try await client.read(.rule, uuid: receipt.uuid)
        XCTAssertEqual(restored.values["description"], Demo.rules[0]["description"])
    }
    func testExplicitDisableAndEnable() async throws {
        let appliance = ApplianceDouble()
        let client = appliance.client()
        var row = Demo.rules[0]
        for operation in [Intent.disable, .enable] {
            let change = try await client.prepare(EditRequest(intent: operation, row: row))
            let receipt = try await client.commit(change, timed: false)
            row["enabled"] = operation == .disable ? "0" : "1"
            XCTAssertNil(receipt.revision)
            let calls = await appliance.requests
            XCTAssertTrue(calls.contains("POST firewall/filter/toggleRule/" + Demo.uuid(1) + "/" + row["enabled"]!))
            XCTAssertTrue(calls.contains("POST firewall/filter/apply"))
        }
    }
    func testRemoveAndRollback() async throws {
        let appliance = ApplianceDouble()
        let client = appliance.client()
        let op = try await client.prepare(EditRequest(intent: .remove, row: Demo.rules[0]))
        let receipt = try await client.commit(op, timed: true)
        try await client.revert(XCTUnwrap(receipt.revision))
        let rule = try await client.read(.rule, uuid: receipt.uuid)
        XCTAssertEqual(rule.values["enabled"], "1")
    }
    func testUnsupportedOriginsAreNeverWritten() async throws {
        let appliance = ApplianceDouble()
        for extra in [
            ["legacy": "1"], ["is_automatic": "1"], ["associated-rule-id": "abc"], ["uuid": "../bad"], ["locked": "1"],
        ] {
            let row = Demo.rules[0].merging(extra) { _, new in new }
            for intent in [Intent.edit, .enable, .disable, .remove, .duplicate, .log] {
                do {
                    _ = try await appliance.client().prepare(EditRequest(intent: intent, row: row))
                    XCTFail("Opened non-editable record")
                } catch {}
            }
        }
        let requests = await appliance.requests
        XCTAssertTrue(requests.isEmpty)
    }
    func testConcurrentEditBlockedBeforeSavepoint() async throws {
        let appliance = ApplianceDouble()
        let client = appliance.client()
        let change = try await client.prepare(EditRequest(intent: .disable, row: Demo.rules[0]))
        await appliance.concurrentChange()
        do {
            _ = try await client.commit(change, timed: true)
            XCTFail("Overwrote newer edit")
        } catch {}
        let calls = await appliance.requests
        XCTAssertFalse(calls.contains { $0.hasPrefix("POST") })
    }
    func testErrorPathsDoNotRetryOrAutoKeep() async throws {
        for failure in [
            ApplianceDouble.Failure.denied, .badSavepoint, .missingUUID, .validation, .lostApply, .wrongReadback,
        ] {
            let appliance = ApplianceDouble(fail: failure)
            let client = appliance.client()
            var change = try await client.prepare(EditRequest())
            change.fields["description"] = "New test rule"
            do {
                _ = try await client.commit(change, timed: true)
                XCTFail("Should fail for \(failure)")
            } catch {
                if failure == .validation { XCTAssertTrue(error.localizedDescription.contains("Invalid port")) }
                if failure == .lostApply {
                    XCTAssertNotNil((error as? CommitFailure)?.revision)
                    XCTAssertEqual((error as? CommitFailure)?.stage, "Apply")
                }
                if failure == .wrongReadback { XCTAssertEqual((error as? CommitFailure)?.stage, "Verify") }
            }
            let calls = await appliance.requests
            XCTAssertFalse(calls.contains { $0.contains("cancelRollback") })
            XCTAssertLessThanOrEqual(calls.filter { $0.contains("addRule") }.count, 1)
            if failure != .wrongReadback && failure != .lostApply {
                XCTAssertFalse(calls.contains { $0.contains("apply") })
            }
            if failure == .badSavepoint || failure == .denied {
                XCTAssertFalse(calls.contains { $0.contains("addRule") })
            }
        }
    }
    func testNoBlankSuccess() async throws {
        let client = ApplianceDouble(fail: .missingConfirmation).client()
        do {
            try await client.keep("12345")
            XCTFail("Missing status cannot count as success")
        } catch {}
        for id in ["../get", "abc", "", "1/2", "1.3.1"] { XCTAssertFalse(PolicyClient.validRevision(id)) }
    }
    func testValidation() {
        XCTAssertTrue(PolicyClient.usesTimer(resource: .rule, version: "26.1.11_10"))
        XCTAssertFalse(PolicyClient.usesTimer(resource: .rule, version: "26.7.1"))
        XCTAssertFalse(PolicyClient.usesTimer(resource: .rule, version: "26.10"))
        XCTAssertFalse(PolicyClient.usesTimer(resource: .alias, version: "26.1.11"))
        for ip in ["10.0.0.0/8", "2001:db8::1/64", "192.168.1.10"] { XCTAssertNotNil(Change.addressFamily(ip)) }
        for ip in ["10.0.0.0/33", "2001:db8::1/129", "bad", "192.168.1.1//"] { XCTAssertNil(Change.addressFamily(ip)) }
        for port in ["80", "443", "8000-8010"] { XCTAssertTrue(Change.validPort(port, options: [])) }
        for port in ["0", "70000", "2-1", "-1", "8000::8010"] { XCTAssertFalse(Change.validPort(port, options: [])) }
    }
    func testSchemaAndRedaction() throws {
        let schema = try FormSchema(
            [
                "alias": [
                    "enabled": 1, "password": "sensitive",
                    "content": [
                        "server_a": ["value": "A", "selected": 1], "server_b": ["value": "B", "selected": 0],
                    ],
                ]
            ], resource: .alias)
        XCTAssertNil(schema.values["password"])
        XCTAssertEqual(schema.values["content"], "server_a")
        let row = JSONFields.row(
            [
                "type": "url", "content": "hidden", "username": "hidden", "password": "hidden", "private_key": "hidden",
                "name": "Public",
            ], section: .aliases)
        XCTAssertEqual(row, ["name": "Public", "type": "url"])
        let nested = PolicyClient.nested(["destination.port": "123", "destination.network": "wanip"])
        XCTAssertEqual(nested["destination"] as? Row, ["port": "123", "network": "wanip"])
    }
    func testConsoleScope() throws {
        let origin = try Profile().origin()
        for remote in [
            "http://192.168.1.1/", "https://192.168.1.1.example.com/", "https://192.168.1.1:8443/",
            "https://user@192.168.1.1/",
        ] {
            XCTAssertFalse(ConsoleRoute.allowed(URL(string: remote)!, origin: origin))
        }
        XCTAssertTrue(ConsoleRoute.allowed(URL(string: "https://192.168.1.1/firewall_rules.php")!, origin: origin))
        XCTAssertEqual(
            ConsoleRoute.legacy(["interface": "Guest"], interfaces: Demo.interfaces), "/firewall_rules.php?if=opt1")
    }
    @MainActor func testDemoNeverNeedsAConnection() async throws {
        let m = Monitor()
        var change = try await m.prepare(EditRequest())
        change.fields["description"] = "Demo change"
        m.simulate(change)
        XCTAssertEqual(m.managed.count, 8)
        XCTAssertFalse(m.live)
    }
}

extension PolicyTests {
    func testLegacyDraftDoesNotAdoptLegacyIdentity() throws {
        let data = Data(
            "description,enabled,@uuid,action,source_net,destination_net,protocol,interface,sequence\r\n\"Office, \"\"printer\"\"\",1,old-id,pass,lan,any,tcp,lan,99\r\n"
                .utf8)
        let rules = try LegacyExport.parse(data)
        XCTAssertEqual(rules.count, 1)
        let schema = Demo.schema(.rule, rows: Demo.rows)
        let draft = try LegacyExport.draft(rules[0], schema: schema)
        XCTAssertNil(draft["@uuid"])
        XCTAssertNil(draft["sequence"])
        XCTAssertEqual(draft["enabled"], "0")
        XCTAssertEqual(draft["protocol"], "TCP")
        XCTAssertEqual(draft["description"], "Office, \"printer\" · copy")
        XCTAssertThrowsError(try LegacyExport.draft(["unmapped": "important"], schema: schema))
        XCTAssertThrowsError(try LegacyExport.parse(Data("<html>not a csv</html>".utf8)))
    }
    func testInterfaceGrid() throws {
        let response = Data(
            #"{"rows":[{"device":"igb1","identifier":"lan","description":"LAN","config":{"privatekey":"hidden"},"status":"up"}]}"#
                .utf8)
        let list = try API.parse(response, .interfaces)
        XCTAssertEqual(list.count, 1)
        XCTAssertNil(list.first?["config"])
        XCTAssertEqual(list.first?["identifier"], "lan")
    }
    func testImportKeepsPadding() throws {
        var profile = Profile()
        try profile.importCredentials(Data("key=sample==\r\nsecret=test+++==\n".utf8))
        XCTAssertEqual(profile.key, "sample==")
        XCTAssertEqual(profile.secret, "test+++==")
        XCTAssertThrowsError(try profile.importCredentials(Data("key=missing".utf8)))
        XCTAssertThrowsError(try profile.importCredentials(Data("key=a\nkey=b\nsecret=c".utf8)))
    }
    func testValidationKeepsEditorAvailable() async throws {
        let client = ApplianceDouble(fail: .validation).client()
        var op = try await client.prepare(EditRequest())
        op.fields["description"] = "New"
        do {
            _ = try await client.commit(op, timed: true)
            XCTFail()
        } catch { XCTAssertTrue(error is ValidationFailure) }
    }
    func testRestoreIsVerified() async throws {
        let client = ApplianceDouble().client()
        var change = try await client.prepare(EditRequest())
        change.fields["description"] = "Test"
        let receipt = try await client.commit(change, timed: true)
        do {
            try await client.verifyRestoration(change, id: receipt.uuid)
            XCTFail("Unrestored state was accepted")
        } catch {}
        try await client.revert(XCTUnwrap(receipt.revision))
        try await client.verifyRestoration(change, id: receipt.uuid)
    }
    func testLockedServicesAndUnsafePaths() throws {
        XCTAssertThrowsError(try ServiceAction.stop.path(["locked": "1", "id": "service", "running": "1"]))
        XCTAssertThrowsError(try ServiceAction.stop.path(["id": "../service", "running": "1"]))
        XCTAssertEqual(
            try ServiceAction.restart.path(["id": "service/instance1", "running": "1"]),
            "core/service/restart/service/instance1")
    }
}

extension PolicyTests {
    func testNonFilterCommandsRequireTheirOwnApplyEndpoint() async throws {
        for kind in [Resource.alias, .host, .blocklist, .outbound] {
            let rows = try XCTUnwrap(Demo.rows[kind.section])
            let sample = rows.first ?? ["uuid": Demo.uuid(300), "description": "Ads", "enabled": "1", "type": "oisd0"]
            let id = try XCTUnwrap(sample["uuid"])
            let schema = Demo.schema(kind, rows: Demo.rows)
            let record = schema.values.merging(sample) { _, new in new }
            let request = EditRequest(resource: kind, intent: sample.isEnabled ? .disable : .enable, row: sample)
            let fake = ResourceDouble(kind: kind, record: record)
            let client = PolicyClient { try await fake.process($0, $1) }
            let change = try await client.prepare(request)
            XCTAssertEqual(change.payload.count, 1)
            XCTAssertEqual(change.payload[kind.enabledKey], "0")
            _ = try await client.commit(change, timed: false)
            let calls = await fake.calls
            XCTAssertEqual(
                Array(calls.dropFirst()),
                [
                    kind.root + "/get" + kind.noun + "/" + id,
                    kind == .outbound ? kind.root + "/toggleRule/" + id + "/0" : kind.root + "/set" + kind.noun + "/" + id,
                    kind.applyPath, kind.root + "/get" + kind.noun + "/" + id,
                ])
        }
    }

    func testLANBlockWarningChecksFamilyAndOrder() async throws {
        let allow = ["uuid": Demo.uuid(99), "description": DefaultLANRule.ipv4.rawValue,
                     "action": "pass", "interface": "lan", "quick": "1", "direction": "in",
                     "ipprotocol": "inet", "sequence": "2", "enabled": "1", "protocol": "any",
                     "source_net": "lan", "destination_net": "any"]
        let fake = ResourceDouble(kind: .rule, record: allow)
        let client = PolicyClient { try await fake.process($0, $1) }
        var change = try await client.prepare(EditRequest())
        change.fields["action"] = "block"
        XCTAssertNotNil(change.orderWarning(among: [allow]))
        change.fields["sequence"] = "1"
        XCTAssertNil(change.orderWarning(among: [allow]))
        change.fields["sequence"] = "3"
        change.fields["ipprotocol"] = "inet6"
        XCTAssertNil(change.orderWarning(among: [allow]))
    }

    func testPortForwardAddressFieldsAreVolatile() throws {
        let ip = "192.0.2.1"
        let schema = try FormSchema(
            ["rule": ["disabled": "1", "source": ["address": ip, "network": ip]]], resource: .forward)
        XCTAssertEqual(schema.values["source.network"], ip)
        XCTAssertNil(schema.values["source.address"])
        XCTAssertThrowsError(try FormSchema(
            ["rule": ["disabled": "1", "source": ["address": ip, "network": ""]]], resource: .forward))
        let request = EditRequest(resource: .forward, seed: ["source.address": ip])
        XCTAssertThrowsError(try PolicyClient.makeChange(request, schema: schema, original: schema.values))
    }

    func testPortForwardLosingSourceRestrictionStopsBeforeApply() async throws {
        let id = Demo.uuid(105)
        let row = ["uuid": id, "disabled": "1", "interface": "wan", "destination.port": "8222",
                   "source.network": "192.0.2.1", "target": "(self)", "local-port": "22"]
        let fake = ResourceDouble(kind: .forward, record: row)
        let client = PolicyClient { path, body in
            let data = try await fake.process(path, body)
            if path.contains("/toggleRule/") { await fake.dropSource() }
            return data
        }
        let change = try await client.prepare(EditRequest(resource: .forward, intent: .enable, row: row))
        do {
            _ = try await client.commit(change, timed: false)
            XCTFail("Applied a wider forward")
        } catch let error as CommitFailure {
            XCTAssertEqual(error.stage, "Verify before apply")
            XCTAssertEqual(error.savedID, id)
        }
        let calls = await fake.calls
        XCTAssertFalse(calls.contains(Resource.forward.applyPath))
    }

    func testPortForwardStateChanges() async throws {
        let id = Demo.uuid(105)
        for disabled in ["1", "0"] {
            let row = ["uuid": id, "disabled": disabled, "interface": "wan", "destination.port": "8222",
                       "target": "(self)", "local-port": "22"]
            let fake = ResourceDouble(kind: .forward, record: row)
            let client = PolicyClient { try await fake.process($0, $1) }
            let request = EditRequest(resource: .forward, intent: disabled == "1" ? .enable : .disable,
                                      row: row, proposed: "Suggested")
            let change = try await client.prepare(request)
            XCTAssertEqual(change.title, "WAN 8222 → (self) port 22")
            XCTAssertEqual(change.reviewState, disabled == "1"
                ? "Currently disabled → Will be enabled" : "Currently enabled → Will be disabled")
            _ = try await client.commit(change, timed: false)
            do {
                _ = try await client.prepare(request)
                XCTFail("Allowed a stale proposal")
            } catch { XCTAssertTrue(error.localizedDescription.contains("already")) }
            do {
                _ = try await client.commit(change, timed: false)
                XCTFail("Repeated a completed change")
            } catch { XCTAssertTrue(error.localizedDescription.contains("already")) }
            let calls = await fake.calls
            let flag = disabled == "1" ? "0" : "1"
            XCTAssertEqual(calls.filter { !$0.contains("/getRule/") },
                           ["firewall/d_nat/toggleRule/" + id + "/" + flag, "firewall/d_nat/apply"])
        }
    }

    func testPortForwardSaveFailureReadsBackWithoutRetry() async throws {
        let row = ["uuid": Demo.uuid(105), "disabled": "0"]
        let fake = ResourceDouble(kind: .forward, record: row, loseResponse: true)
        let client = PolicyClient { try await fake.process($0, $1) }
        let change = try await client.prepare(EditRequest(resource: .forward, intent: .disable, row: row))
        do {
            _ = try await client.commit(change, timed: false)
            XCTFail("Accepted an unconfirmed save")
        } catch let failure as CommitFailure {
            XCTAssertEqual(failure.stage, "Save")
            XCTAssertTrue(failure.message.contains("500"))
            XCTAssertTrue(failure.message.contains("now disabled"))
        }
        let calls = await fake.calls
        XCTAssertEqual(calls.filter { !$0.contains("/getRule/") },
                       ["firewall/d_nat/toggleRule/" + Demo.uuid(105) + "/1"])
    }

    func testValidationForRuleFamiliesAndAliases() async throws {
        var draft = try await ApplianceDouble().client().prepare(EditRequest())
        draft.fields["description"] = "Example"
        draft.fields["source_net"] = "2001:db8::1"
        XCTAssertTrue(draft.errors().contains { $0.contains("IP version") })
        draft.fields["ipprotocol"] = "inet6"
        XCTAssertTrue(draft.errors().isEmpty)
        draft.fields["destination_port"] = "443"
        XCTAssertFalse(draft.errors().isEmpty)
        draft.fields["protocol"] = "TCP"
        XCTAssertTrue(draft.errors().isEmpty)
        draft.fields["destination_net"] = "any,lan"
        XCTAssertFalse(draft.errors().isEmpty)
    }
    func testEventSeed() {
        let event: Row = [
            "src": "192.0.2.10", "dst": "192.0.2.15", "dstport": "443", "protoname": "tcp", "interface": "Guest",
            "dir": "in",
        ]
        let draft = event.ruleSeed(section: .logs, interfaces: Demo.interfaces)
        XCTAssertEqual(draft["interface"], "opt1")
        XCTAssertEqual(draft["destination_port"], "443")
        XCTAssertNil(draft["enabled"])
    }
    @MainActor func testPracticeIsIsolated() async throws {
        let monitor = Monitor()
        monitor.live = true
        monitor.profile.address = "https://example.invalid"
        monitor.rows[.rules] = []
        monitor.tryDemo()
        XCTAssertTrue(monitor.previewMode)
        XCTAssertFalse(monitor.live)
        XCTAssertEqual(monitor.managed.count, 7)
        let draft = try await monitor.prepare(EditRequest(intent: .disable, row: Demo.rules[0]))
        monitor.simulate(draft)
        XCTAssertFalse(monitor.managed[0].isEnabled)
        XCTAssertTrue(monitor.profile.key.isEmpty)
    }
}

private actor ResourceDouble {
    let kind: Resource
    var record: Row
    var calls: [String] = []
    let loseResponse: Bool
    init(kind: Resource, record: Row, loseResponse: Bool = false) {
        self.loseResponse = loseResponse
        self.kind = kind
        self.record = record
    }
    func dropSource() { record["source.network"] = "" }
    func process(_ path: String, _ data: Data?) throws -> Data {
        calls.append(path)
        if let data {
            if path == kind.applyPath { return Data(#"{"status":"ok"}"#.utf8) }
            if path.contains("/toggleRule/") {
                record[kind.enabledKey] = path.hasSuffix("/1") ? "1" : "0"
                if loseResponse { throw Problem("HTTP 500") }
                return try JSONSerialization.data(withJSONObject: ["result": record.isEnabled ? "Enabled" : "Disabled"])
            }
            let patch = try XCTUnwrap(try API.object(data)[kind.container] as? Row)
            record.merge(patch) { _, new in new }
            return Data(#"{"result":"saved"}"#.utf8)
        }
        return try JSONSerialization.data(withJSONObject: [kind.container: record])
    }
}

extension PolicyTests {
    @MainActor func testInventoryIncludesDisabledLegacyWithoutDuplicatingActiveOnes() {
        let monitor = Monitor()
        monitor.rows[.rules] = [
            Demo.rules[0], ["legacy": "1", "description": "Original", "enabled": "1"],
            ["legacy": "1", "is_automatic": "1", "enabled": "1"],
        ]
        monitor.legacyInventory = [
            ["description": "Original", "enabled": "1"], ["description": "Other", "enabled": "0"],
        ]
        XCTAssertEqual(monitor.customRules.count, 3)
        XCTAssertEqual(monitor.customRules.filter { !$0.isEnabled }.count, 1)
        XCTAssertEqual(monitor.rules(for: "All").count, 3)
        XCTAssertEqual(monitor.inventory.filter { $0.origin == .automatic }.count, 1)
        XCTAssertEqual(monitor.customRules.filter { $0.origin == .legacy }.count, 2)
        XCTAssertTrue(monitor.customRules.filter { $0.origin == .legacy }.allSatisfy { !Resource.rule.editable($0) })
    }
}

extension PolicyTests {
    @MainActor func testForwardPairFollowsOwnerAndStaysVisibleWhenDisabled() async throws {
        let model = Monitor()
        let row = try XCTUnwrap(model.rules(for: "Custom").first { model.linkedForward($0) != nil })
        XCTAssertFalse(row.isEnabled)
        XCTAssertTrue(RuleTools.matches(row, group: "Disabled"))
        XCTAssertTrue(RuleTools.matches(row, group: "Custom"))
        XCTAssertFalse(Resource.rule.editable(row))
        let forward = try XCTUnwrap(model.linkedForward(row))
        let change = try await model.prepare(EditRequest(resource: .forward, intent: .enable, row: forward))
        XCTAssertNotNil(change.linkedWarning)
        model.simulate(change)
        let enabled = try XCTUnwrap(model.rules(for: "Custom").first { $0["uuid"] == row["uuid"] })
        XCTAssertTrue(enabled.isEnabled)
        XCTAssertEqual(model.linkedForward(enabled)?.isEnabled, true)
        model.rows[.nat] = []
        XCTAssertNil(model.linkedForward(enabled))
    }

    func testRegisterRulePairRequiresConfirmationAndOnlyWritesTheOwner() async throws {
        let id = Demo.uuid(105)
        for disabled in ["0", "1"] {
            let row = ["uuid": id, "disabled": disabled, "pass": "rule", "interface": "wan",
                       "destination.port": "8222", "target": "(self)", "local-port": "22"]
            let fake = ResourceDouble(kind: .forward, record: row)
            let client = PolicyClient { try await fake.process($0, $1) }
            let request = EditRequest(resource: .forward, intent: row.isEnabled ? .disable : .enable, row: row)
            let change = try await client.prepare(request)
            do {
                _ = try await client.commit(change, timed: false)
                XCTFail("Unexpected linked write")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("linked firewall rule"))
            }
            let before = await fake.calls
            XCTAssertTrue(before.allSatisfy { $0.contains("/getRule/") })
            _ = try await client.commit(change, timed: false, pairConfirmed: true)
            let calls = await fake.calls
            XCTAssertEqual(calls.filter { !$0.contains("/getRule/") },
                           ["firewall/d_nat/toggleRule/" + id + (row.isEnabled ? "/1" : "/0"), "firewall/d_nat/apply"])
        }
    }

    func testLinkRemovedBeforeReviewPreventsWrite() async throws {
        var row = ["uuid": Demo.uuid(105), "disabled": "1", "pass": "rule"]
        let request = EditRequest(resource: .forward, intent: .enable, row: row)
        row["pass"] = "pass"
        let fake = ResourceDouble(kind: .forward, record: row)
        let client = PolicyClient { try await fake.process($0, $1) }
        do {
            _ = try await client.prepare(request)
            XCTFail("Opened a stale pair")
        } catch { XCTAssertTrue(error.localizedDescription.contains("linked firewall rule changed")) }
        let calls = await fake.calls
        XCTAssertEqual(calls.count, 1)
    }

    func testForwardPairNeverInfersManualOrAmbiguousLinks() throws {
        var owner = ["uuid": Demo.uuid(105), "pass": "rule", "disabled": "0", "interface": "wan",
                     "destination.port": "4000-4010", "target": "192.0.2.10", "local-port": "5000", "descr": "Demo"]
        let link = try XCTUnwrap(ForwardLink(owner))
        XCTAssertEqual(link.rule["destination_port"], "5000-5010")
        var active = link.rule
        active["uuid"] = "automatic"
        active["sort_order"] = "500000.1000030"
        XCTAssertTrue(link.matches(active))
        XCTAssertEqual(ForwardLink.list([active], forwards: [owner], activeOnly: false).count, 1)
        var manual = active
        manual["is_automatic"] = "0"
        manual["uuid"] = Demo.uuid(106)
        XCTAssertFalse(link.matches(manual))
        var other = owner
        other["uuid"] = Demo.uuid(107)
        XCTAssertEqual(ForwardLink.list([active], forwards: [owner, other], activeOnly: true), [active])
        owner["pass"] = "pass"
        XCTAssertNil(ForwardLink(owner))
        owner["pass"] = ""
        XCTAssertNil(ForwardLink(owner))
    }
}
