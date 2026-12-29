import CryptoKit
import Foundation
import Security

struct Problem: LocalizedError {
    let errorDescription: String?
    var readOnly = false
    init(_ message: String) { errorDescription = message }
}

struct AccessDenied: LocalizedError, Equatable, Sendable {
    let privileges: [String]
    let write: Bool
    let endpoint: String
    init(privileges: [String], write: Bool, endpoint: String = "") {
        self.privileges = privileges
        self.write = write
        self.endpoint = endpoint
    }
    var errorDescription: String? {
        guard !privileges.isEmpty else {
            return endpoint.isEmpty
                ? "Access denied. Check the API user’s privileges."
                : "Access denied for /api/\(endpoint). Check the API user’s privileges."
        }
        let list = privileges.map { "“\($0)”" }.joined(separator: " or ")
        let suffix = endpoint.isEmpty ? "" : " (/api/\(endpoint))"
        if write {
            return "Access denied\(suffix). Check that the API user has \(list) and not “System: Deny config write”."
        }
        return "Access denied. Missing privilege: \(list)\(suffix). Add it under System → Access → Users."
    }
}

struct OPNsenseVersion: Comparable, Equatable, Sendable {
    let major: Int
    let minor: Int
    init(major: Int, minor: Int) {
        self.major = major
        self.minor = minor
    }
    init?(parsing raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let pattern = #"(?:^|OPNsense\s+)(\d+)\.(\d+)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let majorRange = Range(match.range(at: 1), in: text),
            let minorRange = Range(match.range(at: 2), in: text),
            let major = Int(text[majorRange]), let minor = Int(text[minorRange])
        else { return nil }
        self.major = major
        self.minor = minor
    }
    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.major, lhs.minor) < (rhs.major, rhs.minor) }
    static let minimum = Self(major: 25, minor: 1)
    var supported: Bool { self >= Self.minimum }
    static let unsupportedMessage = "mSense requires OPNsense 25.1 or later."
    /// OPNsense 25.7+ standardized API routes and ACL patterns to snake_case.
    var usesSnakeCase: Bool { self >= Self(major: 25, minor: 7) }
    /// FilterBaseController removed the savepoint API in 26.7.
    var supportsSavepoint: Bool { supported && self < Self(major: 26, minor: 7) }
    /// Kea leases endpoint moved from `kea/leases4/search` (25.1–25.7) to `kea/leases/search` (26.1+).
    var usesUnifiedKeaLeases: Bool { self >= Self(major: 26, minor: 1) }
}

enum APIVersion: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case automatic = "Automatic"
    case v26_7 = "26.7+ (snake_case)"
    case v25_7 = "25.7 – 26.1 (snake_case)"
    case legacy = "25.1 (camelCase)"

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        let label = try box.decode(String.self)
        // Preserve saved profiles when the oldest supported release changes.
        if label == "24.7 – 25.1 (camelCase)" { self = .legacy }
        else if let value = Self(rawValue: label) { self = value }
        else { throw DecodingError.dataCorruptedError(in: box, debugDescription: "Unknown API version") }
    }
    var id: Self { self }

    var prefersSnakeCase: Bool { self != .legacy }
    var allowsFallback: Bool { self == .automatic }
    var supportsSavepoint: Bool? {
        switch self {
        case .automatic: nil
        case .v26_7: false
        case .v25_7, .legacy: true
        }
    }
    var usesUnifiedKeaLeases: Bool? {
        switch self {
        case .automatic: nil
        case .v26_7: true
        case .v25_7: nil
        case .legacy: false
        }
    }
    var hintVersion: OPNsenseVersion? {
        switch self {
        case .automatic: nil
        case .v26_7: OPNsenseVersion(major: 26, minor: 7)
        case .v25_7: OPNsenseVersion(major: 26, minor: 1)
        case .legacy: OPNsenseVersion(major: 25, minor: 1)
        }
    }
}

enum APIRouteStyle: Equatable, Sendable {
    case snakeCase
    case camelCase
}

