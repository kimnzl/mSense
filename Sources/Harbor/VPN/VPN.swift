import CryptoKit
import Foundation
import Security

/// The WireGuard setup on the firewall. Private keys are never read into the app.
struct VPNState: Equatable, Sendable {
    var enabled = false
    var tunnels: [VPNTunnel] = []
    static let demo = VPNState(
        enabled: true,
        tunnels: [
            VPNTunnel(
                id: Demo.uuid(201), name: "Home", port: "51820", addresses: ["10.10.10.1/24"], instance: "0",
                publicKey: "8Xb0Yk3n6k9Wq0J0bXfV3m2n4Yp5r7sTuVwXyZ01234=", endpoint: "home.example.com:51820", dns: "192.168.1.1", up: true,
                peers: [
                    VPNPeer(id: Demo.uuid(202), name: "iPhone", addresses: ["10.10.10.2/32"], status: .online, seen: 42, received: 48_200_000, sent: 312_000_000),
                    VPNPeer(id: Demo.uuid(203), name: "MacBook", addresses: ["10.10.10.3/32"], status: .stale, seen: 86_400),
                ])
        ])
}
struct VPNTunnel: Identifiable, Equatable, Sendable {
    var id = ""
    var name = ""
    var enabled = true
    var port = ""
    var addresses: [String] = []
    var instance = ""
    var publicKey = ""
    var endpoint = ""
    var dns = ""
    var up = false
    var peers: [VPNPeer] = []
    /// The network interface OPNsense creates for it.
    var device: String { "wg" + instance }
    var network: IPv4Network? { addresses.lazy.compactMap(IPv4Network.init).first }
    /// A tunnel whose peers have an address of their own calls out, for example to a VPN provider.
    var outgoing: Bool { peers.contains { !$0.host.isEmpty } }
}
struct VPNPeer: Identifiable, Equatable, Sendable {
    enum Status: Sendable { case online, stale, offline }
    var id = ""
    var name = ""
    var enabled = true
    var addresses: [String] = []
    var host = ""
    var port = ""
    var publicKey = ""
    var status = Status.offline
    /// Seconds since the last handshake.
    var seen: Int?
    var received: Int64 = 0
    var sent: Int64 = 0
    var summary: String {
        guard enabled else { return "Off" }
        guard let seen else { return "Never connected" }
        if status == .online { return "Connected" }
        return "Last seen " + Date(timeIntervalSinceNow: -Double(seen)).formatted(.relative(presentation: .named))
    }
}

struct IPv4Network: Equatable, Sendable {
    let address: UInt32
    let bits: Int
    init?(_ text: String) {
        let parts = text.clean.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, let value = Self.number(parts[0]) else { return nil }
        guard let bits = parts.count == 2 ? (parts[1].numeric ? Int(parts[1]) : nil) : 32, (0...32).contains(bits) else { return nil }
        (address, self.bits) = (value, bits)
    }
    static func number(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard String(part).numeric, part.count <= 3, let byte = UInt8(part) else { return nil }
            value = value << 8 | UInt32(byte)
        }
        return value
    }
    static func text(_ value: UInt32) -> String {
        [24, 16, 8, 0].map { String(value >> UInt32($0) & 255) }.joined(separator: ".")
    }
    var mask: UInt32 { bits == 0 ? 0 : ~UInt32(0) << UInt32(32 - bits) }
    var base: UInt32 { address & mask }
    var last: UInt32 { base | ~mask }
    /// "192.168.1.0/24"
    var cidr: String { Self.text(base) + "/" + String(bits) }
    func overlaps(_ other: IPv4Network) -> Bool { base <= other.last && other.base <= last }
    /// The first address that nobody uses yet.
    func free(besides used: [String]) -> String? {
        guard bits <= 30 else { return nil }
        let taken = Set(used.compactMap(IPv4Network.init).map(\.address) + [address])
        var next = base + 1
        while next < last {
            if !taken.contains(next) { return Self.text(next) }
            next += 1
        }
        return nil
    }
    /// Addresses that can't be reached from the internet.
    enum Reach { case open, shared, local }
    var reach: Reach {
        func inside(_ text: String) -> Bool { IPv4Network(text)!.overlaps(IPv4Network(Self.text(address))!) }
        if inside("100.64.0.0/10") { return .shared }
        return ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8"].contains(where: inside) ? .local : .open
    }
}

