import CoreImage
import XCTest

@testable import Harbor

final class FirmwareTests: XCTestCase {
    @MainActor func testReadOnlyCheckDoesNotConsumeDailyUpdate() async {
        let model = Monitor()
        model.profile = Profile(address: "https://" + UUID().uuidString + ".invalid", readOnly: true)
        model.live = true
        let key = Monitor.lastCheck(model.profile.id)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        await model.checkDaily()
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
    }

    func testReadsAnUpdate() {
        let info = FirmwareInfo([
            "status": "update", "status_reboot": "1", "status_msg": "There are 2 updates available, total download size is 120.4MiB. This update requires a reboot.",
            "last_check": "Sat Dec 26 10:00:00 CET 2026", "product": ["product_version": "26.1.11", "product_check": ["last_check": "x"]] as Object,
            "all_packages": [
                "opnsense": ["name": "opnsense", "old": "26.1.11", "new": "26.1.12", "reason": "upgrade"],
                "curl": ["name": "curl", "old": "8.1", "new": "8.2", "reason": "upgrade"],
            ] as Object,
        ])
        XCTAssertEqual(info.state, .update)
        XCTAssertEqual(info.target, "26.1.12")
        XCTAssertEqual(info.packages.map(\.name), ["curl", "opnsense"])
        XCTAssertEqual(info.size, "120.4 MB")
        XCTAssertTrue(info.reboot && info.available)
        XCTAssertEqual(info.facts, "You have 26.1.11 · 120.4 MB · Restarts the firewall")
    }
    func testNoUpdateAndEmptyPHPLists() {
        let current = FirmwareInfo(["status": "none", "all_packages": [] as [Any], "product": ["product_version": "26.1", "product_check": ["a": "b"]] as Object])
        XCTAssertEqual(current.state, .current)
        XCTAssertFalse(current.available)
        // Never checked since the last start.
        XCTAssertEqual(FirmwareInfo(["status": "none", "product": ["product_version": "26.1", "product_check": NSNull()] as Object]).state, .unknown)
        XCTAssertEqual(FirmwareInfo([:]).state, .unknown)
        XCTAssertEqual(FirmwareInfo(["status": "upgrade", "upgrade_major_version": "26.7"]).target, "26.7")
    }
    func testProgressIgnoresTheLastRun() {
        let old: Object = ["status": "done", "log": "old run ***DONE***"]
        XCTAssertEqual(FirmwareRun.progress(old, before: "old run ***DONE***", waited: 2), .idle)
        XCTAssertEqual(FirmwareRun.progress(old, before: "", waited: 2), .done)
        XCTAssertEqual(FirmwareRun.progress(["status": "running", "log": "new"], before: "x", waited: 1), .running)
        XCTAssertEqual(FirmwareRun.progress(["status": "reboot", "log": "new"], before: "x", waited: 1), .reboot)
        XCTAssertNotNil(FirmwareRun.failure("***PARTIAL UPDATE FAILURE***"))
        XCTAssertNil(FirmwareRun.failure("Updating packages\n***DONE***"))
    }
    func testReleaseNotesAreReadable() {
        let text = FirmwareInfo.plain("<style>p{}</style><p>Hi &amp; welcome</p>\n<ul>\n<li>one</li>\n<li>two &lt;x&gt;</li></ul><p>Bye<br/>now</p>")
        XCTAssertEqual(text, "Hi & welcome\n• one\n• two <x>\n\nBye\nnow")
    }
}

