import XCTest

@testable import Harbor

/// The traffic shaper of an OPNsense box, in memory. Answers in the format of its model: choices as lists, `[]` for nothing.
private actor ShaperDouble {
    var pipes: [String: Row] = [:]
    var rules: [String: Row] = [:]
    var applied = 0
    var writes: [String] = []
    /// Refuses the nth write, counted from one.
    var refuse: Int
    var broken = false
    init(refuse: Int = 0, pipes: [String: Row] = [:], rules: [String: Row] = [:]) { (self.refuse, self.pipes, self.rules) = (refuse, pipes, rules) }
    func fail(_ on: Bool) { broken = on }
    func fail(at write: Int) { refuse = writes.count + write }
    func forget() { (pipes, rules) = ([:], [:]) }
    func edit(rule: String, _ fields: Row) { rules[rule]?.merge(fields) { $1 } }
    nonisolated var client: ShaperClient { ShaperClient(api: PolicyClient { try await self.handle($0, $1) }) }

    private func show(_ rows: [String: Row], _ choices: [String: [String]]) -> Any {
        if rows.isEmpty { return [] as [Any] }
        return rows.mapValues { row in
            Dictionary(uniqueKeysWithValues: row.map { key, value -> (String, Any) in
                guard let list = choices[key] else { return (key, value) }
                return (key, Dictionary(uniqueKeysWithValues: Set(list + value.csv + [""]).map { ($0, ["value": $0, "selected": $0 == value ? 1 : 0] as Object) }))
            })
        }
    }
    func handle(_ path: String, _ data: Data?) throws -> Data {
        func pack(_ object: Object) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        let parts = path.split(separator: "/").map(String.init)
        let id = parts.count > 3 ? parts[3] : ""
        let body = try data.map { try JSONSerialization.jsonObject(with: $0) as? Object ?? [:] } ?? [:]
        if parts[2] == "get" {
            let ends = ["source": [String](), "destination": [], "interface": ["wan", "lan"], "direction": ["in", "out"], "proto": ["ip", "tcp"],
                "target": Array(pipes.keys), "interface2": ["wan"], "dscp": ["ef"]]
            return try pack(["ts": [
                "pipes": ["pipe": show(pipes, ["bandwidthMetric": ["bit", "Kbit", "Mbit", "Gbit"], "mask": ["none", "src-ip"]])] as Object,
                "queues": ["queue": [] as [Any]] as Object, "rules": ["rule": show(rules, ends)] as Object,
            ] as Object])
        }
        if parts[2] == "reconfigure" {
            applied += 1
            return try pack(["status": broken ? "error reloading shaper (x)" : "ok"])
        }
        writes.append(path)
        if writes.count == refuse { return try pack(["result": "failed", "validations": ["pipe.bandwidth": "Out of range"]]) }
        switch parts[2] {
        case "addPipe", "addRule":
            let new = UUID().uuidString.lowercased()
            if parts[2] == "addPipe" { pipes[new] = (body["pipe"] as! Row).merging(["number": "10000", "origin": "TrafficShaper"]) { $1 } } else {
                rules[new] = ["interface2": "", "iplen": "", "dscp": "", "source_not": "0", "destination_not": "0"].merging(body["rule"] as! Row) { $1 }
            }
            return try pack(["result": "saved", "uuid": new])
        // OPNsense creates a record that isn't there.
        case "setPipe": pipes[id, default: [:]].merge(body["pipe"] as! Row) { $1 }
        case "setRule": rules[id, default: [:]].merge(body["rule"] as! Row) { $1 }
        case "delRule":
            guard rules.removeValue(forKey: id) != nil else { return try pack(["result": "not found"]) }
            return try pack(["result": "deleted"])
        case "delPipe":
            // A pipe that is in use can't be deleted.
            guard !rules.values.contains(where: { $0["target"] == id }) else { throw Problem("Unexpected HTTP response (500).") }
            guard pipes.removeValue(forKey: id) != nil else { return try pack(["result": "not found"]) }
            return try pack(["result": "deleted"])
        default: throw Problem("Unexpected " + path)
        }
        return try pack(["result": "saved"])
    }
}

final class LimitTests: XCTestCase {
    private let tv = "192.168.1.50"
    private static let pipe = Demo.uuid(900), rule = Demo.uuid(901)
    private static func console(_ fields: Row = [:]) -> ShaperDouble {
        ShaperDouble(
            pipes: [pipe: ["enabled": "1", "bandwidth": "900", "bandwidthMetric": "Mbit", "mask": "none", "description": "Everything", "number": "10000"]],
            rules: [rule: [
                "enabled": "1", "sequence": "5", "interface": "lan", "interface2": "", "proto": "ip", "source": "any", "destination": "192.168.1.0/24",
                "src_port": "any", "dst_port": "any", "direction": "", "target": pipe, "description": "Mine", "source_not": "0", "destination_not": "0",
            ].merging(fields) { $1 }])
    }
    private func fails(_ work: () async throws -> Void, _ words: String = "", line: UInt = #line) async {
        do { try await work(); XCTFail("Should fail", line: line) } catch {
            if !words.isEmpty { XCTAssertTrue(error.localizedDescription.contains(words), error.localizedDescription, line: line) }
        }
    }