/// Remembers each firewall's detected OPNsense version and working route casing across short-lived API instances.
final class APICompatibilityCache: @unchecked Sendable {
    static let shared = APICompatibilityCache()
    private let lock = NSLock()
    private var versions: [String: OPNsenseVersion] = [:]
    private var defaultStyles: [String: APIRouteStyle] = [:]
    private var controllerStyles: [String: APIRouteStyle] = [:]

    private static func controllerKey(_ origin: String, _ path: String) -> String {
        let controller = API.snakeCase(path).split(separator: "/").prefix(2).joined(separator: "/")
        return origin + "|" + controller
    }
    func version(for origin: String) -> OPNsenseVersion? { lock.withLock { versions[origin] } }
    func setVersion(_ version: OPNsenseVersion, for origin: String) {
        lock.withLock {
            versions[origin] = version
            if defaultStyles[origin] == nil {
                defaultStyles[origin] = version.usesSnakeCase ? .snakeCase : .camelCase
            }
        }
    }
    func style(for origin: String, path: String) -> APIRouteStyle? {
        let key = Self.controllerKey(origin, path)
        return lock.withLock { controllerStyles[key] ?? defaultStyles[origin] }
    }
    func record(_ style: APIRouteStyle, for origin: String, path: String) {
        let key = Self.controllerKey(origin, path)
        lock.withLock {
            controllerStyles[key] = style
            if defaultStyles[origin] == nil { defaultStyles[origin] = style }
        }
    }
    func reset(for origin: String) {
        lock.withLock {
            versions[origin] = nil
            defaultStyles[origin] = nil
            for key in controllerStyles.keys where key.hasPrefix(origin + "|") {
                controllerStyles[key] = nil
            }
        }
    }
}

struct Profile: Codable, Equatable, Identifiable {
    var address = "https://192.168.1.1"
    var key = ""
    var secret = ""
    var pin = ""
    var apiVersion: APIVersion = .automatic
    var readOnly = false

    /// Chosen by the person.
    var name: String?
    /// What the firewall calls itself. Kept so a list can name it without asking.
    var known: String?

    /// The same for every way to type one address. Each saved firewall has its own.
    var id: String { (try? origin()).flatMap(Self.place) ?? address.lowercased() }
    private static func place(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        guard let port = url.port, port != 443 else { return host }
        return host + ":" + String(port)
    }
    var title: String { [name, known].compactMap { $0 }.first { !$0.isEmpty } ?? id }
    /// Everything that matters for connecting. A new name doesn't make it another connection.
    var login: [String] { [address, key, secret, pin, apiVersion.rawValue, String(readOnly)] }