/// A key pair made on this device.
struct VPNKeys {
    let secret: String
    let open: String
    init() {
        var bytes = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        bytes[bytes.startIndex] &= 248
        bytes[bytes.startIndex + 31] = bytes[bytes.startIndex + 31] & 127 | 64
        // Setting those bits is part of the algorithm, so the result is always a valid key.
        let key = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes)
        secret = bytes.base64EncodedString()
        open = key.publicKey.rawRepresentation.base64EncodedString()
    }
    static func open(for secret: String) -> String? {
        guard let data = Data(base64Encoded: secret), data.count == 32,
            let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
        else { return nil }
        return key.publicKey.rawRepresentation.base64EncodedString()
    }
    static func valid(_ key: String) -> Bool { Data(base64Encoded: key)?.count == 32 }
    static func shared() -> String { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() } }
}

/// The text file every WireGuard app understands.
struct VPNFile {
    struct Peer {
        var publicKey = ""
        var sharedKey = ""
        var allowed: [String] = []
        var host = ""
        var port = ""
        var keepalive = ""
    }
    var secret = ""
    var addresses: [String] = []
    var dns: [String] = []
    var mtu = ""
    var port = ""
    var peers: [Peer] = []
    init(_ text: String) throws {
        guard text.utf8.count < 65_536 else { throw Problem("This file is too large for a WireGuard configuration.") }
        var section = ""
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "").clean
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                section = line.lowercased()
                if section == "[peer]" { peers.append(Peer()) }
                continue
            }
            let pair = line.split(separator: "=", maxSplits: 1).map { String($0).clean }
            guard pair.count == 2 else { continue }
            let value = pair[1]
            if section == "[interface]" {
                switch pair[0].lowercased() {
                case "privatekey": secret = value
                case "address": addresses += value.csv
                case "dns": dns += value.csv.filter { Change.addressFamily($0) != nil }
                case "mtu": mtu = value
                case "listenport": port = value
                default: break
                }
            } else if section == "[peer]", let i = peers.indices.last {
                switch pair[0].lowercased() {
                case "publickey": peers[i].publicKey = value
                case "presharedkey": peers[i].sharedKey = value
                case "allowedips": peers[i].allowed += value.csv
                case "persistentkeepalive": peers[i].keepalive = value == "off" || value == "0" ? "" : value
                case "endpoint":
                    guard let cut = value.lastIndex(of: ":") else { break }
                    peers[i].host = value[..<cut].trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                    peers[i].port = String(value[value.index(after: cut)...])
                default: break
                }
            }
        }
        guard VPNKeys.open(for: secret) != nil else { throw Problem("The file needs an [Interface] section with a valid PrivateKey.") }
        guard !addresses.isEmpty, addresses.allSatisfy({ Change.addressFamily($0) != nil }) else {
            throw Problem("The file needs an Address in its [Interface] section.")
        }
        guard !peers.isEmpty, peers.allSatisfy({ VPNKeys.valid($0.publicKey) }) else {
            throw Problem("The file needs a [Peer] section with a valid PublicKey.")
        }
        guard peers.allSatisfy({ !$0.allowed.isEmpty && $0.allowed.allSatisfy { Change.addressFamily($0) != nil } }) else {
            throw Problem("Check the AllowedIPs in the [Peer] section.")
        }
    }
    /// Would send all internet traffic through the tunnel.
    var takesEverything: Bool { peers.contains { $0.allowed.contains { $0.hasSuffix("/0") } } }

    static func device(keys: VPNKeys, address: String, dns: String, server: String, shared: String, allowed: [String], endpoint: String) -> String {
        var lines = ["[Interface]", "PrivateKey = " + keys.secret, "Address = " + address]
        if !dns.isEmpty { lines.append("DNS = " + dns) }
        lines += [
            "", "[Peer]", "PublicKey = " + server, "PresharedKey = " + shared, "AllowedIPs = " + allowed.joined(separator: ", "),
            "Endpoint = " + endpoint, "PersistentKeepalive = 25",
        ]
        return lines.joined(separator: "\n") + "\n"
    }
}

