import SwiftUI

struct Sample: Identifiable {
    let id: Date
    let incoming: Double
    let outgoing: Double
}

/// The latest reading of every section. Each section is watched on its own, so new traffic counters
/// don't redraw the rules, and a reading that brings nothing new redraws nothing.
@MainActor final class RowStore {
    @Observable final class Box {
        fileprivate(set) var value: [Row]?
        @ObservationIgnored fileprivate(set) var version = 0
        init(_ value: [Row]?) { self.value = value }
    }
    private let boxes: [SectionID: Box]
    init(_ rows: [SectionID: [Row]]) {
        boxes = Dictionary(uniqueKeysWithValues: SectionID.allCases.map { ($0, Box(rows[$0])) })
    }
    subscript(id: SectionID) -> [Row]? {
        get { boxes[id]!.value }
        set {
            let box = boxes[id]!
            guard box.value != newValue else { return }
            box.value = newValue
            box.version += 1
        }
    }
    /// Goes up with every change. Lets derived values be kept until their source changes.
    func version(_ id: SectionID) -> Int { boxes[id]!.version }
    func replace(_ rows: [SectionID: [Row]]) { for id in SectionID.allCases { self[id] = rows[id] } }
    var all: [SectionID: [Row]] { boxes.compactMapValues(\.value) }
    var isEmpty: Bool { boxes.values.allSatisfy { $0.value == nil } }
    var count: Int { boxes.values.filter { $0.value != nil }.count }
}

@MainActor @Observable final class Monitor {
    var profile = Profile()

    func enforceReadOnly() {
        guard live, !profile.readOnly else { return }
        profile.readOnly = true
        notice = "OPNsense denied configuration writes. Read-only mode is on for this connection."
        guard firewalls.contains(where: { $0.id == profile.id }) else { return }
        do { try keep(profile) } catch {
            notice += " Couldn’t save this setting to the Keychain. Enable it again when reconnecting."
        }
    }
    /// Every saved firewall, sorted by name. One of them is open.
    private(set) var firewalls: [Profile] = []
    @ObservationIgnored var keyring = Keyring()
    /// What was changed on the firewalls that are not open.
    @ObservationIgnored private var histories: [Profile.ID: [HistoryEntry]] = [:]
    var live = false
    var permissions = Permissions()
    @ObservationIgnored private var permissionTask: Task<Void, Never>?
    var previewMode = false
    @ObservationIgnored private let historyRoot: URL?
    @ObservationIgnored private var historyStore: ChangeHistoryStore?
    private(set) var historyIssue = ""

    init(historyRoot: URL? = nil) {
        self.historyRoot = historyRoot
        openHistory()
    }

    func openHistory() {
        history = []
        historyIssue = ""
        historyStore = nil
        guard let historyRoot else { return }
        let store = ChangeHistoryStore(address, in: historyRoot)
        do {
            history = try store.load()
            historyStore = store
        } catch {
            // Don't overwrite an unreadable file with a fresh history.
            historyIssue = "Couldn’t read saved history. New entries are temporary. " + error.localizedDescription
        }
    }

