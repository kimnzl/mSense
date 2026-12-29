import Foundation

/// Only these operations are offered in the native editor. All paths are built from
/// fixed resource names plus validated IDs, never from a row's display text.
struct PolicyClient: Sendable {
    typealias Transport = @Sendable (_ path: String, _ post: Data?) async throws -> Data
    let send: Transport
    let filterStats: @Sendable () async throws -> Data
    init(send: @escaping Transport) {
        self.send = send
        self.filterStats = {try await send("firewall/filter/searchRule?show_all=1",nil)}
    }
    init(api: API) {
        filterStats = {
            try await api.request("firewall/filter/searchRule",query:[
                .init(name:"rowCount",value:"-1"),.init(name:"show_all",value:"1")
            ])
        }
        send = { path, body in
            let query: [URLQueryItem] =
                body == nil && path.contains("/search") ? [.init(name: "rowCount", value: "-1")] : []
            return try await api.request(path, query: query, body: body)
        }
    }

    func get(_ path: String) async throws -> Object { try API.object(await send(path, nil)) }
    func post(_ path: String, _ body: Object = [:]) async throws -> Object {
        let data = try JSONSerialization.data(withJSONObject: body)
        let response = try API.object(await send(path, data))
        if let validations = response["validations"] as? Object, !validations.isEmpty {
            let lines = validations.keys.sorted().map { key in
                FormSchema.title(String(key.split(separator: ".").last ?? "Field")) + " — "
                    + (JSONFields.text(validations[key]) ?? "Invalid value")
            }
            throw ValidationFailure(message: lines.joined(separator: "\n"))
        }
        let status = Self.status(response)
        if ["failed", "error", "not found", "forbidden"].contains(status) {
            throw Problem(
                response["message"] as? String
                    ?? "OPNsense returned “\(status)” for \(path.split(separator:"/").prefix(3).joined(separator:"/"))."
            )
        }
        return response
    }
    static func status(_ object: Object) -> String {
        (JSONFields.text(object["status"]) ?? JSONFields.text(object["result"]) ?? "").clean.lowercased()
    }
    func checked(_ path: String, allowEmptyStatus: Bool = false) async throws {
        let response = try await post(path)
        let value = Self.status(response)
        if allowEmptyStatus && (response["status"] as? String)?.clean == "" { return }
        guard ["ok", "success", "saved", "done"].contains(value) else {
            throw Problem(
                "OPNsense did not confirm \(path.split(separator:"/").prefix(3).joined(separator:"/")). Check the console before retrying."
            )
        }
    }
    func read(_ kind: Resource, uuid: String? = nil) async throws -> FormSchema {
        if let uuid, UUID(uuidString: uuid) == nil { throw Problem("No editable record ID.") }
        let path = kind.root + "/get" + kind.noun + (uuid.map { "/" + $0 } ?? "")
        return try FormSchema(await get(path), resource: kind)
    }

    func prepare(_ request: EditRequest) async throws -> Change {
        let kind = request.resource
        let intent = request.intent
        if intent != .add && !kind.editable(request.row) {
            throw Problem("This record is managed by OPNsense. Open the original editor in Console.")
        }
        let id = intent == .add ? nil : request.row["uuid"]
        let existing = try await read(kind, uuid: id)
        if kind == .forward, request.intent.requestedEnabled != nil, request.row["pass"] == "rule",
            existing.values["pass"] != "rule" {
            throw Problem("The linked firewall rule changed. Refresh Port Forwards before trying again.")
        }
        var schema = existing
        if intent == .duplicate { schema = try await read(kind) }
        if kind == .rule && !intent.direct {
            async let networks = try? get("firewall/filter/listNetworkSelectOptions")
            async let ports = try? get("firewall/filter/listPortSelectOptions")
            schema.networks = FormSchema.menu(await networks ?? [:], groups: ["networks", "aliases"])
            schema.ports = FormSchema.menu(await ports ?? [:], groups: ["aliases", "ports"])
        }
        try Self.checkSeed(request, schema)
        return try Self.makeChange(request, schema: schema, original: existing.values)
    }