    func origin() throws -> URL {
        guard let parts = URLComponents(string: address), parts.scheme == "https",
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
            parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path),
            (1...65535).contains(parts.port ?? 443), let url = parts.url
        else {
            throw Problem("Enter an HTTPS address with no path, such as https://192.168.1.1.")
        }
        return url
    }

    static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.harbor.opnsense", kSecAttrAccount as String: "firewall",
    ]
    /// The firewall that is open.
    static func read() throws -> Profile? { try all().first }
    /// Every saved firewall, the open one first.
    static func all() throws -> [Profile] {
        var q = query
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &value)
        if result == errSecItemNotFound { return [] }
        guard result == errSecSuccess, let data = value as? Data else {
            throw Problem("Unable to read Keychain. Unlock it and reopen mSense.")
        }
        return try JSONDecoder().decode(Stored.self, from: data).list
    }
    /// One item for all of them, so they change together. The open one is written the way earlier versions did,
    /// and those can still read it.
    struct Stored: Codable {
        var list: [Profile]
        private enum Keys: String, CodingKey { case others }
        init(_ list: [Profile]) { self.list = list }
        init(from decoder: Decoder) throws {
            let open = try Profile(from: decoder)
            list = [open] + (try decoder.container(keyedBy: Keys.self).decodeIfPresent([Profile].self, forKey: .others) ?? [])
        }
        func encode(to encoder: Encoder) throws {
            try list.first?.encode(to: encoder)
            var more = encoder.container(keyedBy: Keys.self)
            try more.encode(Array(list.dropFirst()), forKey: .others)
        }
    }
    static func keep(_ list: [Profile]) throws {
        guard !list.isEmpty else { return try forget() }
        let changes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(Stored(list))]
        var result = SecItemUpdate(Self.query as CFDictionary, changes as CFDictionary)
        if result == errSecItemNotFound {
            #if os(iOS)
                result = Self.addShared(changes)
                if result == errSecSuccess { return }
            #endif
            var q = Self.query.merging(changes) { _, new in new }
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            result = SecItemAdd(q as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Problem("Keychain could not save this connection.") }
    }
    #if os(iOS)
        /// Widgets and background checks read the login too, also while the device is locked.
        /// It never leaves this device, and only mSense and its widgets can open it.
        private static func addShared(_ data: [String: Any]) -> OSStatus {
            var q = query.merging(data) { _, new in new }
            q[kSecAttrAccessGroup as String] = Shelf.group
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(q as CFDictionary, nil)
        }
        /// Moves a login saved by an earlier version to where widgets can read it.
        /// The old copy goes only after the new one was written.
        static func share() {
            var q = query
            q[kSecReturnData as String] = true
            q[kSecReturnAttributes as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitAll
            var found: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &found) == errSecSuccess, let items = found as? [[String: Any]],
                !items.contains(where: { $0[kSecAttrAccessGroup as String] as? String == Shelf.group }),
                let old = items.first, let data = old[kSecValueData as String] as? Data,
                let group = old[kSecAttrAccessGroup as String] as? String,
                addShared([kSecValueData as String: data]) == errSecSuccess
            else { return }
            var stale = query
            stale[kSecAttrAccessGroup as String] = group
            SecItemDelete(stale as CFDictionary)
        }
    #endif
    /// Forgets every firewall.
    static func forget() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard [errSecSuccess, errSecItemNotFound].contains(result) else {
            throw Problem("Keychain could not remove this connection.")
        }
    }
}

extension Profile {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? "https://192.168.1.1"
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        secret = try c.decodeIfPresent(String.self, forKey: .secret) ?? ""
        pin = try c.decodeIfPresent(String.self, forKey: .pin) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name)
        known = try c.decodeIfPresent(String.self, forKey: .known)
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        apiVersion = try c.decodeIfPresent(APIVersion.self, forKey: .apiVersion) ?? .automatic
    }
}

/// Where the firewalls are saved. Tests bring their own, so they never touch a real login.
struct Keyring {
    var read: () throws -> [Profile] = Profile.all
    var write: ([Profile]) throws -> Void = Profile.keep
}