enum VPNInput {
    /// OPNsense accepts letters, digits, dots, dashes and underscores in names.
    static func name(_ text: String) -> String {
        let plain = text.clean.folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "[’']", with: "", options: .regularExpression)
        return String(plain.replacingOccurrences(of: "[^0-9A-Za-z._-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(64))
    }
    static func port(_ text: String) -> Bool { text.numeric && (1...65535).contains(Int(text) ?? 0) }
    static func host(_ text: String) -> Bool {
        if Change.addressFamily(text) != nil && !text.contains("/") { return true }
        return text.count <= 253
            && text.range(of: #"^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z][A-Za-z0-9-]*[A-Za-z0-9]$"#, options: .regularExpression) != nil
    }
    /// "home.example.com:51820", with brackets around IPv6.
    static func endpoint(_ host: String, _ port: String) -> String { (host.contains(":") ? "[" + host + "]" : host) + ":" + port }
    static func split(_ endpoint: String) -> (host: String, port: String) {
        if endpoint.hasPrefix("["), let end = endpoint.firstIndex(of: "]") {
            return (String(endpoint[endpoint.index(after: endpoint.startIndex)..<end]), String(endpoint[end...].dropFirst(2)))
        }
        let parts = endpoint.split(separator: ":").map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : (endpoint, "")
    }
}

/// Reads and writes the WireGuard settings through fixed API paths.
struct VPNClient: Sendable {
    let api: PolicyClient
    func read() async throws -> VPNState {
        async let general = api.get("wireguard/general/get")
        async let servers = api.get("wireguard/server/searchServer")
        async let clients = api.get("wireguard/client/searchClient")
        async let live = try? api.get("wireguard/service/show")
        return try await Self.parse(general: general, servers: servers, clients: clients, live: live ?? [:])
    }
    static func parse(general: Object, servers: Object, clients: Object, live: Object) throws -> VPNState {
        guard let tunnels = servers["rows"] as? [Object], let devices = clients["rows"] as? [Object] else {
            throw Problem("The firewall returned an unexpected WireGuard answer.")
        }
        func text(_ row: Object, _ key: String) -> String { (JSONFields.text(row[key]) ?? "").clean }
        func number(_ row: Object, _ key: String) -> Int64 { Int64(text(row, key)) ?? 0 }
        let records = live["rows"] as? [Object] ?? []
        var state = VPNState()
        state.enabled = text(general["general"] as? Object ?? [:], "enabled") == "1"
        state.tunnels = tunnels.map { row in
            var tunnel = VPNTunnel(
                id: text(row, "uuid"), name: text(row, "name"), enabled: text(row, "enabled") == "1", port: text(row, "port"),
                addresses: text(row, "tunneladdress").csv, instance: text(row, "instance"), publicKey: text(row, "pubkey"),
                endpoint: text(row, "endpoint"), dns: text(row, "peer_dns"))
            tunnel.up = records.contains { text($0, "type") == "interface" && text($0, "if") == tunnel.device && text($0, "status") == "up" }
            let linked = Set(text(row, "peers").csv)
            tunnel.peers = devices.filter { linked.contains(text($0, "uuid")) || text($0, "servers").csv.contains(tunnel.id) }.map { item in
                var peer = VPNPeer(
                    id: text(item, "uuid"), name: text(item, "name"), enabled: text(item, "enabled") == "1",
                    addresses: text(item, "tunneladdress").csv, host: text(item, "serveraddress"), port: text(item, "serverport"),
                    publicKey: text(item, "pubkey"))
                if let now = records.first(where: { text($0, "type") == "peer" && text($0, "if") == tunnel.device && text($0, "public-key") == peer.publicKey }) {
                    peer.seen = Int(text(now, "latest-handshake-age"))
                    peer.status = peer.seen == nil ? .offline : peer.seen! <= 300 ? .online : .stale
                    peer.received = number(now, "transfer-rx")
                    peer.sent = number(now, "transfer-tx")
                }
                return peer
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return tunnel
        }
        return state
    }
    private func save(_ path: String, _ container: String, _ fields: Row) async throws -> String {
        let answer = try await api.post(path, [container: fields])
        guard PolicyClient.status(answer) == "saved" else { throw Problem("The firewall did not confirm this save.") }
        return answer["uuid"] as? String ?? ""
    }
    private func created(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw Problem("No ID returned after save. Check the VPN page before retrying.") }
        return id
    }
    func addTunnel(_ fields: Row) async throws -> String {
        try created(await save("wireguard/server/addServer", "server", fields))
    }
    func addPeer(_ fields: Row, tunnel: String) async throws -> String {
        try created(await save("wireguard/client/addClient", "client", fields.merging(["servers": tunnel]) { _, new in new }))
    }
    func change(tunnel: String, _ fields: Row) async throws {
        guard UUID(uuidString: tunnel) != nil else { throw Problem("No editable record ID.") }
        _ = try await save("wireguard/server/setServer/" + tunnel, "server", fields)
    }
    /// `tunnels` has to come along: OPNsense unlinks the peer from every tunnel that isn't named.
    func change(peer: String, tunnels: [String], _ fields: Row) async throws {
        guard UUID(uuidString: peer) != nil, !tunnels.isEmpty else { throw Problem("No editable record ID.") }
        _ = try await save("wireguard/client/setClient/" + peer, "client", fields.merging(["servers": tunnels.joined(separator: ",")]) { _, new in new })
    }
    func remove(tunnel: String) async throws { try await delete("wireguard/server/delServer/", tunnel) }
    func remove(peer: String) async throws { try await delete("wireguard/client/delClient/", peer) }
    private func delete(_ path: String, _ id: String) async throws {
        guard UUID(uuidString: id) != nil else { throw Problem("No editable record ID.") }
        guard PolicyClient.status(try await api.post(path + id)) == "deleted" else { throw Problem("Deletion was not confirmed.") }
    }
    /// Loads the saved settings into the running VPN.
    func apply() async throws { try await api.checked("wireguard/service/reconfigure") }
    func turnOn() async throws { _ = try await save("wireguard/general/set", "general", ["enabled": "1"]) }

    func create(_ fields: Row) async throws {
        let id = try await addTunnel(fields)
        do {
            try await turnOn()
            try await apply()
        } catch { throw Problem("The VPN was saved, but it could not be started. " + error.localizedDescription) }
        guard try await read().tunnels.contains(where: { $0.id == id && $0.enabled }) else { throw Problem("The VPN could not be verified. Refresh before trying again.") }
    }
    /// All or nothing: a half imported tunnel is taken back before it is ever loaded.
    func bringIn(_ file: VPNFile, name: String) async throws {
        var fields: Row = [
            "enabled": "1", "name": name, "privkey": file.secret, "pubkey": VPNKeys.open(for: file.secret) ?? "",
            "tunneladdress": file.addresses.joined(separator: ","), "disableroutes": file.takesEverything ? "1" : "0",
        ]
        if VPNInput.port(file.port) { fields["port"] = file.port }
        if file.mtu.numeric { fields["mtu"] = file.mtu }
        let tunnel = try await addTunnel(fields)
        var peers: [String] = []
        do {
            for (i, peer) in file.peers.enumerated() {
                var item: Row = [
                    "enabled": "1", "name": file.peers.count == 1 ? name : name + "-\(i + 1)", "pubkey": peer.publicKey,
                    "tunneladdress": peer.allowed.map { $0.contains("/") ? $0 : $0 + ($0.contains(":") ? "/128" : "/32") }.joined(separator: ","),
                ]
                if !peer.sharedKey.isEmpty { item["psk"] = peer.sharedKey }
                if !peer.host.isEmpty { item["serveraddress"] = peer.host; item["serverport"] = peer.port }
                if !peer.keepalive.isEmpty { item["keepalive"] = peer.keepalive }
                peers.append(try await addPeer(item, tunnel: tunnel))
            }
        } catch {
            let reason = error.localizedDescription
            do {
                for id in peers { try await remove(peer: id) }
                try await remove(tunnel: tunnel)
            } catch { throw Problem(reason + " Part of the import is still saved as “\(name)”. Delete it on the VPN page.") }
            throw Problem(reason)
        }
        try await turnOn()
        try await apply()
    }
}

extension Monitor {
    func readVPN() async {
        guard live else { return }
        let owner = profile
        let started = Date()
        do {
            let state = try await VPNClient(api: PolicyClient(api: reader())).read()
            guard live, owner.login == profile.login, !stale(started) else { return }
            permissions.vpn = AccessResult(nil, path: "wireguard/general/get")
            if vpn != state { vpn = state }
            if !vpnIssue.isEmpty { vpnIssue = "" }
        } catch {
            guard live, owner.login == profile.login, !(error is CancellationError), (error as? URLError)?.code != .cancelled else {
                return
            }
            if error is AccessDenied || permissions.vpn?.blocked != true {
                permissions.vpn = AccessResult(error, path: "wireguard/general/get")
            }
            if error is AccessDenied { vpn = nil }
            vpnIssue = error.localizedDescription
        }
    }
    /// Runs one change. `demo` makes the same change to the sample data.
    func changeVPN(
        _ title: String, _ details: String, demo: (inout VPNState) -> Void, _ work: (VPNClient) async throws -> Void
    ) async throws {
        guard !vpnBlocked else { throw Problem("WireGuard changes are unavailable. Check Settings → API access.") }
        try await change(title, details, reread: readVPN) {
            var state = vpn ?? VPNState()
            demo(&state)
            vpn = state
        } work: { try await work(VPNClient(api: $0)) }
    }
    /// Runs one change on the firewall, or on the sample data, and reads the result.
    func change(
        _ title: String, _ details: String, ai: Bool = false, reread: () async -> Void, demo: () throws -> Void, work: (PolicyClient) async throws -> Void
    ) async throws {
        guard !readOnly else { throw Problem("Read-only mode is on. Changes cannot be applied.") }
        guard !writing, !updating else { throw Problem("Another change is in progress. Try again in a moment.") }
        syncMigrationStatus()
        guard !migrationPending else { throw Problem("Finish or recover the rule migration first.") }
        writing = true
        do {
            if live {
                let api = API(profile)
                defer { api.session.invalidateAndCancel() }
                try await work(PolicyClient(api: api))
            } else {
                try demo()
            }
            writing = false
        } catch {
            writing = false
            if (error as? Problem)?.readOnly == true { enforceReadOnly() }
            await reread()
            throw error
        }
        await reread()
        report(title, details, ai: ai)
    }

    // MARK: Suggestions

    var wan: Row? {
        let list = rows[.interfaces] ?? []
        return list.first { $0["identifier"] == "wan" } ?? list.first { $0["description"]?.uppercased() == "WAN" }
    }
    var wanAddress: IPv4Network? { wan?.field("addr4", "ipv4").csv.lazy.compactMap(IPv4Network.init).first }
    /// Networks behind the firewall, without the internet side and other tunnels.
    var homeNetworks: [IPv4Network] {
        (rows[.interfaces] ?? []).filter { $0["identifier"] != wan?["identifier"] && !($0["device"] ?? "").hasPrefix("wg") }
            .compactMap { IPv4Network($0.firstValue("addr4", "ipv4")) }.filter { $0.reach == .local && $0.address >> 24 != 127 }
            // Without a mask the usual home network size is the best guess.
            .map { $0.bits == 32 ? IPv4Network(IPv4Network.text($0.address) + "/24")! : $0 }
    }
    var suggestedDNS: String {
        let lan = (rows[.interfaces] ?? []).first { $0["identifier"] == "lan" }
        return (lan.flatMap { IPv4Network($0.firstValue("addr4", "ipv4")) } ?? homeNetworks.first).map { IPv4Network.text($0.address) } ?? ""
    }
    var suggestedNetwork: String {
        let used = homeNetworks + [wanAddress].compactMap { $0 } + (vpn?.tunnels ?? []).flatMap { $0.addresses.compactMap(IPv4Network.init) }
        return ["10.10.10.1/24", "10.66.66.1/24", "10.77.0.1/24", "172.27.0.1/24", "192.168.77.1/24"]
            .first { text in !used.contains { $0.overlaps(IPv4Network(text)!) } } ?? ""
    }
    var suggestedPort: String {
        let used = Set((vpn?.tunnels ?? []).map(\.port))
        return (51820...51899).map(String.init).first { !used.contains($0) } ?? ""
    }

    // MARK: Firewall access

    enum VPNStep: CaseIterable { case port, access, internet }
    /// The names a rule may use for the network behind a tunnel.
    private func handles(_ tunnel: VPNTunnel) -> Set<String> {
        let own = (rows[.interfaces] ?? []).first { $0["device"] == tunnel.device }
        return Set(["wireguard", own?["identifier"], own?["description"]].compactMap { $0?.lowercased() })
    }
    private func assigned(_ tunnel: VPNTunnel) -> Bool {
        (rows[.interfaces] ?? []).contains { $0["device"] == tunnel.device && !($0["identifier"] ?? "").isEmpty }
    }
    func isDone(_ step: VPNStep, _ tunnel: VPNTunnel) -> Bool {
        let passing = inventory.filter { $0["action"] == "pass" && $0.isEnabled }
        func on(_ rule: Row, _ names: Set<String>) -> Bool {
            !rule.flag("interfacenot") && !names.isDisjoint(with: rule.firstValue("interface", "%interface").lowercased().csv)
        }
        switch step {
        case .port:
            let outside = Set(["wan", wan?["identifier"], wan?["description"]].compactMap { $0?.lowercased() })
            return passing.contains { rule in
                guard on(rule, outside), ["udp", "tcp/udp", "any", ""].contains(rule.firstValue("protocol").lowercased()) else { return false }
                let port = rule.firstValue("destination_port", "destination.port")
                if port.isEmpty || port == "any" || port == tunnel.port { return true }
                let range = port.split(separator: "-").compactMap { Int($0) }
                return range.count == 2 && Int(tunnel.port).map { range[0] <= $0 && $0 <= range[1] } == true
            }
        case .access: return passing.contains { on($0, handles(tunnel)) }
        case .internet:
            if assigned(tunnel) { return true }
            guard let network = tunnel.network else { return false }
            return (rows[.outbound] ?? []).contains { row in
                row.isEnabled && row.firstValue("source_net", "source.network").csv.compactMap(IPv4Network.init).contains { $0.overlaps(network) }
            }
        }
    }
    func request(_ step: VPNStep, _ tunnel: VPNTunnel) -> EditRequest {
        let side = wan?["identifier"] ?? "wan"
        var request: EditRequest
        switch step {
        case .port:
            request = EditRequest(seed: [
                "description": "Allow VPN connections to " + tunnel.name, "action": "pass", "interface": side, "direction": "in",
                "ipprotocol": "inet", "protocol": "UDP", "source_net": "any", "destination_net": side + "ip",
                "destination_port": tunnel.port, "enabled": "1",
            ])
        case .access:
            let own = (rows[.interfaces] ?? []).first { $0["device"] == tunnel.device }?["identifier"] ?? ""
            request = EditRequest(seed: [
                "description": "Allow " + tunnel.name + " VPN devices", "action": "pass", "interface": own.isEmpty ? "wireguard" : own,
                "direction": "in", "ipprotocol": "inet", "protocol": "any", "source_net": tunnel.network?.cidr ?? "any",
                "destination_net": "any", "enabled": "1",
            ])
        case .internet:
            request = EditRequest(
                resource: .outbound,
                seed: [
                    "description": "Internet for " + tunnel.name + " VPN", "interface": side, "source_net": tunnel.network?.cidr ?? "",
                    "destination_net": "any", "target": side + "ip", "enabled": "1",
                ])
        }
        request.exact = true
        return request
    }
}
