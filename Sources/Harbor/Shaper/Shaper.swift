import Foundation

/// A speed in kbit/s.
enum Speed {
    static let range = 100...4_294_967
    static func text(_ rate: Int) -> String {
        rate < 1000 ? "\(rate) kbit/s" : (Double(rate) / 1000).formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) + " Mbit/s"
    }
    /// The number for a field that is measured in Mbit/s.
    static func field(_ rate: Int?) -> String {
        rate.map { (Double($0) / 1000).formatted(.number.precision(.fractionLength(0...3)).grouping(.never)) } ?? ""
    }
    /// Reads "20", "2,5" or "20 Mbit/s". Nothing or zero means no limit.
    static func parse(_ text: String) throws -> Int? {
        var plain = text.clean.lowercased()
        for unit in ["mbit/s", "mbps", "mbit", "mb/s"] where plain.hasSuffix(unit) {
            plain = String(plain.dropLast(unit.count)).clean
            break
        }
        if plain.isEmpty { return nil }
        guard plain.range(of: #"^[0-9]{1,7}([.,][0-9]{1,6})?$"#, options: .regularExpression) != nil,
            let value = Double(plain.replacingOccurrences(of: ",", with: "."))
        else { throw Problem("“\(text.clean)” isn’t a speed. Enter a number, such as 20.") }
        if value == 0 { return nil }
        let rate = Int((value * 1000).rounded())
        guard range.contains(rate) else { throw Problem("Enter a speed between 0.1 and 4294 Mbit/s.") }
        return rate
    }
}