final class Trust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let pin: String
    private let lock = NSLock()
    private var fingerprint = ""
    var observed: String { lock.withLock { fingerprint } }
    init(_ pin: String) { self.pin = pin }
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        evaluate(challenge, completionHandler: completionHandler)
    }
    func evaluate(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            let trust = challenge.protectionSpace.serverTrust,
            let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let hash = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined(
            separator: ":")
        if pin.isEmpty && SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.performDefaultHandling, nil)
        } else if pin == hash {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            lock.withLock { fingerprint = hash }
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

typealias Row = [String: String]
extension Dictionary where Key == String, Value == String {
    func field(_ keys: String...) -> String {
        for key in keys { if let value = self[key], !value.isEmpty { return value } }
        return "—"
    }
}
/// Keeps a session usable for as long as anyone can still ask something through it.
/// Starting a request on a session that was invalidated ends the app.
private final class Line: @unchecked Sendable {
    let session: URLSession
    private let lock = NSLock()
    private var shut = false
    init(_ session: URLSession) { self.session = session }
    var closed: Bool { lock.withLock { shut } }
    func close() {
        lock.withLock { shut = true }
        session.getAllTasks { for task in $0 { task.cancel() } }
    }
    deinit { session.finishTasksAndInvalidate() }
}
struct API: Sendable {
    let profile: Profile
    let trust: Trust
    private let line: Line
    var session: URLSession { line.session }
    /// Ends what is being asked and refuses anything new.
    func close() { line.close() }
    /// For the few steps that keep the firewall busy, such as downloading blocklists.
    static let extendedTimeouts: [String: TimeInterval] = [
        "unbound/service/dnsbl": 180, "trafficshaper/service/reconfigure": 180,
        "unbound/service/reconfigure": 60, "firewall/alias/reconfigure": 60,
        "wireguard/service/reconfigure": 60, "core/firmware/info": 30,
    ]
    init(_ p: Profile) {
        profile = p
        trust = Trust(p.pin)
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 18
        line = Line(URLSession(configuration: config, delegate: trust, delegateQueue: nil))
    }
    func fetch(_ section: SectionID) async throws -> [Row] {
        guard section.hasAPI else { return [] }
        if section == .system { return try await systemSnapshot() }
        if section == .leases || section == .tunnels { return try await providers(section) }
        let query: [URLQueryItem] =
            section == .logs
            ? [.init(name: "limit", value: "300")]
            : [.rules, .aliases, .nat, .outbound, .dns, .blocklists, .interfaces].contains(section)
                ? [.init(name: "rowCount", value: "-1")] : []
        let body = section == .services ? Data(#"{"current":1,"rowCount":-1,"sort":{},"searchPhrase":""}"#.utf8) : nil
        return try Self.parse(await request(section.path, query: query, body: body), section)
    }

    func providers(_ section: SectionID) async throws -> [Row] {
        let keaPaths: [String] =
            if profile.apiVersion.usesUnifiedKeaLeases == false
                || (profile.apiVersion == .automatic && effectiveVersion?.usesUnifiedKeaLeases == false)
            {
                ["kea/leases4/search", "kea/leases/search"]
            } else {
                ["kea/leases/search", "kea/leases4/search"]
            }
        let groups: [(String, [String])] =
            section == .leases
            ? [("Dnsmasq", [section.path]), ("Kea", keaPaths)]
            : [("WireGuard", [section.path]), ("OpenVPN", ["openvpn/service/searchSessions"])]
        @Sendable func read(_ name: String, _ paths: [String]) async -> Result<[Row], Error> {
            var lastError: Error?
            var deniedError: AccessDenied?
            for path in paths {
                do {
                    let data = try await request(path, query: [.init(name: "rowCount", value: "-1")])
                    return .success(
                        try Self.parse(data, section).map { $0.merging(["provider": name]) { _, new in new } })
                } catch let denied as AccessDenied {
                    deniedError = deniedError ?? denied
                    lastError = denied
                } catch {
                    lastError = error
                }
            }
            return .failure(deniedError ?? lastError ?? Problem("Could not read \(name)."))
        }
        async let first = read(groups[0].0, groups[0].1)
        async let second = read(groups[1].0, groups[1].1)
        var result: [Row] = []
        var errors: [Error] = []
        for answer in [await first, await second] {
            switch answer {
            case .success(let rows): result += rows
            case .failure(let error): errors.append(error)
            }
        }
        if errors.count == groups.count {
            let denied = errors.compactMap { $0 as? AccessDenied }
            if !denied.isEmpty {
                var seen = Set<String>()
                let needed = denied.flatMap(\.privileges).filter { seen.insert($0).inserted }
                throw AccessDenied(privileges: needed, write: false)
            }
            throw errors[0]
        }
        return result
    }

    func systemSnapshot() async throws -> [Row] {
        @Sendable func read(_ name: String, _ keys: [String]) async throws -> Row {
            let object = try Self.object(await request("diagnostics/system/" + name))
            let values = object["memory"] as? Object ?? object
            return Dictionary(uniqueKeysWithValues: keys.compactMap { key in JSONFields.text(values[key]).map { (key, $0) } })
        }
        async let information = read("systemInformation", ["name", "versions"])
        async let resources = read("systemResources", ["used", "total", "used_frmt", "total_frmt", "arc_frmt"])
        var fields = try await read("systemTime", ["uptime", "datetime", "boottime", "loadavg"])
        fields.merge((try? await information) ?? [:]) { _, new in new }
        fields.merge((try? await resources) ?? [:]) { _, new in new }
        return [fields]
    }

    static func object(_ data: Data) throws -> Object {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw Problem("The firewall returned an unexpected message.")
        }
        return obj
    }

    func firmware() async throws -> String {
        let raw = try Self.object(await request("core/firmware/info"))
        let product = (raw["product"] as? Object) ?? raw
        guard let version = product["product_version"] as? String else {
            throw Problem("Firmware version unavailable.")
        }
        return version
    }

    var effectiveVersion: OPNsenseVersion? {
        profile.apiVersion.hintVersion ?? APICompatibilityCache.shared.version(for: profile.address)
    }

    static func snakeCaseSegment(_ segment: String) -> String {
        var result = ""
        let chars = Array(segment)
        for (i, ch) in chars.enumerated() {
            if ch.isUppercase {
                if i > 0 {
                    let prev = chars[i - 1]
                    let nextIsLower = i + 1 < chars.count && chars[i + 1].isLowercase
                    if prev.isLowercase || prev.isNumber || (prev.isUppercase && nextIsLower) {
                        result.append("_")
                    }
                }
                result.append(ch.lowercased())
            } else {
                result.append(ch)
            }
        }
        return result
    }

    /// Converts module/controller/action segments to snake_case while leaving parameter segments intact.
    static func snakeCase(_ path: String) -> String {
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in 0..<min(3, parts.count) { parts[i] = snakeCaseSegment(parts[i]) }
        return parts.joined(separator: "/")
    }

    /// Converts the action segment (index 2) to camelCase while leaving module, controller and parameters intact.
    static func camelCase(_ path: String) -> String {
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3 else { return path }
        let words = parts[2].split(separator: "_", omittingEmptySubsequences: true)
        guard words.count > 1 else { return path }
        parts[2] = String(words[0]) + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        return parts.joined(separator: "/")
    }

    func candidatePaths(for path: String) -> [(style: APIRouteStyle, path: String)] {
        let snake = Self.snakeCase(path)
        let camel = Self.camelCase(path)
        let preferred: APIRouteStyle
        switch profile.apiVersion {
        case .v26_7, .v25_7:
            preferred = .snakeCase
        case .legacy:
            preferred = .camelCase
        case .automatic:
            if let cached = APICompatibilityCache.shared.style(for: profile.address, path: path) {
                preferred = cached
            } else if let version = APICompatibilityCache.shared.version(for: profile.address) {
                preferred = version.usesSnakeCase ? .snakeCase : .camelCase
            } else {
                preferred = .snakeCase
            }
        }
        let primary = preferred == .snakeCase ? snake : camel
        let secondary = preferred == .snakeCase ? camel : snake
        if !profile.apiVersion.allowsFallback || primary == secondary {
            return [(preferred, primary)]
        }
        let alternate: APIRouteStyle = preferred == .snakeCase ? .camelCase : .snakeCase
        return [(preferred, primary), (alternate, secondary)]
    }

    static func privilege(for path: String, version: OPNsenseVersion? = nil) -> String? {
        let normalized = snakeCase(path)
        let rulesPrivilege =
            (version.map { $0 >= OPNsenseVersion(major: 26, minor: 7) } ?? false)
            ? "Firewall: Rules" : "Firewall: Rules [new]"
        let prefixes: [(String, String)] = [
            ("diagnostics/interface/get_interface_statistics", "Diagnostics: Netstat"),
            ("diagnostics/interface/get_arp", "Diagnostics: ARP Table"),
            ("diagnostics/system/", "Lobby: Dashboard"),
            ("interfaces/overview/", "Status: Interfaces"),
            ("routes/gateway/", "System: Gateways"),
            ("firewall/filter/", rulesPrivilege),
            ("trafficshaper/", "Firewall: Shaper"),
            ("firewall/alias/", "Firewall: Alias: Edit"),
            ("firewall/d_nat/", "Firewall: NAT: Destination NAT"),
            ("firewall/source_nat/", "Firewall: NAT: Source NAT"),
            ("firewall/migration/", "All pages"),
            ("diagnostics/firewall/log", "Diagnostics: Logs: Firewall: Live View"),
            ("dnsmasq/leases/", "Services: Dnsmasq DNS/DHCP: Settings"),
            ("kea/leases", "Services: DHCP: Kea(v4)"),
            ("unbound/", "Services: Unbound"),
            ("diagnostics/netflow/", "Diagnostics: Netflow configuration"),
            ("diagnostics/networkinsight/", "Diagnostics: Network Insight"),
            ("core/service/", "Status: Services"),
            ("wireguard/", "VPN: WireGuard: Configuration"),
            ("openvpn/", "VPN: OpenVPN"),
            ("core/firmware/", "System: Firmware"),
            ("core/backup/", "Diagnostics: Configuration History"),
        ]
        return prefixes.first { normalized.hasPrefix($0.0) }?.1
    }

    static func accessDenied(
        for path: String, body: Data? = nil, version: OPNsenseVersion? = nil
    ) -> AccessDenied {
        let normalized = snakeCase(path)
        let write =
            body != nil && !["core/service/", "core/firmware/"].contains(where: normalized.hasPrefix)
            && !normalized.contains("/search")
        return AccessDenied(
            privileges: privilege(for: normalized, version: version).map { [$0] } ?? [], write: write, endpoint: path)
    }

    private func send(_ path: String, query: [URLQueryItem], body: Data?) async throws -> (Data, Int) {
        var url = try profile.origin().appending(path: "api/" + path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let auth = Data((profile.key + ":" + profile.secret).utf8).base64EncodedString()
        request.setValue("Basic " + auth, forHTTPHeaderField: "Authorization")
        guard !line.closed else { throw CancellationError() }
        let (data, response): (Data, URLResponse)
        if let timeout = Self.extendedTimeouts[Self.snakeCase(path)] {
            let config = session.configuration
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout + 20
            let patient = URLSession(configuration: config, delegate: trust, delegateQueue: nil)
            defer { patient.finishTasksAndInvalidate() }
            (data, response) = try await patient.data(for: request)
        } else {
            do { (data, response) = try await session.data(for: request) } catch let lost as URLError
                where lost.code == .networkConnectionLost && body == nil
            {
                // The firewall closed an idle connection. Reading again is safe. Changes are never repeated.
                guard !line.closed else { throw CancellationError() }
                (data, response) = try await session.data(for: request)
            }
        }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// History is persisted. Classify the appliance's error without copying raw HTML, logs or credentials.
    static func firewallError(_ data: Data, code: Int, path: String, write: Bool) -> Problem {
        let route = path.split(separator: "/").prefix(3).joined(separator: "/")
        let method = write ? "POST" : "GET"
        let summary = "HTTP \(code) for \(method) /api/\(route). "
        let response = data.count <= 65536 ? try? object(data) : nil
        let reason = ["errorMessage", "message", "error", "detail", "status"]
            .compactMap { response?[$0] as? String }.joined(separator: " ").lowercased()
        let hint: String
        if reason.contains("user-config-readonly") || reason.contains("deny config write") {
            var problem = Problem(summary + "OPNsense reports that the API account is read-only (System: Deny config write).")
            problem.readOnly = true
            return problem
        } else if reason.contains("denied for write access") || reason.contains("permission denied")
            || reason.contains("access denied") {
            hint = "OPNsense reported a permission error. Check the API account’s access and the firewall logs."
        } else if reason.contains("no space left") {
            hint = "OPNsense reported that storage is full."
        } else if reason.contains("read-only file system") {
            hint = "OPNsense reported a read-only filesystem."
        } else if reason.contains("validation") || response?["validations"] != nil {
            hint = "OPNsense reported a validation error. Check the field values and the firewall logs."
        } else if reason.contains("invalid utf") || reason.contains("invalid encoding") {
            hint = "OPNsense reported a text encoding error."
        } else if code == 500 && write && !route.contains("/search") {
            hint = "Check the OPNsense system logs and the API account’s privileges. “System: Deny config write” can cause this error even when reads work."
        } else {
            hint = "Check the OPNsense system logs at this time for the server error."
        }
        return Problem(summary + hint)
    }

    func request(_ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        // The services list is a read-only search which requires a POST body.
        if profile.readOnly && body != nil && path != SectionID.services.path {
            throw Problem("Read-only mode prevents changes to this firewall.")
        }
        if APICompatibilityCache.shared.version(for: profile.address)?.supported == false {
            throw Problem(OPNsenseVersion.unsupportedMessage)
        }
        let candidates = candidatePaths(for: path)
        let isRead = body == nil || path.contains("/search")
        let canFallback = isRead && candidates.count > 1
        var reportPath = candidates[0].path
        var reportCode = 0
        for (index, candidate) in candidates.enumerated() {
            if index > 0 && !canFallback { break }
            let (data, code) = try await send(candidate.path, query: query, body: body)
            if code == 200 {
                if data.isEmpty, let unavailable = Self.unavailableFeature(path) { throw unavailable }
                if candidates.count > 1 {
                    APICompatibilityCache.shared.record(candidate.style, for: profile.address, path: path)
                }
                return data
            }
            let serverError = (500...599).contains(code)
                && (candidate.path.hasPrefix("firewall/") || candidate.path.hasPrefix("unbound/"))
            if serverError || (!isRead && code >= 400) {
                let problem = Self.firewallError(data, code: code, path: candidate.path, write: !isRead)
                if serverError || problem.readOnly { throw problem }
            }
            if code == 401 { throw Problem("Check your API key and secret.") }
            if index == 0 {
                reportPath = candidate.path
                reportCode = code
            } else if reportCode == 404 && code == 403 {
                reportPath = candidate.path
                reportCode = code
            }
            if code != 403 && code != 404 { break }
        }
        switch reportCode {
        case 403: throw Self.accessDenied(for: reportPath, body: body, version: effectiveVersion)
        case 404: throw Self.unavailableFeature(path) ?? Problem("This endpoint is unavailable on this firewall.")
        default:
            let route = reportPath.split(separator: "/").prefix(3).joined(separator: "/")
            let method = body == nil ? "GET" : "POST"
            throw Problem("Unexpected HTTP response (\(reportCode)) for \(method) \(route).")
        }
    }
    // Detect actual endpoint availability. Point releases can add APIs within a release family.
    static func unavailableFeature(_ path: String) -> Problem? {
        let route = snakeCase(path)
        if route.hasPrefix("firewall/d_nat/") {
            return Problem("The port forwarding API is unavailable on this release. Use Firewall → NAT in the OPNsense console. mSense verified this API on 26.1.6 and 26.7.")
        }
        if route.hasPrefix("unbound/settings/") && route.contains("_dnsbl") {
            return Problem("This release did not return individual DNS blocklists. Manage them under Unbound DNS in the OPNsense console.")
        }
        return nil
    }

    static func parse(_ data: Data, _ section: SectionID) throws -> [Row] {
        let json = try JSONSerialization.jsonObject(with: data)
        let root = json as? Object
        let invalid = Problem("Unexpected response from /api/" + section.path)
        var rows: [Object]
        switch section {
        case .overview:
            guard let stats = root?["statistics"] as? [String: Object] else { throw invalid }
            rows = stats.sorted { $0.key < $1.key }.map { key, value in
                var row = value
                row["label"] = String(key.split(separator: "]").first ?? "").replacingOccurrences(of: "[", with: "")
                return row
            }
        case .interfaces:
            guard let list = root?["rows"] as? [Object] ?? json as? [Object] else { throw invalid }
            rows = list
        case .devices, .logs:
            guard let list = json as? [Object] else { throw invalid }
            rows = list
        case .system:
            guard let root else { throw invalid }
            rows = [root]
        default:
            guard root?["status"] as? String != "failed",
                let list = root?[section == .gateways ? "items" : "rows"] as? [Object]
            else { throw invalid }
            rows = list
        }
        return rows.map { JSONFields.row($0, section: section) }
    }
}
