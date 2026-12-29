#if os(macOS)
import Foundation
import XCTest

@testable import Harbor

/// Opt-in integration tests. Never load a saved app profile or accept a host from the environment.
final class LabTests: XCTestCase {
    private let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Lab", isDirectory: true)

    private struct Credentials: Decodable {
        let key: String
        let secret: String
        let pin: String
    }

    func testAppliances() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let versions = env["MSENSE_LAB"]?.split(separator: ",").map(String.init) else {
            throw XCTSkip("Opt-in Docker lab tests")
        }
        let selection = env["MSENSE_CASES"]?.split(separator: ",").map(String.init) ?? ["read"]
        let supported = Set(Resource.allCases.map { String(describing: $0) } + ["read", "timer", "vpn", "keep"])
        guard !versions.isEmpty, !selection.isEmpty, Set(selection).isSubset(of: supported),
            !selection.contains("timer") || selection.contains("rule")
        else { throw Problem("Invalid lab selection") }
        let records = try String(contentsOf: directory.appendingPathComponent("versions"), encoding: .utf8)
            .split(separator: "\n").map { $0.split(separator: " ") }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for version in Set(versions) {
                guard let record = records.first(where: { $0[0] == version }), let port = Int(record[1]) else {
                    throw Problem("Unknown lab version")
                }
                if (selection.contains("timer") || selection.contains("keep"))
                    && !PolicyClient.usesTimer(resource: .rule, version: version) {
                    throw Problem("Timed rollback is unavailable on " + version)
                }
                group.addTask {
                    let secrets = self.directory.appendingPathComponent(".secrets/" + version + ".json")
                    let credentials = try JSONDecoder().decode(Credentials.self, from: Data(contentsOf: secrets))
                    guard credentials.pin.count == 95 else { throw Problem("Missing lab certificate pin") }
                    let api = API(
                        Profile(
                            address: "https://127.0.0.1:\(port)", key: credentials.key,
                            secret: credentials.secret, pin: credentials.pin))
                    defer { api.session.finishTasksAndInvalidate() }
                    let actual = try await api.firmware()
                    guard actual == version || actual.hasPrefix(version + "_"),
                        let parsed = OPNsenseVersion(parsing: actual)
                    else { throw Problem("Unexpected firmware on local lab port") }
                    APICompatibilityCache.shared.setVersion(parsed, for: api.profile.address)
                    let client = PolicyClient(api: api)
                    print("LAB", version, "authenticated", actual)
                    let old = ["25.1", "25.7"].contains(version)
                    let unavailable: Set<SectionID> = old ? [.blocklists, .nat] : []
                    if selection.contains("vpn") { try await self.vpn(client, version) }
                    if selection.contains("keep") { try await self.keep(client, version) }
                    for kind in Resource.allCases where selection.contains(String(describing: kind)) {
                        if unavailable.contains(kind.section) {
                            print("LAB", version, kind, "skipping unavailable API")
                            continue
                        }
                        do { try await self.exercise(kind, client, version, timer: selection.contains("timer")) } catch
                        { XCTFail("\(version) \(kind) \(error.localizedDescription)") }
                    }
                    if selection.contains("read") {
                        _ = try await client.get("core/firmware/status")
                        _ = try await api.usage()
                        _ = try await HistoryRevision.latest(client)
                        _ = try await VPNClient(api: client).read()
                        for section in SectionID.network {
                            do {
                                let rows = try await api.fetch(section)
                                XCTAssertFalse(unavailable.contains(section))
                                if section == .system {
                                    XCTAssertTrue(rows.first?["versions"]?.contains(version) == true)
                                }
                                print("LAB", version, section.rawValue, rows.count)
                            } catch {
                                if unavailable.contains(section), error is Problem,
                                    error.localizedDescription
                                        == API.unavailableFeature(section.path)?.localizedDescription
                                {
                                    continue
                                }
                                XCTFail("\(version) \(section.rawValue) \(error.localizedDescription)")
                            }
                        }
                        for kind in Resource.allCases {
                            do {
                                let schema = try await client.read(kind)
                                XCTAssertFalse(unavailable.contains(kind.section))
                                print("LAB", version, kind.rawValue, "schema", schema.values.count)
                            } catch {
                                if unavailable.contains(kind.section), error is Problem,
                                    error.localizedDescription
                                        == API.unavailableFeature(kind.section.path)?.localizedDescription
                                {
                                    continue
                                }
                                XCTFail("\(version) \(kind) \(error.localizedDescription)")
                            }
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
    }
}

extension LabTests {
    private func exercise(_ kind: Resource, _ client: PolicyClient, _ version: String, timer: Bool) async throws {
        let name = "Lab" + UUID().uuidString.prefix(8).lowercased()
        var seed: Row
        switch kind {
        case .rule:
            seed = [
                "enabled": "1", "description": name, "action": "block", "interface": "lan", "ipprotocol": "inet",
                "protocol": "tcp", "direction": "in", "source_net": "192.168.1.20", "destination_net": "198.18.0.20",
                "destination_port": "8080", "quick": "1", "sequence": "1",
            ]
        case .forward:
            seed = [
                "disabled": "0", "descr": name, "interface": "wan", "ipprotocol": "inet", "protocol": "tcp",
                "source.network": "10.0.2.2", "destination.network": "wanip", "destination.port": "18080",
                "target": "192.168.1.20", "local-port": "8080", "pass": "pass",
            ]
        case .outbound:
            seed = [
                "enabled": "0", "description": name, "interface": "wan", "protocol": "tcp", "ipprotocol": "inet",
                "source_net": "192.168.1.20", "destination_net": "198.18.0.20", "destination_port": "8081",
                "target": "wanip",
            ]
        case .alias:
            seed = ["enabled": "1", "name": name, "type": "host", "content": "192.168.1.20", "description": name]
        case .host:
            seed = [
                "enabled": "1", "hostname": name.lowercased(), "domain": "example.test", "server": "192.168.1.20",
                "description": name,
            ]
        case .blocklist:
            seed = ["enabled": "0", "description": name, "blocklists": "blocked.example.test"]
        }
        var change = try await client.prepare(EditRequest(resource: kind, seed: seed))
        for (key, value) in seed where change.fields[key]?.lowercased() != value.lowercased() {
            throw Problem("Missing fixture field " + key)
        }
        // On 26.7 the native quick LAN pass already occupies sequence 1.
        // Use a floating block limited to the two fixture IPs and the test port.
        if kind == .rule && version == "26.7" { change.fields["interface"] = "" }
        let timed = timer && kind == .rule && PolicyClient.usesTimer(resource: kind, version: version)
        print("LAB", version, kind, name, "creating")
        if kind == .forward { try probe(version, inbound: true, reachable: false) }
        if kind == .rule { try probe(version, inbound: false, reachable: true) }
        let id: String
        do {
            let receipt = try await client.commit(change, timed: timed)
            id = receipt.uuid
        } catch let failure as CommitFailure {
            if let saved = failure.savedID { try await self.remove(kind, saved, client) }
            throw failure
        }
        print("LAB", version, kind, "created and verified")
        do {
            if kind == .forward { try probe(version, inbound: true, reachable: true) }
            if kind == .rule { try probe(version, inbound: false, reachable: false) }
            if timed {
                try await Task.sleep(for: .seconds(80))
                try await client.verifyRestoration(change, id: id)
                try probe(version, inbound: false, reachable: true)
                print("LAB", version, kind, "expired and restored")
                return
            }
            let title = kind == .forward ? "descr" : "description"
            let toggle: Intent = change.fields.isEnabled ? .disable : .enable
            let intents: [Intent] = [.edit, toggle, toggle == .disable ? .enable : .disable]
            for intent in intents {
                var row = try await client.read(kind, uuid: id).values
                row["uuid"] = id
                var update = try await client.prepare(EditRequest(resource: kind, intent: intent, row: row))
                if intent == .edit { update.fields[title] = name + " edited" }
                _ = try await client.commit(update, timed: false)
                print("LAB", version, kind, intent, "verified")
                if let enabled = intent.requestedEnabled {
                    if kind == .forward { try probe(version, inbound: true, reachable: enabled) }
                    if kind == .rule { try probe(version, inbound: false, reachable: !enabled) }
                }
            }
        } catch {
            try await remove(kind, id, client)
            throw error
        }
        try await remove(kind, id, client)
        if kind == .forward { try probe(version, inbound: true, reachable: false) }
        if kind == .rule { try probe(version, inbound: false, reachable: true) }
        print("LAB", version, kind, "deleted and verified")
    }

    private func probe(_ version: String, inbound: Bool, reachable: Bool) throws {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = directory.appendingPathComponent("lab.sh")
        process.arguments = [version, inbound ? "inbound" : "outbound"]
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard reachable ? process.terminationStatus == 0 : output.contains("download timed out") else {
            throw Problem("Unexpected traffic result: " + output)
        }
        print("LAB", version, inbound ? "inbound" : "outbound", reachable ? "reached" : "timed out")
    }

    private func remove(_ kind: Resource, _ id: String, _ client: PolicyClient) async throws {
        var row = try await client.read(kind, uuid: id).values
        row["uuid"] = id
        let change = try await client.prepare(EditRequest(resource: kind, intent: .remove, row: row))
        _ = try await client.commit(change, timed: false)
    }
}

extension LabTests {
    private func keep(_ client: PolicyClient, _ version: String) async throws {
        guard PolicyClient.usesTimer(resource: .rule, version: version) else { return }
        let change = try await client.prepare(EditRequest(seed: ["description": "Lab timed keep", "enabled": "0"]))
        let receipt = try await client.commit(change, timed: true)
        try await client.keep(XCTUnwrap(receipt.revision))
        try await Task.sleep(for: .seconds(75))
        try await client.verify(change, id: receipt.uuid)
        try await remove(.rule, receipt.uuid, client)
        print("LAB", version, "kept beyond timeout")
    }

    private func vpn(_ client: PolicyClient, _ version: String) async throws {
        let vpn = VPNClient(api: client)
        let keys = VPNKeys()
        let name = "Lab" + UUID().uuidString.prefix(6)
        let tunnel = try await vpn.addTunnel([
            "enabled": "0", "name": name, "privkey": keys.secret, "pubkey": keys.open,
            "port": "51992", "tunneladdress": "192.0.2.1/24", "disableroutes": "1",
        ])
        var peer: String?
        do {
            let id = try await vpn.addPeer(
                [
                    "enabled": "0", "name": name + "P", "pubkey": VPNKeys().open,
                    "tunneladdress": "192.0.2.2/32",
                ], tunnel: tunnel)
            peer = id
            try await vpn.change(tunnel: tunnel, ["name": name + "T"])
            try await vpn.change(peer: id, tunnels: [tunnel], ["name": name + "E"])
            try await vpn.apply()
            let state = try await vpn.read()
            let saved = try XCTUnwrap(state.tunnels.first { $0.id == tunnel })
            XCTAssertEqual(saved.name, name + "T")
            XCTAssertEqual(saved.peers.first { $0.id == id }?.name, name + "E")
        } catch {
            if let peer { try await vpn.remove(peer: peer) }
            try await vpn.remove(tunnel: tunnel)
            throw error
        }
        if let peer { try await vpn.remove(peer: peer) }
        try await vpn.remove(tunnel: tunnel)
        try await vpn.apply()
        let after = try await vpn.read()
        XCTAssertFalse(after.tunnels.contains { $0.id == tunnel })
        print("LAB", version, "disabled VPN and peer verified")
    }
}
#endif