/// A WireGuard section of an OPNsense box, in memory.
private actor TunnelDouble {
    var servers: [String: Row] = [:]
    var clients: [String: Row] = [:]
    var enabled = "0"
    var applied = 0
    var paths: [String] = []
    let refusePeer: Bool
    init(refusePeer: Bool = false) { self.refusePeer = refusePeer }
    nonisolated var client: VPNClient { VPNClient(api: PolicyClient { try await self.handle($0, $1) }) }
    func handle(_ path: String, _ data: Data?) throws -> Data {
        paths.append(path)
        func pack(_ object: Object) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        let parts = path.split(separator: "/").map(String.init)
        let id = parts.count > 3 ? parts[3] : ""
        let body = try data.map { try JSONSerialization.jsonObject(with: $0) as? Object ?? [:] } ?? [:]
        switch parts[1] + "/" + parts[2] {
        case "general/get": return try pack(["general": ["enabled": enabled]])
        case "general/set":
            enabled = (body["general"] as? Row)?["enabled"] ?? ""
            return try pack(["result": "saved"])
        case "server/searchServer": return try pack(["rows": servers.map { $1.merging(["uuid": $0, "instance": "0"]) { a, _ in a } }])
        case "client/searchClient": return try pack(["rows": clients.map { $1.merging(["uuid": $0]) { a, _ in a } }])
        case "service/show": return try pack(["rows": [] as [Any]])
        case "service/reconfigure":
            applied += 1
            return try pack(["result": "ok"])
        case "server/addServer", "client/addClient":
            let server = parts[1] == "server"
            if !server && refusePeer { return try pack(["result": "failed", "validations": ["client.pubkey": "Bad key"]]) }
            let new = UUID().uuidString.lowercased()
            if server { servers[new] = body["server"] as? Row } else { clients[new] = body["client"] as? Row }
            return try pack(["result": "saved", "uuid": new])
        case "client/setClient":
            // OPNsense takes the links from the request, so a missing list unlinks the peer.
            var row = clients[id]!
            row["servers"] = ""
            clients[id] = row.merging(body["client"] as? Row ?? [:]) { $1 }
            return try pack(["result": "saved"])
        case "server/delServer":
            servers[id] = nil
            return try pack(["result": "deleted"])
        case "client/delClient":
            clients[id] = nil
            return try pack(["result": "deleted"])
        default: throw Problem("Unexpected " + path)
        }
    }
}