    /// For rules mSense proposes itself: every choice must exist, or nothing is proposed.
    static func checkSeed(_ request: EditRequest, _ schema: FormSchema) throws {
        guard request.exact else { return }
        for key in ["interface", "action", "protocol", "ipprotocol", "direction", "source_net", "destination_net", "target"] {
            guard let seed = request.seed[key], schema.options[key] != nil, schema.key(key, matching: seed) == nil else { continue }
            throw Problem("OPNsense doesn’t offer “\(seed)” for \(FormSchema.title(key).lowercased()) yet. Refresh and try again, or add this rule in the console.")
        }
    }
    static func makeChange(_ request: EditRequest, schema: FormSchema, original: Row) throws -> Change {
        let kind = request.resource
        let intent = request.intent
        if kind == .forward, request.seed.keys.contains(where: { ["source.address", "destination.address"].contains($0) }) {
            throw Problem("Use the source or destination network field for a port forward address.")
        }
        var fields = original
        if intent.creating {
            fields[kind.enabledKey] = kind == .forward ? "1" : "0"
            if intent == .duplicate {
                fields["sequence"] = schema.values["sequence"]
                if kind == .rule { fields["description"] = original.ruleTitle + " copy" }
                if kind == .alias { fields["name"] = original.firstValue("name") + "_copy" }
            } else if kind == .rule {
                // Avoid a default pass-any rule even when the server defaults are permissive.
                fields["action"] = schema.key("action", matching: "block") ?? "block"
                if let lan = schema.key("interface", matching: "lan") { fields["interface"] = lan }
            }
            for (key, seed) in request.seed where schema.values[key] != nil {
                if let value = schema.key(key, matching: seed) {
                    fields[key] = value
                } else if schema.options[key] == nil {
                    fields[key] = seed
                }
            }
        }
        if intent == .disable || intent == .enable {
            let on = intent == .enable
            fields[kind.enabledKey] = (kind == .forward ? !on : on) ? "1" : "0"
        }
        if intent == .log { fields["log"] = original.flag("log") ? "0" : "1" }
        let change = Change(
            resource: kind, intent: intent, uuid: intent.creating ? nil : request.row["uuid"], schema: schema,
            original: original, fields: fields, listedLANRule: request.row.defaultLANRule)
        // A saved AI suggestion can predate a rename on the firewall.
        if request.proposed != nil, let rule = change.protectedLANRule { throw Problem(rule.aiRefusal) }
        try checkState(change, current: original)
        if intent.requestedEnabled != nil && request.row.isEnabled != original.isEnabled {
            throw Problem("The enabled state changed. Refresh before changing it again.")
        }
        return change
    }

    private static func checkState(_ change: Change, current: Row) throws {
        if let enabled = change.intent.requestedEnabled, current.isEnabled == enabled {
            let state = enabled ? "enabled" : "disabled"
            throw Problem("“\(change.resource.title(current))” is already \(state) in the saved configuration. No change was sent.")
        }
    }

    static func usesTimer(
        resource: Resource, version: String, apiVersion: APIVersion = .automatic, detected: OPNsenseVersion? = nil
    ) -> Bool {
        guard resource == .rule else { return false }
        if let explicit = apiVersion.supportsSavepoint { return explicit }
        return (OPNsenseVersion(parsing: version) ?? detected)?.supportsSavepoint ?? false
    }

    static func validRevision(_ revision: String) -> Bool {
        let pieces = revision.components(separatedBy: ".")
        return pieces.count <= 2 && (1...20).contains(pieces[0].utf8.count) && pieces.allSatisfy(\.numeric)
            && (pieces.count == 1 || pieces[1].utf8.count <= 10)
    }
    func checkpoint(minimumRetention:Int = 2) async throws -> String {
        let answer = try await post("firewall/filter/savepoint")
        guard Self.status(answer) == "ok", let id = JSONFields.text(answer["revision"]), Self.validRevision(id),
            let retention = Int(JSONFields.text(answer["retention"]) ?? ""), retention >= minimumRetention
        else {
            throw Problem(
                "Cannot establish a rollback point. Check configuration history retention and permissions. No rule was written."
            )
        }
        // On 26.1 the savepoint response may be rounded to a hundredth.
        // Rollback looks up config-<filename timestamp>.xml exactly.
        let current = try await HistoryRevision.latest(self)
        guard current.time == id else {
            throw Problem("The new savepoint does not match the latest backup. No rule was written.")
        }
        return current.rollbackID
    }
    func keep(_ id: String) async throws {
        guard Self.validRevision(id) else { throw Problem("Invalid revision.") }
        try await checked("firewall/filter/cancelRollback/" + id, allowEmptyStatus: true)
    }
    func revert(_ id: String) async throws {
        guard Self.validRevision(id) else { throw Problem("Invalid revision.") }
        try await checked("firewall/filter/revert/" + id)
    }
    static func nested(_ fields: Row) -> Object {
        var result: Object = [:]
        for (name, value) in fields {
            let pair = name.split(separator: ".", maxSplits: 1).map(String.init)
            if pair.count == 2 {
                var sub = result[pair[0]] as? Row ?? [:]
                sub[pair[1]] = value
                result[pair[0]] = sub
            } else {
                result[name] = value
            }
        }
        return result
    }