    @ObservationIgnored private var savedProfile: Profile?
    func tryDemo() {
        guard live, !busy, !writing else { return }
        if historyRoot == nil { histories[profile.id] = history }
        savedProfile = profile
        previewMode = true
        loadDemo()
    }
    func returnFromDemo() async {
        guard let p = savedProfile, previewMode, !busy, !writing else { return }
        previewMode = false
        savedProfile = nil
        enter(p)
        await settleIn()
    }
    /// A full reading is under way.
    var busy = false
    /// The user asked for a refresh and is waiting for it.
    var fetching = false
    var updated = Date()
    var issues: [SectionID: String] = [:]
    /// Why a section could not be read, also where the app itself stays quiet about it.
    @ObservationIgnored var unread: [SectionID: String] = [:]
    let rows = RowStore(Demo.rows)
    var legacyInventory: [Row]? { didSet { legacyVersion += 1 } }
    @ObservationIgnored private var legacyVersion = 0
    @ObservationIgnored private var kept: (rules: Int, legacy: Int, list: [Row])?
    // The live filter list is evaluation order, not an inventory. The migration
    // export includes saved legacy records missing from the active rule list.
    var inventory: [Row] {
        let feed = rows[.rules] ?? []
        guard let legacyInventory, !legacyInventory.isEmpty else { return feed }
        if let kept, kept.rules == rows.version(.rules), kept.legacy == legacyVersion { return kept.list }
        let active = Dictionary(grouping: feed.filter { $0.legacyIndex != nil }, by: { $0.legacyIndex! })
        let list = feed.filter { $0.origin != .legacy && $0.origin != .linked }
            + legacyInventory.enumerated().map { index, record in
                var item = record.merging(["legacy": "1", "harbor_export": "1"]) { _, value in value }
                if let match = active[index]?.first(where: { $0["description"] == record["description"] && $0["action"] == record["action"] }), item.isEnabled {
                    for key in ["associated-rule-id", "floating", "sort_order"] { item[key] = match[key] }
                }
                return item
            }
        kept = (rows.version(.rules), legacyVersion, list)
        return list
    }
    var customRules: [Row] { inventory.filter { $0.origin != .automatic } }
    func rules(for filter: String) -> [Row] {
        let active = filter == "All" || filter == "Automatic"
        let list = active ? rows[.rules] ?? [] : inventory
        guard !pageBlocked(.nat), !pageBlocked(.rules) else { return list }
        return ForwardLink.list(list, forwards: rows[.nat] ?? [], activeOnly: active)
    }
    var samples = Demo.samples()
    var selected = "igb0"
    var firmware = "26.1 · Demo"
    func usesTimer(for resource: Resource) -> Bool {
        if !live { return resource == .rule }
        return PolicyClient.usesTimer(
            resource: resource, version: firmware, apiVersion: profile.apiVersion,
            detected: APICompatibilityCache.shared.version(for: profile.address))
    }
    private(set) var history: [HistoryEntry] = []
    var writing = false { didSet { if oldValue && !writing { wrote = Date() } } }
    /// Readings that began before the last change are out of date.
    @ObservationIgnored private var wrote = Date.distantPast
    func stale(_ started: Date) -> Bool { writing || started <= wrote }
    var migrationPending = false
    var hasRecovery = false
    func syncMigrationStatus() {
        guard live else {migrationPending = false;hasRecovery = false;return}
        do {
            let record = try JournalStore(profile:profile).read()
            if hasRecovery != (record != nil) { hasRecovery = record != nil }
            let waiting = record != nil && record?.phase != .complete
            if migrationPending != waiting { migrationPending = waiting }
        } catch {migrationPending = true;hasRecovery = true}
    }
    var notice = ""
    var lastRead: [SectionID: Date] = [:]
    @ObservationIgnored var requested: SectionID = .overview
    /// Interfaces that report traffic.
    private(set) var carrying = 4
    @ObservationIgnored var trafficByInterface: [String: [Sample]] = [:]
    @ObservationIgnored private var previousByInterface: [String: (Date, Double, Double)] = [:]
    var managed: [Row] { (rows[.rules] ?? []).filter { $0.origin == .managed } }
    var address: String { live ? profile.address : "Demo firewall" }
    var applianceName: String {
        if live, let name = profile.name, !name.isEmpty { return name }
        return reportedName ?? (live ? profile.known : nil) ?? "OPNsense"
    }
    private var reportedName: String? { (rows[.system]?.first?.firstValue("name").clean).flatMap { $0.isEmpty ? nil : $0 } }
    var issuesByName: [SectionID] { SectionID.network.filter { issues[$0] != nil } }
    @ObservationIgnored private var names: (version: Int, names: [String: String], ends: [String: String]) = (-1, [:], [:])
    /// Interface names by identifier and device, and the names of the networks and addresses behind them.
    var faces: (names: [String: String], ends: [String: String]) {
        let list = rows[.interfaces] ?? []
        if names.version != rows.version(.interfaces) {
            var plain: [String: String] = [:]
            var ends: [String: String] = [:]
            for face in list {
                let id = face.firstValue("identifier")
                for key in [id, face.firstValue("device")] where !key.isEmpty && plain[key] == nil {
                    plain[key] = face.firstValue("description", "identifier", fallback: key)
                }
                guard !id.isEmpty else { continue }
                let name = face.firstValue("description", fallback: id)
                if ends[id] == nil { ends[id] = name + " network" }
                if ends[id + "ip"] == nil { ends[id + "ip"] = name + " address" }
            }
            names = (rows.version(.interfaces), plain, ends)
        }
        return (names.names, names.ends)
    }
    func displayInterface(_ raw: String) -> String {
        let known = faces.names
        return raw.csv.map { known[$0] ?? $0 }.joined(separator: ", ")
    }
    func selectInterface(_ value: String) {
        selected = value
        samples =
            live
            ? trafficByInterface[value] ?? [] : Demo.samples(interfaces.firstIndex(where: { $0["name"] == value }) ?? 0)
    }
    var error = ""
    var observed = ""
    @ObservationIgnored private var generation = UUID()
    var interfaces: [Row] {
        var seen = Set<String>()
        let counters = rows[.overview] ?? []
        let link = counters.filter { $0.firstValue("network").localizedCaseInsensitiveContains("link") }
        let preferred = (link + counters).filter { row in
            guard let name = row["name"], !seen.contains(name), Self.counters(row) != nil else { return false }
            seen.insert(name)
            return true
        }
        return preferred.sorted {
            $0.firstValue("label", "name").localizedStandardCompare($1.firstValue("label", "name")) == .orderedAscending
        }
    }
    static func counters(_ row: Row) -> (Double, Double)? {
        guard let a = Double(row.field("received-bytes", "ibytes", "bytes-in", "input-bytes")),
            let b = Double(row.field("sent-bytes", "obytes", "bytes-out", "output-bytes"))
        else { return nil }
        return (a, b)
    }
    func record(_ date: Date) {
        let list = interfaces
        if !list.contains(where: { $0["name"] == selected }) {
            selected = (list.first { $0["label"]?.uppercased() == "WAN" } ?? list.first)?["name"] ?? ""
        }
        for item in list {
            guard let name = item["name"], let (a, b) = Self.counters(item) else { continue }
            defer { previousByInterface[name] = (date, a, b) }
            guard let (time, x, y) = previousByInterface[name] else { continue }
            let dt = date.timeIntervalSince(time)
            guard dt > 0, dt < 90, a >= x, b >= y else {
                trafficByInterface[name] = []
                continue
            }
            var series = trafficByInterface[name] ?? []
            series.append(Sample(id: date, incoming: (a - x) * 8e-6 / dt, outgoing: (b - y) * 8e-6 / dt))
            series.removeAll { date.timeIntervalSince($0.id) > 600 }
            trafficByInterface[name] = series
        }
        samples = trafficByInterface[selected] ?? []
        if carrying != list.count { carrying = list.count }
    }
    func resetGraph() {
        previousByInterface = [:]
        trafficByInterface = [:]
        samples = []
    }
    func restore() async {
        do {
            let list = try keyring.read()
            sort(list)
            if let p = list.first {
                profile = p
                clearReadings()
                live = true
                openHistory()
                await refresh()
                startPermissions()
            }
        } catch { self.error = error.localizedDescription }
    }
    private func sort(_ list: [Profile]) {
        firewalls = list.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
    /// Saves one firewall as the open one, in place of an earlier entry if its address changed.
    private func keep(_ open: Profile, replacing old: Profile.ID? = nil) throws {
        let list = [open] + (try keyring.read()).filter { $0.id != open.id && $0.id != old }
        try keyring.write(list)
        sort(list)
    }
    /// A change or an update has to finish on the firewall it was started on.
    var canSwitch: Bool { !writing && !updating && !previewMode }
    /// The name for a menu, with the address when two have the same one.
    func label(_ item: Profile) -> String {
        firewalls.contains { $0.id != item.id && $0.title == item.title } ? item.title + " (\(item.id))" : item.title
    }
    /// Opens another saved firewall. Like at launch, it opens also when it can't be reached right now.
    func open(_ id: Profile.ID) async {
        guard canSwitch, live, id != profile.id, let next = firewalls.first(where: { $0.id == id }) else { return }
        do { try keep(next) } catch {
            self.error = error.localizedDescription
            return
        }
        enter(next)
        await settleIn()
    }
    /// Everything on screen belongs to one firewall, so all of it goes at once.
    private func enter(_ next: Profile) {
        if live && historyRoot == nil { histories[profile.id] = history }
        clearReadings()
        profile = next
        live = true
        openHistory()
        if historyRoot == nil { history = histories[next.id] ?? [] }
        notice = ""
        error = ""
        observed = ""
        syncMigrationStatus()
    }
    private func settleIn() async {
        let id = profile.id
        // A reading of the firewall before ends by itself, its connection is closed.
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
        if profile.id == id { await refresh() }
        if profile.id == id { startPermissions() }
    }
    func rename(_ id: Profile.ID, _ name: String) {
        let name = String(name.clean.prefix(60))
        change(id) { $0.name = name.isEmpty ? nil : name }
    }
    private func change(_ id: Profile.ID, _ edit: (inout Profile) -> Void) {
        do {
            var list = try keyring.read()
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            edit(&list[i])
            try keyring.write(list)
            sort(list)
            if live && profile.id == id { edit(&profile) }
        } catch { self.error = error.localizedDescription }
    }
    /// Remembers what the firewall calls itself.
    private func learn() {
        guard live, let found = reportedName, found != profile.known else { return }
        change(profile.id) { $0.known = found }
    }
    /// Forgets one firewall and what mSense kept about it. Another one opens if there is one.
    func forget(_ id: Profile.ID) async {
        guard canSwitch, let item = firewalls.first(where: { $0.id == id }) else { return }
        do {
            let list = try keyring.read().filter { $0.id != id }
            try keyring.write(list)
            sort(list)
            histories[id] = nil
            Shelf.clear(item.address)
            ChatStore(item.address).erase()
            defer {
                if let historyRoot {
                    do { try ChangeHistoryStore(item.address, in: historyRoot).erase() }
                    catch { self.error = "Couldn’t remove saved change history. " + error.localizedDescription }
                }
            }
            UserDefaults.standard.removeObject(forKey: Self.lastCheck(id))
            guard live, id == profile.id else { return }
            guard let next = list.first else { return loadDemo() }
            enter(next)
            histories[id] = nil
            await settleIn()
        } catch { self.error = error.localizedDescription }
    }
    private func loadDemo() {
        resetPermissions()
        generation = UUID()
        live = false
        syncMigrationStatus()
        profile = Profile()
        rows.replace(Demo.rows)
        legacyInventory = nil
        update = .demo
        run = nil
        updating = false
        updateIssue = ""
        vpn = .demo
        (vpnIssue, shaper, shaperIssue) = ("", .demo, "")
        carrying = 4
        resetGraph()
        samples = Demo.samples()
        selected = "igb0"
        firmware = "26.1 · Demo"
        openHistory()
        lastRead = [:]
        notice = ""
        issues = [:]
        unread = [:]
        error = ""
        observed = ""
    }
    /// Forgets everything read from the previous firewall.
    private func clearReadings() {
        resetPermissions()
        generation = UUID()
        dropLink()
        rows.replace([:])
        legacyInventory = nil
        lastRead = [:]
        issues = [:]
        unread = [:]
        firmware = ""
        update = nil
        run = nil
        updating = false
        updateIssue = ""
        vpn = nil
        (vpnIssue, shaper, shaperIssue) = ("", nil, "")
        selected = ""
        carrying = 0
        resetGraph()
    }

    // MARK: Reading

    /// One connection for all readings. Opening a secure connection costs far more than the reading itself.
    @ObservationIgnored private var link: API?
    func reader() -> API {
        if let link, link.profile.login == profile.login { return link }
        dropLink()
        let fresh = API(profile)
        link = fresh
        return fresh
    }
    private func dropLink() {
        link?.close()
        link = nil
    }
    @ObservationIgnored private var pending: [SectionID: Int] = [:]

    nonisolated static func load(
        _ sections: [SectionID] = SectionID.allCases, _ fetch: @escaping @Sendable (SectionID) async throws -> [Row]
    ) async -> [SectionID: Result<[Row], Error>] {
        await withTaskGroup(of: SectionResult.self) { group in
            for id in sections {
                group.addTask { [id] in
                    do { return SectionResult(section: id, value: .success(try await fetch(id))) } catch {
                        return SectionResult(section: id, value: .failure(error))
                    }
                }
            }
            var responses: [SectionID: Result<[Row], Error>] = [:]
            for await response in group { responses[response.section] = response.value }
            return responses
        }
    }

    /// Reads sections side by side and shows each one as soon as it arrives.
    /// Returns the problems, or nil when the answers no longer apply.
    private func pull(_ sections: [SectionID]) async -> [SectionID: String]? {
        let api = reader()
        let token = generation
        let started = Date()
        let inventory = sections.contains(.rules) && (requested == .rules || legacyInventory == nil)
        for id in sections { pending[id, default: 0] += 1 }
        defer { for id in sections { pending[id, default: 1] -= 1 } }
        var failures: [SectionID: String] = [:]
        await withTaskGroup(of: SectionResult.self) { group in
            for id in sections {
                group.addTask {
                    do {
                        if id == .rules && inventory {
                            async let saved = try? api.legacyRules()
                            let feed = try await api.fetch(id)
                            return SectionResult(section: id, value: .success(feed), legacy: await saved, inventory: true)
                        }
                        return SectionResult(section: id, value: .success(try await api.fetch(id)))
                    } catch { return SectionResult(section: id, value: .failure(error)) }
                }
            }
            for await result in group {
                guard token == generation, !writing, started > wrote, api.trust.observed.isEmpty else { continue }
                let id = result.section
                switch result.value {
                case .success(let records):
                    if let last = lastRead[id], last > started { continue }
                    permissions.record(id, error: nil)
                    if result.inventory && legacyInventory != result.legacy { legacyInventory = result.legacy }
                    rows[id] = records
                    lastRead[id] = started
                    unread[id] = nil
                    if issues[id] != nil { issues[id] = nil }
                    if id == .overview { record(started) }
                    if id == .system, let versions = records.first?["versions"],
                        let parsed = OPNsenseVersion(parsing: versions)
                    {
                        APICompatibilityCache.shared.setVersion(parsed, for: profile.address)
                    }
                case .failure(let problem):
                    permissions.record(id, error: problem)
                    if permissions.pages[id]?.blocked == true {
                        rows[id] = nil
                        lastRead[id] = nil
                        if id == .rules { legacyInventory = nil }
                    }
                    failures[id] = problem.localizedDescription
                    if !(problem is CancellationError) { unread[id] = failures[id] }
                    // Some releases lack individual blocklists. Only their own page has to say so.
                    if id == .blocklists && requested != id { continue }
                    if !(problem is CancellationError), issues[id] != failures[id] { issues[id] = failures[id] }
                }
            }
        }
        guard token == generation, !writing else { return nil }
        if !api.trust.observed.isEmpty {
            certificateChanged(api.trust.observed)
            dropLink()
            return nil
        }
        if failures.count < sections.count {
            updated = Date()
            if !error.isEmpty { error = "" }
            if !observed.isEmpty { observed = "" }
        }
        return failures
    }
    private func certificateChanged(_ fingerprint: String) {
        observed = fingerprint
        error = "Certificate untrusted or changed. Verify the SHA-256 fingerprint independently before trusting it."
    }
    /// `adding` keeps the open firewall in the list. Otherwise the draft takes its place.
    func refresh(connecting draft: Profile? = nil, adding: Bool = false, only: [SectionID]? = nil) async {
        guard !busy, !writing, !previewMode, live || draft != nil else { return }
        busy = true
        defer { busy = false }
        if let draft {
            await connect(draft, adding: adding)
            return
        }
        var sections =
            only
            ?? (SectionID.primary + (requested.hasAPI && !SectionID.primary.contains(requested) ? [requested] : []))
        if only == nil && requested == .rules && !pageBlocked(.nat) && !sections.contains(.nat) {
            sections.append(.nat)
        }
        if firmware.isEmpty { Task { await readUpdate() } }
        guard let failures = await pull(sections) else { return }
        if failures.count == sections.count && (only == nil || (sections.contains(.overview) && rows.isEmpty)) {
            let denied = sections.filter { failures[$0]?.hasPrefix("Access denied") == true }
            error = Self.connectionFailure(
                sections: sections, problems: failures, denied: denied,
                version: profile.apiVersion.hintVersion ?? APICompatibilityCache.shared.version(for: profile.address))
        }
        if only == nil {
            syncMigrationStatus()
            learn()
        }
    }
    nonisolated static func connectionFailure(
        sections: [SectionID], problems: [SectionID: String], denied: [SectionID], version: OPNsenseVersion? = nil
    ) -> String {
        if denied.count > 1 {
            let ordered = sections.filter { denied.contains($0) }
            var seen = Set<String>()
            let needed = ordered.compactMap { API.privilege(for: $0.path, version: version) }.filter {
                seen.insert($0).inserted
            }
            if !needed.isEmpty {
                return "Access denied. Add privileges under System → Access → Users: "
                    + needed.joined(separator: ", ") + "."
            }
        }
        return problems[.gateways] ?? problems.values.first ?? "Could not connect."
    }
    /// Reads from a new firewall first, and only replaces the current connection once that worked.
    private func connect(_ draft: Profile, adding: Bool) async {
        var draft = draft
        let token = generation
        let started = Date()
        error = ""
        observed = ""
        APICompatibilityCache.shared.reset(for: draft.address)
        let api = API(draft)
        defer { api.session.invalidateAndCancel() }
        async let legacy = try? api.legacyRules()
        let results = await Self.load(SectionID.primary) { try await api.fetch($0) }
        let saved = await legacy
        guard token == generation, !Task.isCancelled, !writing else { return }
        guard api.trust.observed.isEmpty else {
            certificateChanged(api.trust.observed)
            return
        }
        var problems: [SectionID: String] = [:]
        var denied: [SectionID] = []
        var data: [SectionID: [Row]] = [:]
        for (id, result) in results {
            switch result {
            case .success(let records): data[id] = records
            case .failure(let problem):
                problems[id] = problem.localizedDescription
                if problem is AccessDenied { denied.append(id) }
            }
        }
        // A limited key may have only a non-dashboard privilege (for example DNS).
        if data.isEmpty, !denied.isEmpty {
            for id in SectionID.network where !SectionID.primary.contains(id) {
                if let records = try? await api.fetch(id) {
                    data[id] = records
                    break
                }
                guard token == generation, !Task.isCancelled, !writing else { return }
            }
            guard token == generation, !Task.isCancelled, !writing, api.trust.observed.isEmpty else { return }
        }
        guard !data.isEmpty else {
            error = Self.connectionFailure(
                sections: SectionID.primary, problems: problems, denied: denied, version: api.effectiveVersion)
            return
        }
        var detected = data[.system]?.first?["versions"].flatMap(OPNsenseVersion.init(parsing:))
        if detected == nil {
            detected = (try? await api.firmware()).flatMap(OPNsenseVersion.init(parsing:))
            guard token == generation, !Task.isCancelled, !writing else { return }
        }
        if detected?.supported == false {
            error = OPNsenseVersion.unsupportedMessage
            return
        }
        let old = live && !adding && profile.id != draft.id ? profile : nil
        // A new login for a firewall that is known keeps its name.
        if let same = firewalls.first(where: { $0.id == draft.id }) { (draft.name, draft.known) = (same.name, same.known) } else {
            (draft.name, draft.known) = (nil, nil)
        }
        do { try keep(draft, replacing: old?.id) } catch {
            self.error = error.localizedDescription
            return
        }
        if let old { Shelf.clear(old.address) }
        enter(draft)
        rows.replace(data)
        legacyInventory = saved
        for id in data.keys { lastRead[id] = started }
        if let detected { APICompatibilityCache.shared.setVersion(detected, for: draft.address) }
        issues = problems
        unread = problems
        live = true
        updated = Date()
        record(started)
        for (id, result) in results {
            if case .failure(let problem) = result { permissions.record(id, error: problem) }
            else { permissions.record(id, error: nil) }
        }
        learn()
        Task { await readUpdate() }
        startPermissions()
    }
    /// Adds the firewalls of a paired Mac. Those that are here already stay as they are.
    /// They are kept also when they can't be reached right now, as the pairing code works only once.
    /// Returns the new ones, and what went wrong with the open one.
    func adopt(_ list: [Profile]) async -> (added: [Profile], issue: String?) {
        if previewMode { await returnFromDemo() }
        while busy { try? await Task.sleep(for: .milliseconds(80)) }
        do {
            var all = try keyring.read()
            var added: [Profile] = []
            for item in list where !all.contains(where: { $0.id == item.id }) {
                all.append(item)
                added.append(item)
            }
            // The login that works on the Mac helps out where the one here doesn't.
            if live, !error.isEmpty, var better = list.first(where: { $0.id == profile.id }),
                better.key != profile.key || better.secret != profile.secret || better.pin != profile.pin {
                // Pairing may repair a login, but must not lift a local read-only restriction.
                better.readOnly = profile.readOnly || better.readOnly
                better.apiVersion = profile.apiVersion
                await refresh(connecting: better)
                if profile.login == better.login { all = [profile] + all.filter { $0.id != profile.id } }
            }
            if !added.isEmpty { try keyring.write(all) }
            sort(all)
            if !live { await restore() }
            return (added, error.isEmpty ? nil : error)
        } catch { return ([], error.localizedDescription) }
    }

    private func resetPermissions() {
        permissionTask?.cancel()
        permissionTask = nil
        permissions = Permissions()
    }

    func startPermissions(manual: Bool = false) {
        guard live, !previewMode, observed.isEmpty, !writing, !permissions.running else { return }
        let token = generation
        let account = profile
        permissions.running = true
        permissionTask = Task { [weak self] in
            guard let self, self.generation == token, !Task.isCancelled else { return }
            defer { if self.generation == token { self.permissions.running = false } }
            let client = PolicyClient(api: self.reader())
            for resource in Resource.allCases {
                guard let check = try? await APICheck.read(resource, from: client),
                      self.generation == token, self.profile.login == account.login, !Task.isCancelled else { return }
                self.permissions.record(check)
            }
            // Reuse regular list reads and provider fallbacks. Limit concurrency on small appliances.
            let sections = SectionID.network.filter { manual || self.permissions.pages[$0] == nil }
            for index in stride(from: 0, to: sections.count, by: 2) {
                guard self.generation == token, self.profile.login == account.login, !Task.isCancelled, !self.writing else { return }
                guard await self.pull(Array(sections.dropFirst(index).prefix(2))) != nil else { return }
            }
            guard self.generation == token, self.profile.login == account.login, !self.writing, !Task.isCancelled else { return }
            await self.readVPN()
            guard self.generation == token, !Task.isCancelled else { return }
            if manual { await self.readUpdate() }
            guard self.generation == token, !Task.isCancelled else { return }
            self.permissions.checked = Date()
        }
    }

    /// A refresh the user asked for.
    func reload() async {
        guard !fetching else { return }
        fetching = true
        defer { fetching = false }
        while busy && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(80)) }
        await refresh()
        if requested == .limits { await readLimits() }
    }
    /// Opens a page without waiting for a full reading that may be under way.
    func ensureLoaded(_ section: SectionID) async {
        requested = section
        // The device pages offer a limit, so they need to know which ones exist.
        if [.limits, .devices, .leases].contains(section), live, !previewMode, !writing { Task { await readLimits() } }
        guard section.hasAPI, live, !previewMode, !writing else { return }
        if section == .tunnels {
            Task { await readVPN() }
            if rows[.outbound] == nil { Task { _ = await pull([.outbound]) } }
        }
        guard pending[section, default: 0] == 0 || section == .rules,
            section == .rules || (lastRead[section].map({ Date().timeIntervalSince($0) > 5 }) ?? true)
        else { return }
        let needsForwards = section == .rules && !pageBlocked(.nat) && pending[.nat, default: 0] == 0
            && (lastRead[.nat].map { Date().timeIntervalSince($0) > 5 } ?? true)
        _ = await pull(needsForwards ? [.rules, .nat] : [section])
    }
    /// Reads pages the assistant needs that were not opened lately.
    func gather(_ sections: [SectionID]) async {
        guard live, !previewMode, !writing else { return }
        if firmware.isEmpty { await readUpdate() }
        if vpn == nil { await readVPN() }
        await readLimits()
        // Refresh editable policy records for each question, even after a recent read.
        let policy = Set(Resource.allCases.map(\.section))
        let missing = sections.filter { id in
            policy.contains(id) || (lastRead[id].map { Date().timeIntervalSince($0) > 60 } ?? true)
        }
        if !missing.isEmpty { _ = await pull(missing) }
    }
    /// Traffic of the last seven days, if the firewall records it.
    func usage() async throws -> Usage {
        live ? try await reader().usage() : .demo
    }
    func tick(_ index: Int) async {
        guard live, !updating else { return }
        if index.isMultiple(of: 6) {
            await refresh()
            await checkDaily()
            return
        }
        var ids: [SectionID] = [.overview]
        if requested == .logs { ids.append(.logs) }
        if index.isMultiple(of: 3) {
            ids.append(.gateways)
            if requested.hasAPI && !ids.contains(requested) { ids.append(requested) }
            if requested == .tunnels { Task { await readVPN() } }
            if requested == .limits { Task { await readLimits() } }
        }
        await refresh(only: ids)
    }

    // MARK: Firmware and VPN

    var update: FirmwareInfo? = .demo
    /// The firewall is installing an update, so readings are expected to fail.
    var updating = false
    var run: FirmwareRun?
    var checking = false
    var updateIssue = ""
    var vpn: VPNState? = .demo
    var vpnIssue = ""
    var shaper: ShaperState? = .demo
    var shaperIssue = ""
    /// Changes that were applied and kept, by the request that opened them.
    var completed: Set<UUID> = []
    func report(_ title: String, _ details: String, ok: Bool = true, ai: Bool = false, stage: String = "") {
        logHistory(HistoryEntry(title: title, details: details, success: ok, ai: ai, stage: stage))
        notice = title
    }

    // Failures already appear in the editor or chat. Keep them without replacing the current notice.
    func logFailure(_ title: String, stage: String, reason: String, ai: Bool, unconfirmed: Bool = false) {
        logHistory(HistoryEntry(
            title: title, details: reason, success: false, ai: ai, stage: stage, unconfirmed: unconfirmed))
    }

    private func logHistory(_ entry: HistoryEntry) {
        history.insert(entry, at: 0)
        history = Array(history.prefix(ChangeHistoryStore.limit))
        guard let historyStore else { return }
        do {
            try historyStore.save(history)
            historyIssue = ""
        } catch {
            historyIssue = "Couldn’t save change history. " + error.localizedDescription
        }
    }

    /// A saved suggestion may refer to a rule that was renamed since the chat.
    func protectedLANRule(for request: EditRequest) -> DefaultLANRule? {
        guard request.resource == .rule, !request.intent.creating else { return nil }
        if let rule = request.row.defaultLANRule { return rule }
        guard let id = request.row["uuid"] else { return nil }
        return rows[.rules]?.first { $0["uuid"] == id }?.defaultLANRule
    }

    func prepare(_ request: EditRequest) async throws -> Change {
        guard request.proposed != nil else { return try await blank(request) }
        var stage = "Load editor"
        do {
            if let rule = protectedLANRule(for: request) { throw Problem(rule.aiRefusal) }
            let change = try await blank(request)
            stage = "Fill suggested fields"
            let prepared = request.intent.direct ? change : try change.filled(with: request.seed)
            let issues = prepared.errors()
            if !issues.isEmpty && !Task.isCancelled {
                logFailure(request.operation, stage: "Validate suggestion", reason: issues.joined(separator: "\n"), ai: true)
            }
            return prepared
        } catch {
            if !Task.isCancelled && !(error is CancellationError) {
                logFailure(request.operation, stage: stage, reason: error.localizedDescription, ai: true)
            }
            throw error
        }
    }
    private func blank(_ request: EditRequest) async throws -> Change {
        if let reason = editRestriction(request.resource) { throw Problem(reason) }
        if !live {
            let schema = Demo.schema(request.resource, rows: rows.all)
            try PolicyClient.checkSeed(request, schema)
            var original = schema.values
            if request.intent != .add {
                for (k, v) in request.row where schema.values[k] != nil { original[k] = v }
            }
            return try PolicyClient.makeChange(request, schema: schema, original: original)
        }
        // The version decides whether a change can be undone on a timer.
        if firmware.isEmpty { await readUpdate() }
        return try await PolicyClient(api: reader()).prepare(request)
    }

    func simulate(_ change: Change) {
        let section = change.resource.section
        var current = rows[section] ?? []
        if change.intent.creating {
            var new = change.fields
            new["uuid"] = UUID().uuidString
            if change.resource == .blocklist { new["%type"] = change.schema.label("type", new["type"] ?? "") }
            current.append(new)
        } else if let index = current.firstIndex(where: { $0["uuid"] == change.uuid }) {
            if change.intent == .remove {
                current.remove(at: index)
            } else {
                current[index].merge(change.payload) { _, replacement in replacement }
            }
        }
        if section == .rules {
            current.sort { (Int($0["sequence"] ?? "") ?? Int.max) < (Int($1["sequence"] ?? "") ?? Int.max) }
        }
        rows[section] = current
    }
}

struct HistoryEntry: Identifiable, Codable {
    private(set) var id = UUID()
    private(set) var date = Date()
    let title: String
    let details: String
    let success: Bool
    var ai = false
    var stage = ""
    var unconfirmed = false

    var status: String { unconfirmed ? "Unconfirmed" : success ? "Succeeded" : "Failed" }
    var diagnostic: String {
        [date.formatted(date: .numeric, time: .standard), (ai ? "AI · " : "") + title, status, stage, details]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

extension EditRequest {
    var operation: String { intent.rawValue + " " + resource.rawValue }
}

private struct SectionResult: Sendable {
    let section: SectionID
    let value: Result<[Row], Error>
    var legacy: [Row]? = nil
    var inventory = false
}