final class VPNTests: XCTestCase {
    static let secret = "yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk="
    static let peer = "xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg="
    static let file = """
        # My provider
        [Interface]
        PrivateKey = \(secret)
        Address = 10.2.0.2/32, fd00::2/128
        DNS = 10.2.0.1, search.example

        [Peer]
        PublicKey = \(peer)
        AllowedIPs = 0.0.0.0/0, ::/0
        Endpoint = [2001:db8::1]:51820
        PersistentKeepalive = 25
        """
    func testNetworks() throws {
        let net = try XCTUnwrap(IPv4Network("192.168.1.77/24"))
        XCTAssertEqual(net.cidr, "192.168.1.0/24")
        XCTAssertTrue(net.overlaps(IPv4Network("192.168.0.0/16")!))
        XCTAssertFalse(net.overlaps(IPv4Network("192.168.2.0/24")!))
        XCTAssertEqual(IPv4Network("0.0.0.0/0")?.cidr, "0.0.0.0/0")
        XCTAssertEqual(IPv4Network("10.10.10.1/24")?.free(besides: ["10.10.10.2/32", "10.10.10.4/32"]), "10.10.10.3")
        XCTAssertNil(IPv4Network("10.0.0.1/30")?.free(besides: ["10.0.0.2/32"]))
        for bad in ["", "1.2.3", "1.2.3.256", "1.2.3.4/33", "1.2.3.4/", "a.b.c.d", "1.2.3.4/8/8"] { XCTAssertNil(IPv4Network(bad), bad) }
        XCTAssertEqual(IPv4Network("100.72.1.1")?.reach, .shared)
        XCTAssertEqual(IPv4Network("172.20.1.1/12")?.reach, .local)
        XCTAssertEqual(IPv4Network("8.8.8.8")?.reach, .open)
    }
    func testKeysMatchWireGuard() {
        // From the WireGuard documentation.
        XCTAssertEqual(VPNKeys.open(for: Self.secret), "HIgo9xNzJMWLKASShiTqIybxZ0U3wGLiUeJ1PKf8ykw=")
        let keys = VPNKeys()
        XCTAssertEqual(VPNKeys.open(for: keys.secret), keys.open)
        let raw = Data(base64Encoded: keys.secret)!
        XCTAssertEqual(raw[0] & 7, 0)
        XCTAssertEqual(raw[31] & 192, 64)
        XCTAssertTrue(VPNKeys.valid(VPNKeys.shared()))
    }
    func testFiles() throws {
        let file = try VPNFile(Self.file.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(file.addresses, ["10.2.0.2/32", "fd00::2/128"])
        XCTAssertEqual(file.dns, ["10.2.0.1"])
        XCTAssertEqual(file.peers.first?.host, "2001:db8::1")
        XCTAssertEqual(file.peers.first?.port, "51820")
        XCTAssertTrue(file.takesEverything)
        for bad in ["", "hello", Self.file.replacingOccurrences(of: Self.secret, with: "abc"), Self.file.replacingOccurrences(of: Self.peer, with: "abc"),
            Self.file.replacingOccurrences(of: "0.0.0.0/0", with: "x")] { XCTAssertThrowsError(try VPNFile(bad)) }
        // What a phone scans must read back the same.
        let keys = VPNKeys()
        let made = try VPNFile(VPNFile.device(
            keys: keys, address: "10.10.10.2/32", dns: "192.168.1.1", server: Self.peer, shared: VPNKeys.shared(), allowed: ["192.168.1.0/24", "10.10.10.0/24"],
            endpoint: VPNInput.endpoint("home.example.com", "51820")))
        XCTAssertEqual(made.secret, keys.secret)
        XCTAssertEqual(made.peers.first?.allowed, ["192.168.1.0/24", "10.10.10.0/24"])
        XCTAssertEqual(made.peers.first?.host, "home.example.com")
        XCTAssertFalse(made.takesEverything)
    }
    @MainActor func testTheCodeScans() throws {
        let keys = VPNKeys()
        let text = VPNFile.device(
            keys: keys, address: "10.10.10.2/32", dns: "192.168.1.1", server: Self.peer, shared: VPNKeys.shared(), allowed: ["0.0.0.0/0", "::/0"],
            endpoint: "home.example.com:51820")
        let code = try XCTUnwrap(QRCode.image(text))
        // A white margin, as on screen.
        let image = CIImage(cgImage: code)
        let page = image.composited(over: CIImage(color: .white).cropped(to: image.extent.insetBy(dx: -40, dy: -40)))
        let found = CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(), options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])?.features(in: page)
        XCTAssertEqual((found?.first as? CIQRCodeFeature)?.messageString, text)
    }
    func testInput() {
        XCTAssertEqual(VPNInput.name(" Zoë’s iPhone (new) "), "Zoes-iPhone-new")
        XCTAssertEqual(VPNInput.split("[2001:db8::1]:51820").host, "2001:db8::1")
        XCTAssertEqual(VPNInput.split("home.example.com:51820").port, "51820")
        XCTAssertEqual(VPNInput.split("").host, "")
        for good in ["home.example.com", "8.8.8.8", "2001:db8::1", "a-b.dyndns.org"] { XCTAssertTrue(VPNInput.host(good), good) }
        for bad in ["", "https://x.com", "x.com:80", "8.8.8.8/24", "a b.com", "1.2.3", "home"] { XCTAssertFalse(VPNInput.host(bad), bad) }
        XCTAssertFalse(VPNInput.port("0") || VPNInput.port("65536") || VPNInput.port("a"))
    }
    func testCreateAddChangeRemove() async throws {
        let box = TunnelDouble()
        let client = box.client
        let keys = VPNKeys()
        try await client.create(["enabled": "1", "name": "Home", "pubkey": keys.open, "privkey": keys.secret, "port": "51820", "tunneladdress": "10.10.10.1/24"])
        var state = try await client.read()
        XCTAssertTrue(state.enabled)
        let tunnel = try XCTUnwrap(state.tunnels.first)
        XCTAssertEqual(tunnel.device, "wg0")
        let id = try await client.addPeer(["enabled": "1", "name": "iPhone", "pubkey": Self.peer, "tunneladdress": "10.10.10.2/32"], tunnel: tunnel.id)
        try await client.change(peer: id, tunnels: [tunnel.id], ["name": "Phone"])
        state = try await client.read()
        XCTAssertEqual(state.tunnels.first?.peers.map(\.name), ["Phone"])
        do {
            try await client.change(peer: id, tunnels: [], ["name": "x"])
            XCTFail("A peer without its VPN must not be saved")
        } catch {}
        try await client.remove(peer: id)
        state = try await client.read()
        XCTAssertEqual(state.tunnels.first?.peers.count, 0)
    }
    func testFailedImportLeavesNothingBehind() async throws {
        let box = TunnelDouble(refusePeer: true)
        do {
            try await box.client.bringIn(VPNFile(Self.file), name: "Provider")
            XCTFail("Should fail")
        } catch {}
        let (servers, clients, applied) = (await box.servers, await box.clients, await box.applied)
        XCTAssertTrue(servers.isEmpty && clients.isEmpty)
        XCTAssertEqual(applied, 0)
    }
    func testImportDoesNotRerouteTheNetwork() async throws {
        let box = TunnelDouble()
        try await box.client.bringIn(VPNFile(Self.file), name: "Provider")
        let server = await box.servers.values.first
        XCTAssertEqual(server?["disableroutes"], "1")
        let state = try await box.client.read()
        XCTAssertEqual(state.tunnels.first?.outgoing, true)
        let applied = await box.applied
        XCTAssertEqual(applied, 1)
    }
    func testLiveStatus() throws {
        let state = try VPNClient.parse(
            general: ["general": ["enabled": "1"]],
            servers: ["rows": [["uuid": "a", "name": "Home", "enabled": "1", "instance": "1", "tunneladdress": "10.1.1.1/24", "peers": "p"]]],
            clients: ["rows": [["uuid": "p", "name": "Mac", "enabled": "1", "pubkey": "K", "servers": "a"]]],
            live: ["rows": [["if": "wg1", "type": "interface", "status": "up"],
                ["if": "wg1", "type": "peer", "public-key": "K", "latest-handshake-age": 12, "transfer-rx": 5, "transfer-tx": 6] as Object]])
        let tunnel = try XCTUnwrap(state.tunnels.first)
        XCTAssertTrue(tunnel.up)
        XCTAssertEqual(tunnel.peers.first?.status, .online)
        XCTAssertEqual(tunnel.peers.first?.sent, 6)
    }
    @MainActor func testSuggestionsAndChecklist() async throws {
        let model = Monitor()
        model.vpn = VPNState()
        model.rows[.interfaces] = [
            ["identifier": "wan", "description": "WAN", "device": "igb0", "addr4": "100.70.1.2/24"],
            ["identifier": "lan", "description": "LAN", "device": "igb1", "addr4": "10.10.10.1/24"],
        ]
        model.rows[.rules] = []
        model.rows[.outbound] = []
        XCTAssertEqual(model.wanAddress?.reach, .shared)
        XCTAssertEqual(model.suggestedDNS, "10.10.10.1")
        XCTAssertEqual(model.suggestedNetwork, "10.66.66.1/24")
        XCTAssertEqual(model.homeNetworks.map(\.cidr), ["10.10.10.0/24"])
        let tunnel = VPNTunnel(id: "a", name: "Home", port: "51820", addresses: ["10.66.66.1/24"], instance: "0")
        XCTAssertFalse(model.isDone(.port, tunnel) || model.isDone(.access, tunnel) || model.isDone(.internet, tunnel))
        let port = model.request(.port, tunnel).seed
        XCTAssertEqual(port["interface"], "wan")
        model.rows[.rules] = [port.merging(["uuid": Demo.uuid(1)]) { $1 }]
        XCTAssertTrue(model.isDone(.port, tunnel))
        XCTAssertFalse(model.isDone(.access, tunnel))
        let other = VPNTunnel(id: "b", name: "Other", port: "51821", instance: "1")
        XCTAssertFalse(model.isDone(.port, other))
        // Demo changes stay in the sample data.
        try await model.changeVPN("Test", "", demo: { $0.tunnels.append(tunnel) }) { _ in XCTFail("Must not reach a firewall") }
        XCTAssertEqual(model.vpn?.tunnels.count, 1)
        XCTAssertEqual(model.suggestedPort, "51821")
    }
    /// A rule for the VPN must never end up on another interface.
    @MainActor func testRuleNeedsItsInterface() async throws {
        let model = Monitor()
        var request = EditRequest(seed: ["interface": "nowhere", "action": "pass"])
        request.exact = true
        do {
            _ = try await model.prepare(request)
            XCTFail("Should refuse")
        } catch {}
        for step in Monitor.VPNStep.allCases {
            let change = try await model.prepare(model.request(step, model.vpn!.tunnels[0]))
            XCTAssertFalse(change.fields["interface"] ?? "" == "lan", "\(step)")
            if step == .port { XCTAssertEqual(change.fields["destination_port"], "51820") }
        }
    }
}

final class RowStoreTests: XCTestCase {
    @MainActor func testOnlyRealChangesCount() {
        let model = Monitor()
        model.rows[.devices] = [["mac": "a"]]
        let before = model.rows.version(.devices)
        model.rows[.devices] = [["mac": "a"]]
        XCTAssertEqual(model.rows.version(.devices), before)
        model.rows[.devices] = [["mac": "b"]]
        XCTAssertNotEqual(model.rows.version(.devices), before)
    }
}