    private func write(_ change: Change) async throws -> String {
        let kind = change.resource
        let id = change.uuid ?? ""
        let path = kind.root + "/"
        let response: Object
        if change.intent == .remove {
            response = try await post(path + "del" + kind.noun + "/" + id)
            guard Self.status(response) == "deleted" else { throw Problem("Deletion was not confirmed.") }
        } else if [.rule, .forward, .outbound].contains(kind), change.payload.count == 1,
            let value = change.payload[kind.enabledKey], ["0", "1"].contains(value), !change.intent.creating
        {
            // Destination NAT takes a disabled flag. Filter rules take an enabled flag.
            let enabled = value == (kind == .forward ? "0" : "1")
            response = try await post(path + "toggleRule/" + id + "/" + value)
            guard Self.status(response) == (enabled ? "enabled" : "disabled") else {
                throw Problem("Rule state change was not confirmed.")
            }
        } else {
            let endpoint = change.intent.creating ? "add" + kind.noun : "set" + kind.noun + "/" + id
            response = try await post(path + endpoint, [kind.container: Self.nested(change.payload)])
            guard Self.status(response) == "saved" else { throw Problem("The firewall did not confirm this save.") }
            if change.intent.creating {
                guard let returned = response["uuid"] as? String, UUID(uuidString: returned) != nil else {
                    throw Problem("No ID returned after save. Check the list before retrying.")
                }
                return returned
            }
        }
        return id
    }

    private func confirmAbsent(_ change: Change, id: String) async throws {
        guard UUID(uuidString: id) != nil else { throw Problem("Could not identify the saved rule.") }
        let data = try await send(change.resource.section.path, nil)
        let raw = try API.object(data)
        let rows = try API.parse(data, change.resource.section)
        if let total = Int(JSONFields.text(raw["total"]) ?? ""), total > rows.count {
            throw Problem("OPNsense returned a partial list. Check the record in Console.")
        }
        guard !rows.contains(where: { $0["uuid"]?.lowercased() == id.lowercased() }) else {
            throw Problem("The record is still present.")
        }
    }

    func verifyRestoration(_ change: Change, id: String) async throws {
        if change.intent.creating { return try await confirmAbsent(change, id: id) }
        let saved = try await read(change.resource, uuid: change.uuid).values
        guard saved == change.original else {
            throw Problem("The saved settings differ from the original. Check the rule in Console.")
        }
    }
    func verify(_ change: Change, id: String) async throws {
        if change.intent == .remove {
            return try await confirmAbsent(change, id: id)
        }
        let current = try await read(change.resource, uuid: id).values
        let keys =
            change.intent.creating
            ? change.payload.filter { key, value in
                value != change.schema.values[key]
                    || [
                        "enabled", "disabled", "action", "interface", "description", "name", "source_net",
                        "destination_net", "protocol", "destination_port",
                    ].contains(key)
            } : change.payload
        let differences = differingKeys(change, expected: keys, current: current)
        guard differences.isEmpty else {
            throw Problem(
                "Saved values differ for " + differences.sorted().map { FormSchema.title($0) }.joined(separator: ", ") + ".")
        }
    }

    private func differingKeys(_ change: Change, expected keys: Row, current: Row) -> [String] {
        keys.keys.filter { key in
            let desired = keys[key] ?? ""
            let actual = current[key] ?? ""
            if change.schema.many.contains(key) { return actual.csv.sorted() != desired.csv.sorted() }
            return actual != desired
        }
    }