    func testSpeeds() throws {
        XCTAssertEqual(try Speed.parse("20"), 20_000)
        XCTAssertEqual(try Speed.parse(" 2,5 Mbit/s "), 2_500)
        XCTAssertEqual(try Speed.parse("0.1"), 100)
        XCTAssertNil(try Speed.parse(""))
        XCTAssertNil(try Speed.parse("0"))
        for bad in ["0.05", "5000", "-3", "fast", "1e3", "1.2.3", "20 kbit"] { XCTAssertThrowsError(try Speed.parse(bad), bad) }
        XCTAssertEqual(Speed.text(500), "500 kbit/s")
        XCTAssertEqual(Speed.text(20_000), "20 Mbit/s")
        XCTAssertEqual(try Speed.parse(Speed.field(1_234_500)), 1_234_500)
    }
    func testAddChangePauseAndRemove() async throws {
        let box = ShaperDouble()
        let client = box.client
        try await client.create(tv, name: "Zoë’s TV\n", interface: "lan", rates: [.down: 20_000])
        var limit = try await XCTUnwrapAsync(client.read().limits.first)
        XCTAssertEqual([limit.address, limit.name, limit.interface], [tv, "Zoes TV", "lan"])
        XCTAssertEqual(limit.down, 20_000)
        XCTAssertNil(limit.up)
        let saved = await box.rules.values.first
        XCTAssertEqual(saved?["direction"], "out")
        XCTAssertEqual(saved?["destination"], tv)
        XCTAssertEqual(saved?["source"], "any")

        try await client.change(tv, rates: [.down: 2_500, .up: 5_000])
        limit = try await XCTUnwrapAsync(client.read().limits.first)
        XCTAssertEqual([limit.down, limit.up], [2_500, 5_000])
        let upload = await box.rules.values.first { $0["direction"] == "in" }
        XCTAssertEqual(upload?["source"], tv)
        XCTAssertEqual(upload?["destination"], "any")

        try await client.turn(tv, on: false)
        limit = try await XCTUnwrapAsync(client.read().limits.first)
        XCTAssertFalse(limit.enabled)
        // A change keeps a paused limit paused.
        try await client.change(tv, rates: [.up: 5_000])
        limit = try await XCTUnwrapAsync(client.read().limits.first)
        XCTAssertFalse(limit.enabled)
        XCTAssertNil(limit.down)
        try await client.turn(tv, on: true)
        await fails({ try await client.create(self.tv, name: "x", interface: "lan", rates: [.down: 1_000]) }, "already")

        try await client.remove(tv)
        let (pipes, rules, applied) = (await box.pipes, await box.rules, await box.applied)
        XCTAssertTrue(pipes.isEmpty && rules.isEmpty)
        XCTAssertEqual(applied, 6)
    }
    /// Whichever step fails, a new limit leaves nothing behind and nothing is loaded.
    func testFailedLimitLeavesNothingBehind() async throws {
        for step in 1...4 {
            let box = ShaperDouble(refuse: step)
            await fails({ try await box.client.create(self.tv, name: "TV", interface: "lan", rates: [.down: 20_000, .up: 5_000]) }, "Out of range")
            let (pipes, rules, applied) = (await box.pipes, await box.rules, await box.applied)
            XCTAssertTrue(pipes.isEmpty && rules.isEmpty, "Step \(step)")
            XCTAssertEqual(applied, 0)
        }
    }
    func testFailedChangeRestoresTheOldSpeed() async throws {
        let box = ShaperDouble()
        try await box.client.create(tv, name: "TV", interface: "lan", rates: [.down: 20_000])
        await box.fail(at: 3)
        await fails { try await box.client.change(self.tv, rates: [.down: 10_000, .up: 5_000]) }
        let limits = try await box.client.read().limits
        XCTAssertEqual(limits.first?.down, 20_000)
        XCTAssertNil(limits.first?.up)
        let pipes = await box.pipes.count
        XCTAssertEqual(pipes, 1)
    }
    func testALoadThatFailsIsReported() async throws {
        let box = ShaperDouble()
        await box.fail(true)
        await fails({ try await box.client.create(self.tv, name: "TV", interface: "lan", rates: [.down: 20_000]) }, "could not load")
    }
    /// Saving to a missing ID would create a broken record.
    func testLimitThatIsGoneIsNotRecreated() async throws {
        let box = ShaperDouble()
        try await box.client.create(tv, name: "TV", interface: "lan", rates: [.down: 20_000])
        await box.forget()
        await fails({ try await box.client.change(self.tv, rates: [.down: 1_000]) }, "no longer")
        await fails { try await box.client.turn(self.tv, on: false) }
        await fails { try await box.client.remove(self.tv) }
        let writes = await box.writes.count
        XCTAssertEqual(writes, 2)
    }
    func testConsoleRulesAreLeftAloneAndComeAfter() async throws {
        let box = Self.console()
        try await box.client.create(tv, name: "TV", interface: "lan", rates: [.down: 20_000, .up: 5_000])
        var state = try await box.client.read()
        XCTAssertEqual(state.limits.count, 1)
        XCTAssertEqual(state.foreign.map(\.name), ["Mine"])
        XCTAssertEqual(state.limits[0].halves[.down]?.sequence, 4)
        XCTAssertNil(state.rival(of: state.limits[0]))
        let before = await box.rules[Self.rule]
        try await box.client.remove(tv)
        let after = await box.rules[Self.rule]
        XCTAssertEqual(before, after)

        // The first place is taken, so the person has to know.
        let first = Self.console(["sequence": "1"])
        try await first.client.create(tv, name: "TV", interface: "lan", rates: [.down: 20_000])
        state = try await first.client.read()
        XCTAssertEqual(state.rival(of: state.limits[0])?.name, "Mine")
        // Rules for other traffic don't matter.
        for other in [["interface": "wan"], ["enabled": "0"], ["direction": "in"], ["destination": "10.0.0.0/8"], ["destination": "192.168.1.0/24", "destination_not": "1"]] {
            let box = Self.console(other.merging(["sequence": "1"]) { a, _ in a })
            try await box.client.create(tv, name: "TV", interface: "lan", rates: [.down: 20_000])
            let state = try await box.client.read()
            XCTAssertNil(state.rival(of: state.limits[0]), "\(other)")
        }
    }
    /// A limit somebody changed in the console into something else is no longer offered for changes.
    func testChangedLimitBecomesReadOnly() async throws {
        for fields in [["proto": "tcp"], ["destination": "192.168.1.0/24"], ["interface2": "wan"], ["description": "Other"], ["direction": ""], ["src_port": "443"], ["source": "10.0.0.1"]] {
            let box = ShaperDouble()
            try await box.client.create(tv, name: "TV", interface: "lan", rates: [.down: 20_000])
            let id = try await XCTUnwrapAsync(box.rules.keys.first)
            await box.edit(rule: id, fields)
            let state = try await box.client.read()
            XCTAssertTrue(state.limits.isEmpty && state.foreign.count == 1, "\(fields)")
        }
    }
    func testUnexpectedAnswer() {
        XCTAssertThrowsError(try ShaperClient.parse([:]))
        XCTAssertThrowsError(try ShaperClient.parse(["ts": ["pipes": [:]] as Object]))
        XCTAssertEqual(try ShaperClient.parse(["ts": ["pipes": ["pipe": []], "rules": ["rule": []], "queues": ["queue": []]] as Object]), ShaperState())
        XCTAssertEqual(ShaperClient.plain("a\n; pipe 1 // {{x}}", fallback: "f"), "a pipe 1 x")
        XCTAssertEqual(ShaperClient.plain("客厅", fallback: "192.168.1.5"), "192.168.1.5")
    }
    @MainActor func testWhichDevicesCanBeLimited() throws {
        let model = Monitor()
        XCTAssertEqual(try model.home(of: "192.168.30.23")["identifier"], "opt2")
        XCTAssertEqual(try model.home(of: "192.168.1.25")["identifier"], "lan")
        for bad in ["", "tv", "192.168.1.1", "192.168.1.255", "192.168.1.0", "192.168.1.0/24", "8.8.8.8", "192.0.2.9", "127.0.0.1", "fd00::1", "any"] {
            XCTAssertThrowsError(try model.home(of: bad), bad)
        }
        model.rows[.interfaces] = [
            ["identifier": "wan", "description": "WAN", "addr4": "100.70.1.2/24"],
            ["identifier": "lan", "description": "LAN", "addr4": "10.0.0.1/16", "addr6": "fe80::1/64"],
            ["identifier": "opt1", "description": "Lab", "addr4": "10.0.5.1/24", "addr6": "2001:db8::1/64"],
        ]
        XCTAssertEqual(try model.home(of: "10.0.5.9")["identifier"], "opt1")
        XCTAssertTrue(model.hasIPv6("opt1"))
        XCTAssertFalse(model.hasIPv6("lan"))
    }
    @MainActor func testDemo() async throws {
        let model = Monitor()
        let request = LimitRequest(address: "192.168.1.25", down: 20_000)
        try await model.run(request)
        XCTAssertEqual(model.limit("192.168.1.25")?.name, "NAS")
        XCTAssertTrue(model.completed.contains(request.id))
        await fails { try await model.run(LimitRequest(address: "192.168.1.25", down: 1_000)) }
        try await model.run(LimitRequest(.pause, model.limit("192.168.1.25")!))
        XCTAssertEqual(model.limit("192.168.1.25")?.enabled, false)
        try await model.run(LimitRequest(.remove, model.limit("192.168.1.25")!))
        XCTAssertNil(model.limit("192.168.1.25"))
        XCTAssertEqual(model.history.count, 3)
        XCTAssertFalse(model.writing)
    }
    @MainActor func testReadOnlyLimitProposal() async throws {
        let model = Monitor()
        var request = LimitRequest(address: "192.168.1.25", down: 20_000)
        request.proposed = "Limit download speed"
        try await model.run(request)
        XCTAssertEqual(model.history.first?.ai, true)
        let saved = try XCTUnwrap(model.limit(request.address))
        var edit = LimitRequest(.edit, saved)
        edit.down = 10_000
        let changes = SuggestedField.differences(edit, current: saved)
        XCTAssertEqual(changes.map(\.id), ["down"])
        XCTAssertEqual(changes.first?.current, Speed.text(20_000))
        XCTAssertEqual(changes.first?.proposed, Speed.text(10_000))
        model.live = true
        model.profile.readOnly = true
        XCTAssertNotNil(Proposal(step: .limit(edit), reason: "").previewReason(model))
        XCTAssertEqual(API.privilege(for: "trafficshaper/settings/get"), "Firewall: Shaper")
        do {
            try await model.run(edit)
            XCTFail("Read-only profiles cannot apply a limit")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Read-only")) }
        XCTAssertFalse(model.completed.contains(edit.id))
    }

    @MainActor func testAskAI() throws {
        let model = Monitor()
        let refs = AIRefs()
        func make(_ kind: String, id: String = "", _ fields: Row = [:]) throws -> LimitRequest {
            let action = AIReply.Action(kind: kind, target: "limit", id: id, fields: fields.map { .init(name: $0.key, value: $0.value) }, reason: "Why")
            let proposal = try Proposal.make(action, refs: refs, model: model)
            // Conversations are saved with their suggestions.
            let copy = try JSONDecoder().decode(Proposal.self, from: JSONEncoder().encode(proposal))
            XCTAssertEqual(copy.summary, proposal.summary)
            guard case .limit(let request) = copy.step else { throw Problem("Wrong step") }
            return request
        }
        let new = try make("add", ["address": "192.168.1.25", "download": "20"])
        XCTAssertEqual([new.name, new.address], ["NAS", "192.168.1.25"])
        XCTAssertEqual(new.rates, [.down: 20_000])
        XCTAssertEqual(new.proposed, "Why")
        // The demo already limits the TV.
        XCTAssertEqual(try make("add", ["address": "192.168.30.23", "download": "10 Mbit/s"]).task, .edit)
        XCTAssertEqual(try make("edit", id: "192.168.30.23", ["upload": "5"]).rates, [.down: 25_000, .up: 5_000])
        XCTAssertEqual(try make("disable", id: "192.168.30.23").task, .pause)
        XCTAssertEqual(try make("delete", id: "192.168.30.23").task, .remove)
        XCTAssertThrowsError(try make("enable", id: "192.168.30.23"))
        XCTAssertThrowsError(try make("edit", id: "192.168.30.23", ["download": "0"]))
        XCTAssertThrowsError(try make("edit", id: "192.168.30.23", ["download": "25"]))
        XCTAssertThrowsError(try make("edit", id: "192.168.1.25", ["download": "5"]))
        XCTAssertThrowsError(try make("add", ["address": "8.8.8.8", "download": "5"]))
        XCTAssertThrowsError(try make("add", ["address": "192.168.1.25"]))
        XCTAssertThrowsError(try make("add", ["address": "192.168.1.25", "download": "5", "interface": "wan"]))
        XCTAssertThrowsError(try make("restart", id: "192.168.30.23"))

        var data = try AIContext.data(model, refs: refs, forms: [:], extra: [])
        XCTAssertTrue(data.contains("Speed Limits") && data.contains("25 Mbit"))
        model.shaper = nil
        model.shaperIssue = "Access denied. Check the API user’s privileges."
        data = try AIContext.data(model, refs: refs, forms: [:], extra: [])
        XCTAssertTrue(data.contains("the API user has no privilege for it"))
    }
}
private func XCTUnwrapAsync<T>(_ value: T?) throws -> T { try XCTUnwrap(value) }