/// How fast one device may go. On the firewall this is a pipe, which holds the speed, and a rule for each direction.
struct SpeedLimit: Identifiable, Equatable, Sendable {
    enum Side: String, CaseIterable, Sendable {
        case down = "download", up = "upload"
        /// Seen from the device's own network: a download leaves the firewall there, an upload enters it.
        var direction: String { self == .down ? "out" : "in" }
        var end: String { self == .down ? "destination" : "source" }
    }
    struct Half: Equatable, Sendable {
        var rule = ""
        var pipe = ""
        var rate = 0
        var enabled = true
        var interface = ""
        var sequence = 0
    }
    var address = ""
    var name = ""
    var halves: [Side: Half] = [:]
    var id: String { address }
    var down: Int? { halves[.down]?.rate }
    var up: Int? { halves[.up]?.rate }
    var enabled: Bool { halves.values.contains(where: \.enabled) }
    var interface: String { halves[.down]?.interface ?? halves[.up]?.interface ?? "" }
    var summary: String { Self.summary(down, up) }
    /// "↓ 20 Mbit/s"
    var short: String { [down.map { "↓ " + Speed.text($0) }, up.map { "↑ " + Speed.text($0) }].compactMap { $0 }.joined(separator: "  ") }
    static func summary(_ down: Int?, _ up: Int?) -> String {
        [down.map { Speed.text($0) + " download" }, up.map { Speed.text($0) + " upload" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The traffic shaper as far as mSense needs it. What was made in the console is only looked at.
struct ShaperState: Equatable, Sendable {
    struct Foreign: Equatable, Sendable {
        var name = ""
        var enabled = true
        var interface = ""
        var direction = ""
        var sequence = 0
        /// Addresses by end. A leading "!" on the list means everything else.
        var ends: [String: String] = [:]
        func covers(_ address: String, _ side: SpeedLimit.Side, on interface: String) -> Bool {
            guard enabled, self.interface == interface, direction.isEmpty || direction == side.direction else { return false }
            let text = ends[side.end] ?? "any"
            let turned = text.hasPrefix("!")
            let inside = text.drop { $0 == "!" }.description.csv.contains { entry in
                if entry == "any" { return true }
                guard let one = IPv4Network(entry), let other = IPv4Network(address) else { return false }
                return one.overlaps(other)
            }
            return inside != turned
        }
    }
    var limits: [SpeedLimit] = []
    var foreign: [Foreign] = []

    static let mark = "mSense: "
    static let demo = ShaperState(limits: [
        SpeedLimit(address: "192.168.30.23", name: "Living room TV", halves: [
            .down: .init(rule: Demo.uuid(301), pipe: Demo.uuid(302), rate: 25_000, interface: "opt2", sequence: 1)
        ])
    ])

    /// The first matching shaper rule decides, so a limit belongs in front of console rules for the same traffic.
    func sequence(_ address: String, _ side: SpeedLimit.Side, on interface: String) -> Int {
        let rivals = foreign.filter { $0.covers(address, side, on: interface) }.map(\.sequence)
        if let first = rivals.min(), first > 1 { return first - 1 }
        let last = (foreign.map(\.sequence) + limits.flatMap { $0.halves.values.map(\.sequence) }).max() ?? 0
        return rivals.isEmpty ? 1 : min(last + 1, 1_000_000)
    }
    /// A console rule that is asked before this limit, which then has no effect.
    func rival(of limit: SpeedLimit) -> Foreign? {
        for (side, half) in limit.halves {
            if let found = foreign.first(where: { $0.covers(limit.address, side, on: half.interface) && $0.sequence <= half.sequence }) { return found }
        }
        return nil
    }
}

struct ShaperClient: Sendable {
    let api: PolicyClient
    private static let root = "trafficshaper/settings/"

    func read() async throws -> ShaperState { try Self.parse(try await api.get(Self.root + "get")) }

    static func parse(_ answer: Object) throws -> ShaperState {
        guard let model = answer["ts"] as? Object, model["rules"] != nil, model["pipes"] != nil else {
            throw Problem("The firewall returned an unexpected traffic shaper answer.")
        }
        // PHP sends an empty list where there are no records.
        func records(_ group: String, _ item: String) -> [String: Object] {
            ((model[group] as? Object)?[item] as? Object ?? [:]).compactMapValues { $0 as? Object }
        }
        /// The value, or the chosen keys of a list of choices.
        func text(_ row: Object, _ key: String) -> String {
            guard let choices = row[key] as? Object else { return (JSONFields.text(row[key]) ?? "").clean }
            return choices.filter { !$0.key.isEmpty && ["1", "true"].contains(JSONFields.text(($0.value as? Object)?["selected"]) ?? "") }
                .keys.sorted().joined(separator: ",")
        }
        func rate(_ pipe: Object) -> Int {
            let value = Double(text(pipe, "bandwidth")) ?? 0
            let scale: [String: Double] = ["bit": 0.001, "Kbit": 1, "Mbit": 1000, "Gbit": 1_000_000]
            return Int(min(value * (scale[text(pipe, "bandwidthMetric")] ?? 1), 1e12).rounded())
        }
        let pipes = records("pipes", "pipe")
        let rules = records("rules", "rule")
        let queues = records("queues", "queue")
        let used = Dictionary(grouping: rules.values.map { text($0, "target") } + queues.values.map { text($0, "pipe") }, by: { $0 }).mapValues(\.count)

        var state = ShaperState()
        var found: [String: SpeedLimit] = [:]
        for (id, rule) in rules.sorted(by: { (Int(text($0.value, "sequence")) ?? 0, $0.key) < (Int(text($1.value, "sequence")) ?? 0, $1.key) }) {
            let target = text(rule, "target")
            let title = text(rule, "description")
            let sequence = Int(text(rule, "sequence")) ?? 0
            let on = text(rule, "enabled") == "1"
            let side = SpeedLimit.Side.allCases.first { $0.direction == text(rule, "direction") }
            // Only what looks exactly like something mSense made is offered for changes.
            if let side, let pipe = pipes[target], used[target] == 1, title.hasPrefix(mark), title.hasSuffix(" " + side.rawValue),
                text(pipe, "description") == title, text(pipe, "enabled") == "1", ["", "none"].contains(text(pipe, "mask")),
                text(rule, "interface2").isEmpty, text(rule, "proto") == "ip", text(rule, "iplen").isEmpty, text(rule, "dscp").isEmpty,
                ["src_port", "dst_port", side == .down ? "source" : "destination"].allSatisfy({ ["", "any"].contains(text(rule, $0)) }),
                text(rule, "source_not") != "1", text(rule, "destination_not") != "1",
                let address = IPv4Network(text(rule, side.end)), address.bits == 32
            {
                let key = IPv4Network.text(address.address)
                var limit = found[key] ?? SpeedLimit(address: key, name: String(title.dropFirst(mark.count).dropLast(side.rawValue.count + 1)))
                if limit.halves[side] == nil {
                    limit.halves[side] = .init(
                        rule: id, pipe: target, rate: rate(pipe), enabled: on, interface: text(rule, "interface"), sequence: sequence)
                    found[key] = limit
                    continue
                }
            }
            let live = pipes[target].map { text($0, "enabled") == "1" } ?? queues[target].map { text($0, "enabled") == "1" } ?? false
            func end(_ name: String) -> String { (text(rule, name + "_not") == "1" ? "!" : "") + (text(rule, name).isEmpty ? "any" : text(rule, name)) }
            state.foreign.append(.init(
                name: title.isEmpty ? "Untitled rule" : title, enabled: on && live, interface: text(rule, "interface"),
                direction: text(rule, "direction"), sequence: sequence, ends: ["source": end("source"), "destination": end("destination")]))
        }
        state.limits = found.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.address < $1.address : order == .orderedAscending
        }
        return state
    }

    private static let mark = ShaperState.mark
    /// The firewall writes descriptions into its own rule file, so only plain characters go in.
    static func plain(_ name: String, fallback: String) -> String {
        let text = name.folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "[’'\"]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^0-9A-Za-z ._()-]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression).clean
        return text.isEmpty ? fallback : String(text.prefix(60)).clean
    }
    private func save(_ path: String, _ container: String, _ fields: Row) async throws -> String {
        let answer = try await api.post(Self.root + path, [container: fields])
        guard PolicyClient.status(answer) == "saved" else { throw Problem("The firewall did not confirm this save.") }
        return answer["uuid"] as? String ?? ""
    }
    private func add(_ kind: String, _ fields: Row) async throws -> String {
        let id = try await save("add" + kind, kind.lowercased(), fields)
        guard UUID(uuidString: id) != nil else { throw Problem("No ID returned after save. Check the shaper in the console before retrying.") }
        return id
    }
    private func set(_ kind: String, _ id: String, _ fields: Row) async throws {
        guard UUID(uuidString: id) != nil else { throw Problem("No editable record ID.") }
        _ = try await save("set" + kind + "/" + id, kind.lowercased(), fields)
    }
    private func delete(_ kind: String, _ id: String) async throws {
        guard UUID(uuidString: id) != nil else { throw Problem("No editable record ID.") }
        guard PolicyClient.status(try await api.post(Self.root + "del" + kind + "/" + id)) == "deleted" else {
            throw Problem("Deletion was not confirmed.")
        }
    }
    /// Loads the saved settings into the running shaper.
    private func apply() async throws {
        do { try await api.checked("trafficshaper/service/reconfigure") } catch {
            throw Problem("The change was saved, but the firewall could not load it. " + error.localizedDescription)
        }
    }
    private static func bandwidth(_ rate: Int) -> Row {
        rate % 1000 == 0 ? ["bandwidth": String(rate / 1000), "bandwidthMetric": "Mbit"] : ["bandwidth": String(rate), "bandwidthMetric": "Kbit"]
    }
    typealias Undo = @Sendable () async throws -> Void
    /// All or nothing: what was saved is taken back when a later step fails, before anything is loaded.
    private func transaction(_ work: (inout [Undo]) async throws -> Void) async throws {
        var undo: [Undo] = []
        do { try await work(&undo) } catch {
            let reason = error.localizedDescription
            do { for step in undo.reversed() { try await step() } } catch {
                throw Problem(reason + " Part of the change is still saved. Check Firewall, Shaper in the OPNsense console.")
            }
            throw error
        }
    }
    private func fresh(_ address: String) async throws -> (ShaperState, SpeedLimit) {
        let state = try await read()
        // Saving to an ID that is gone would quietly create it again.
        guard let limit = state.limits.first(where: { $0.address == address }) else {
            throw Problem("This limit is no longer on the firewall. Refresh the page.")
        }
        return (state, limit)
    }

    func create(_ address: String, name: String, interface: String, rates: [SpeedLimit.Side: Int]) async throws {
        guard !rates.isEmpty, rates.values.allSatisfy(Speed.range.contains) else { throw Problem("Enter a download or an upload speed.") }
        let state = try await read()
        guard !state.limits.contains(where: { $0.address == address }) else { throw Problem("This device already has a speed limit.") }
        try await transaction { undo in
            for side in SpeedLimit.Side.allCases {
                guard let rate = rates[side] else { continue }
                try await half(side, rate, address: address, name: name, interface: interface, state: state, enabled: true, undo: &undo)
            }
        }
        try await apply()
        try await verify(address, rates, enabled: true)
    }
    func change(_ address: String, rates: [SpeedLimit.Side: Int]) async throws {
        guard !rates.isEmpty, rates.values.allSatisfy(Speed.range.contains) else { throw Problem("Enter a download or an upload speed.") }
        let (state, limit) = try await fresh(address)
        try await transaction { undo in
            for side in SpeedLimit.Side.allCases {
                switch (limit.halves[side], rates[side]) {
                case (let old?, let rate?):
                    guard old.rate != rate else { continue }
                    try await set("Pipe", old.pipe, Self.bandwidth(rate))
                    undo.append { try await set("Pipe", old.pipe, Self.bandwidth(old.rate)) }
                case (nil, let rate?):
                    try await half(
                        side, rate, address: address, name: limit.name, interface: limit.interface, state: state, enabled: limit.enabled, undo: &undo)
                default: break
                }
            }
        }
        // Removing comes last, as it can't be taken back.
        do { for (side, old) in limit.halves where rates[side] == nil { try await drop(old) } } catch {
            try? await apply()
            throw error
        }
        try await apply()
        try await verify(address, rates, enabled: limit.enabled)
    }
    func turn(_ address: String, on: Bool) async throws {
        let (_, limit) = try await fresh(address)
        try await transaction { undo in
            for half in limit.halves.values where half.enabled != on {
                try await set("Rule", half.rule, ["enabled": on ? "1" : "0"])
                undo.append { try await set("Rule", half.rule, ["enabled": on ? "0" : "1"]) }
            }
        }
        try await apply()
    }
    func remove(_ address: String) async throws {
        let (_, limit) = try await fresh(address)
        do { for half in limit.halves.values { try await drop(half) } } catch {
            try? await apply()
            throw error
        }
        try await apply()
        guard try await !read().limits.contains(where: { $0.address == address }) else { throw Problem("The limit is still there. Refresh before trying again.") }
    }

    private func half(
        _ side: SpeedLimit.Side, _ rate: Int, address: String, name: String, interface: String, state: ShaperState, enabled: Bool, undo: inout [Undo]
    ) async throws {
        let title = Self.mark + Self.plain(name, fallback: address) + " " + side.rawValue
        let pipe = try await add("Pipe", Self.bandwidth(rate).merging(["enabled": "1", "mask": "none", "description": title]) { $1 })
        undo.append { try await delete("Pipe", pipe) }
        let rule = try await add("Rule", [
            "enabled": enabled ? "1" : "0", "sequence": String(state.sequence(address, side, on: interface)), "interface": interface,
            "proto": "ip", "source": side == .up ? address : "any", "src_port": "any", "destination": side == .down ? address : "any",
            "dst_port": "any", "direction": side.direction, "target": pipe, "description": title,
        ])
        undo.append { try await delete("Rule", rule) }
    }
    /// The rule goes first. OPNsense keeps a pipe that is still in use.
    private func drop(_ half: SpeedLimit.Half) async throws {
        try await delete("Rule", half.rule)
        do { try await delete("Pipe", half.pipe) } catch {
            throw Problem("The limit is off, but its pipe could not be deleted. Remove it in the console under Firewall, Shaper. " + error.localizedDescription)
        }
    }
    private func verify(_ address: String, _ rates: [SpeedLimit.Side: Int], enabled: Bool) async throws {
        let now = try await read().limits.first { $0.address == address }
        guard let now, now.halves.mapValues(\.rate) == rates, now.enabled == enabled else {
            throw Problem("The limit could not be verified. Refresh before trying again.")
        }
    }
}

/// What the speed limit sheet is asked to do, by a person or by an AI.
struct LimitRequest: Identifiable, Codable, Sendable {
    enum Task: String, Codable, Sendable { case add = "New", edit = "Edit", pause = "Pause", resume = "Resume", remove = "Delete" }
    enum CodingKeys: CodingKey { case task, address, name, down, up, proposed }
    let id = UUID()
    var task = Task.add
    var address = ""
    var name = ""
    var down: Int?
    var up: Int?
    /// Set when an AI filled in the values. Holds its reason.
    var proposed: String?
    var headline: String { task.rawValue + " speed limit" }
    init(_ task: Task = .add, address: String = "", name: String = "", down: Int? = nil, up: Int? = nil) {
        (self.task, self.address, self.name, self.down, self.up) = (task, address, name, down, up)
    }
    init(_ task: Task, _ limit: SpeedLimit) { self.init(task, address: limit.address, name: limit.name, down: limit.down, up: limit.up) }
    var rates: [SpeedLimit.Side: Int] { [.down: down, .up: up].compactMapValues { $0 } }
}

extension Monitor {
    func readLimits() async {
        guard live else { return }
        let owner = profile
        let started = Date()
        do {
            let state = try await ShaperClient(api: PolicyClient(api: reader())).read()
            guard live, owner.login == profile.login, !stale(started) else { return }
            if shaper != state { shaper = state }
            if !shaperIssue.isEmpty { shaperIssue = "" }
        } catch {
            guard live, owner.login == profile.login, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            if error is AccessDenied { shaper = nil }
            shaperIssue = error.localizedDescription
        }
    }
    func limit(_ address: String) -> SpeedLimit? { shaper?.limits.first { $0.address == address } }
    /// Edits the limit of a device, or starts its first one.
    func limiting(_ address: String) -> LimitRequest {
        limit(address).map { LimitRequest(.edit, $0) } ?? LimitRequest(address: address, name: deviceName(address))
    }
    /// The name a device has on the network.
    func deviceName(_ address: String) -> String {
        for (section, key) in [(SectionID.devices, "ip"), (.leases, "address")] {
            if let name = (rows[section] ?? []).first(where: { $0[key] == address && !($0["hostname"] ?? "").isEmpty })?["hostname"] { return name }
        }
        return address
    }
    /// The interface a device is connected to. Its limit works there, whichever internet connection is used.
    func home(of address: String) throws -> Row {
        guard let device = IPv4Network(address), device.bits == 32, !address.contains("/"), device.address >> 24 != 127, device.address != 0 else {
            throw Problem("Enter the device’s IPv4 address, such as 192.168.1.50.")
        }
        let inside = (rows[.interfaces] ?? []).filter { !($0["identifier"] ?? "").isEmpty && $0["identifier"] != wan?["identifier"] }
        var best: (Row, IPv4Network)?
        for row in inside {
            for text in row.firstValue("addr4", "ipv4").csv {
                guard let own = IPv4Network(text) else { continue }
                guard own.address != device.address else { throw Problem("This is the firewall’s own address. Choose a device behind it.") }
                // Without a mask the usual home network size is the best guess.
                let network = own.bits == 32 && !text.contains("/") ? IPv4Network(text + "/24")! : own
                if network.overlaps(device), network.bits > best?.1.bits ?? -1 { best = (row, network) }
            }
        }
        guard let best else { throw Problem("\(address) isn’t in one of your networks, so mSense can’t limit it.") }
        guard best.1.bits > 30 || device.address != best.1.base && device.address != best.1.last else {
            throw Problem("\(address) stands for the whole network. Enter the address of one device.")
        }
        return best.0
    }
    /// A limit covers one IPv4 address. Devices with IPv6 can get around it.
    func hasIPv6(_ interface: String) -> Bool {
        (rows[.interfaces] ?? []).first { $0["identifier"] == interface }?.firstValue("addr6", "ipv6").csv
            .contains { $0.contains(":") && !$0.lowercased().hasPrefix("fe80") } ?? false
    }
    func run(_ request: LimitRequest) async throws {
        let name = request.name.clean.isEmpty ? deviceName(request.address) : request.name
        let summary = SpeedLimit.summary(request.down, request.up)
        let details = name + (summary.isEmpty ? "" : " · " + summary)
        // Asked before anything is written, also for the sample data.
        let interface = request.task == .add ? try home(of: request.address)["identifier"]! : ""
        let title =
            switch request.task {
            case .add: "Speed limit added"
            case .edit: "Speed limit changed"
            case .pause: "Speed limit paused"
            case .resume: "Speed limit resumed"
            case .remove: "Speed limit deleted"
            }
        try await change(title, details, ai: request.proposed != nil, reread: readLimits) {
            try simulate(request, name: name, interface: interface)
        } work: { api in
            let client = ShaperClient(api: api)
            switch request.task {
            case .add: try await client.create(request.address, name: name, interface: interface, rates: request.rates)
            case .edit: try await client.change(request.address, rates: request.rates)
            case .pause, .resume: try await client.turn(request.address, on: request.task == .resume)
            case .remove: try await client.remove(request.address)
            }
        }
        completed.insert(request.id)
    }
    private func simulate(_ request: LimitRequest, name: String, interface: String) throws {
        var state = shaper ?? ShaperState()
        let index = state.limits.firstIndex { $0.address == request.address }
        guard (index == nil) == (request.task == .add) else {
            throw Problem(index == nil ? "This limit is no longer there." : "This device already has a speed limit.")
        }
        if [.add, .edit].contains(request.task) && request.rates.isEmpty { throw Problem("Enter a download or an upload speed.") }
        switch request.task {
        case .add:
            state.limits.append(SpeedLimit(
                address: request.address, name: ShaperClient.plain(name, fallback: request.address),
                halves: request.rates.mapValues { .init(rate: $0, interface: interface, sequence: 1) }))
        case .edit:
            let old = state.limits[index!]
            state.limits[index!].halves = request.rates.mapValues { .init(rate: $0, enabled: old.enabled, interface: old.interface, sequence: 1) }
        case .pause, .resume:
            for side in state.limits[index!].halves.keys { state.limits[index!].halves[side]!.enabled = request.task == .resume }
        case .remove: state.limits.remove(at: index!)
        }
        shaper = state
    }
}