    /// A lost reply can follow a committed write. Only inspect the saved configuration.
    private func inspectFailedSave(_ change: Change) async -> String {
        let kind = change.resource
        guard [.rule, .forward, .outbound].contains(kind) else { return "" }
        let suffix = " mSense didn’t send Apply."
        guard let id = change.uuid else {
            return " Check for a newly saved \(kind.rawValue) before creating another." + suffix
        }
        if change.intent == .remove {
            do {
                try await confirmAbsent(change, id: id)
                return " The record is absent from the saved list." + suffix
            } catch {
                return " Couldn’t confirm deletion. " + error.localizedDescription + suffix
            }
        }
        let fields = change.displayKeys.map { FormSchema.title($0, in: kind) }.joined(separator: ", ")
        let prefix = " Fields sent: " + fields + ". "
        guard let current = try? await read(kind, uuid: id).values else {
            return prefix + "Couldn’t read the saved record." + suffix
        }
        if change.payload.count == 1, change.payload[kind.enabledKey] != nil {
            let state = current.isEnabled ? "enabled" : "disabled"
            return prefix + "The saved \(kind.rawValue) is now \(state)." + suffix
        }
        if current == change.original { return prefix + "The saved record is unchanged." + suffix }
        let differences = differingKeys(change, expected: change.payload, current: current)
        if differences.isEmpty { return prefix + "The saved values match the proposal." + suffix }
        let labels = differences.sorted().map { FormSchema.title($0, in: kind) }.joined(separator: ", ")
        return prefix + "The saved record changed. Values differ for " + labels + "." + suffix
    }

    /// Server transaction. No mutation is retried and no fallback silently drops a savepoint.
    func commit(_ change: Change, timed: Bool, lockoutConfirmed: Bool = false,
                pairConfirmed: Bool = false) async throws -> Receipt {
        if let warning = change.linkedWarning, !pairConfirmed { throw Problem(warning) }
        if let rule = change.protectedLANRule, !lockoutConfirmed { throw Problem(rule.warning) }
        if let issue = change.errors().first { throw Problem(issue) }
        if let id = change.uuid {
            let latest = try await read(change.resource, uuid: id)
            try Self.checkState(change, current: latest.values)
            guard latest.values == change.original else {
                throw Problem(
                    "This record changed while you were editing. Close the editor and reload before applying.")
            }
        }
        let revision = timed ? try await checkpoint() : nil
        let savedID: String
        do { savedID = try await write(change) } catch let validation as ValidationFailure { throw validation } catch {
            // Never automatically restore an entire model on validation or network errors.
            let message = error.localizedDescription + (await inspectFailedSave(change))
            throw CommitFailure(message: message, revision: revision, started: nil, permissionFailure: error)
        }
        let now = Date()
        // D-NAT can acknowledge a save while dropping a restriction. Check the staged
        // endpoints before reloading the filter, including unchanged fields on edits.
        if change.resource == .forward && change.intent != .remove {
            do {
                let saved = try await read(.forward, uuid: savedID).values
                let keys = ["interface", "ipprotocol", "protocol", "source.network", "source.port", "source.not",
                            "destination.network", "destination.port", "destination.not", "target", "local-port",
                            "pass", "nordr", "disabled"]
                let expected = change.fields.filter { keys.contains($0.key) }
                let mismatches = differingKeys(change, expected: expected, current: saved)
                if !mismatches.isEmpty {
                    throw Problem("Saved values differ for " + mismatches.sorted().map { FormSchema.title($0) }.joined(separator: ", ") + ".")
                }
            } catch {
                throw CommitFailure(
                    message: "Port forward saved but not applied. " + error.localizedDescription
                        + " Check pending settings in the console before applying any changes.",
                    revision: nil, started: nil, savedID: savedID, stage: "Verify before apply")
            }
        }
        var stage = "Apply"
        do {
            try await checked(change.resource.applyPath + (revision.map { "/" + $0 } ?? ""))
            stage = "Verify"
            try await verify(change, id: savedID)
        } catch {
            throw CommitFailure(
                message: "The change was saved, but " + stage.lowercased() + " failed. " + error.localizedDescription,
                revision: revision, started: now, savedID: savedID, stage: stage, permissionFailure: error)
        }
        return Receipt(uuid: savedID, revision: revision, started: now)
    }
}

struct ValidationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
struct CommitFailure: LocalizedError {
    let message: String
    let revision: String?
    let started: Date?
    var savedID: String? = nil
    var stage = "Save"
    var permissionFailure: Error? = nil
    var errorDescription: String? { message }
}

struct Receipt: Sendable {
    let uuid: String
    let revision: String?
    let started: Date
}
