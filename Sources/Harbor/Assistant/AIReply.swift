import Foundation

/// What an AI may answer: words, a request for more data, and proposed changes. Nothing here can write.
struct AIReply: Decodable, Sendable {
    struct Field: Decodable, Sendable, Equatable {
        let name: String
        let value: String
    }
    struct Action: Decodable, Sendable, Equatable {
        let kind: String
        let target: String
        let id: String
        let fields: [Field]
        let reason: String
    }
    let message: String
    let read: [String]
    let actions: [Action]

    static let extras = ["logs", "leases", "traffic"]
    static let schema: String = {
        func list(_ items: [String]) -> String { items.map { "\"\($0)\"" }.joined(separator: ",") }
        let text = #"{"type":"string"}"#
        return """
            {"type":"object","additionalProperties":false,"required":["message","read","actions"],"properties":{\
            "message":\(text),"read":{"type":"array","items":{"type":"string","enum":[\(list(extras))]}},\
            "actions":{"type":"array","items":{"type":"object","additionalProperties":false,\
            "required":["kind","target","id","fields","reason"],"properties":{\
            "kind":{"type":"string","enum":[\(list(Proposal.Kind.allCases.map(\.rawValue)))]},\
            "target":{"type":"string","enum":[\(list(Proposal.targets))]},\
            "id":\(text),"fields":{"type":"array","items":{"type":"object","additionalProperties":false,\
            "required":["name","value"],"properties":{"name":\(text),"value":\(text)}}},"reason":\(text)}}}}}
            """
    }()

    /// Smaller models sometimes wrap the answer in a code block or add a sentence around it.
    static func parse(_ raw: String) throws -> AIReply {
        for start in raw.indices where raw[start] == "{" {
            guard let end = raw.lastIndex(of: "}"), start < end else { break }
            if let reply = try? JSONDecoder().decode(AIReply.self, from: Data(raw[start...end].utf8)) { return reply }
        }
        // Plain words are still an answer, just without changes to review.
        let plain = raw.clean
        guard !plain.isEmpty, !plain.hasPrefix("{"), !plain.hasPrefix("```") else {
            throw Problem("The answer could not be read. Try again.")
        }
        return AIReply(message: plain, read: [], actions: [])
    }
}

/// One step an AI suggests. It only opens the editor the user would open, filled in and ready for review.
struct Proposal: Identifiable, Codable {
    struct AlreadySatisfied: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    enum CodingKeys: CodingKey { case step, reason, opened, names, finished }
    enum Kind: String, CaseIterable {
        case add, edit, enable, disable, delete, start, stop, restart, open
    }
    enum Step: Codable {
        case change(EditRequest)
        case service(Row, ServiceAction)
        case page(SectionID)
        case updates, vpn
        case limit(LimitRequest)
    }
    static let resources: [(String, Resource)] = [
        ("rule", .rule), ("alias", .alias), ("dns", .host), ("blocklist", .blocklist),
        ("forward", .forward), ("outbound", .outbound),
    ]
    static let targets = resources.map(\.0) + ["limit", "service", "page"]
    let id = UUID()
    let step: Step
    let reason: String
    var opened: Date?
    /// The names of chosen options, where the value itself says little.
    var names: [String: String] = [:]
    /// Applied and kept. Remembered here because the app forgets its own list of changes when it closes.
    var finished = false

    /// Older chats and providers can supply a list even though each rule accepts only one port or range.
    func separatePorts(limit: Int) throws -> [Proposal] {
        guard !finished, case .change(let request) = step, request.resource == .rule else { return [self] }
        let lists = ["source_port", "destination_port"].filter { request.seed[$0]?.contains(",") == true }
        guard let key = lists.first else { return [self] }
        // Splitting an edit would overwrite the same rule. Two lists could mean pairs or all combinations.
        let ports = request.seed.firstValue(key).components(separatedBy: ",").map(\.clean)
        guard request.intent == .add, lists.count == 1, ports.count <= limit,
            ports.allSatisfy({ Change.validPort($0, options: []) })
        else {
            throw Problem("A rule with multiple ports was left out. Use one port, a range or a port alias per field.")
        }
        let label = key == "source_port" ? "source port" : "destination port"
        return ports.map { port in
            var seed = request.seed
            seed[key] = port
            let detail = "\(label) \(port)"
            let name = seed.firstValue("description")
            seed["description"] = name.isEmpty ? detail.sentence : name + " · " + detail
            let draft = EditRequest(seed: seed, exact: request.exact, proposed: request.proposed)
            return Proposal(step: .change(draft), reason: reason)
        }
    }

    /// Turns a suggestion into a step, or says why it can't be one.
    /// Records are looked up by the short names mSense gave out, so an invented one leads nowhere.
    @MainActor static func make(_ action: AIReply.Action, refs: AIRefs, model: Monitor) throws -> Proposal {
        guard let kind = Kind(rawValue: action.kind) else { throw Problem("An unknown action was left out.") }
        let reason = String(action.reason.clean.prefix(400))
        if kind == .open {
            switch action.id.lowercased() {
            case "updates": return Proposal(step: .updates, reason: reason)
            case "new vpn": return Proposal(step: .vpn, reason: reason)
            default:
                guard let page = SectionID.allCases.first(where: { $0.rawValue.lowercased() == action.id.lowercased() })
                else { throw Problem("A page that doesn’t exist was left out.") }
                return Proposal(step: .page(page), reason: reason)
            }
        }
        if action.target == "service" {
            guard let row = refs.row(action.id, in: .services, model: model),
                let act = ServiceAction(rawValue: kind.rawValue), ServiceAction.available(for: row).contains(act)
            else { throw Problem("A service action that isn’t available was left out.") }
            return Proposal(step: .service(row, act), reason: reason)
        }
        if action.target == "limit" { return Proposal(step: .limit(try limit(kind, action, reason, model: model)), reason: reason) }
        guard let resource = resources.first(where: { $0.0 == action.target })?.1 else {
            throw Problem("A change mSense can’t make was left out.")
        }
        let intents: [Kind: Intent] = [
            .add: .add, .edit: .edit, .enable: .enable, .disable: .disable, .delete: .remove,
        ]
        guard let intent = intents[kind] else { throw Problem("A change mSense can’t make was left out.") }
        var seed: Row = [:]
        for field in action.fields {
            guard seed[field.name] == nil else { throw Problem("A change with contradicting values was left out.") }
            seed[field.name] = field.value.clean
        }
        var request = EditRequest(resource: resource, intent: intent)
        if intent != .add {
            guard let row = refs.row(action.id, in: resource.section, model: model) else {
                throw Problem("A change to a \(resource.rawValue) that doesn’t exist was left out.")
            }
            if resource == .rule, let rule = row.defaultLANRule { throw Problem(rule.aiRefusal) }
            guard resource.editable(row) else {
                throw Problem("“\(resource.title(row))” can only be changed in the OPNsense console.")
            }
            request.row = row
        }
        if !intent.direct {
            guard !seed.isEmpty else { throw Problem("An empty change was left out.") }
            // A name others can refer to has to work right away. Rules and forwards start switched off.
            if intent == .add && [.alias, .host, .blocklist].contains(resource) && seed["enabled"] == nil {
                seed["enabled"] = "1"
            }
            request.seed = seed
        }
        if request.satisfied(by: request.row) {
            let state = request.row.isEnabled ? "enabled" : "disabled"
            let detail = intent == .edit ? "already has the proposed settings" : "is already " + state
            throw AlreadySatisfied(message: "“\(resource.title(request.row))” \(detail).")
        }
        request.proposed = reason.isEmpty ? "Check every value before you apply it." : reason
        return Proposal(step: .change(request), reason: reason)
    }
    @MainActor private static func limit(_ kind: Kind, _ action: AIReply.Action, _ reason: String, model: Monitor) throws -> LimitRequest {
        var fields: Row = [:]
        for field in action.fields {
            guard ["address", "download", "upload"].contains(field.name), fields[field.name] == nil else {
                throw Problem("A speed limit with values mSense doesn’t know was left out.")
            }
            fields[field.name] = field.value.clean
        }
        let address = (action.id.isEmpty ? fields["address"] ?? "" : action.id).clean
        let old = model.limit(address)
        guard kind == .add || old != nil else { throw Problem("A change to a speed limit that doesn’t exist was left out.") }
        var request: LimitRequest
        switch kind {
        case .add, .edit:
            _ = try model.home(of: address)
            // A device has one limit, so asking for another one changes it.
            request = model.limiting(address)
            if let text = fields["download"] { request.down = try Speed.parse(text) }
            if let text = fields["upload"] { request.up = try Speed.parse(text) }
            guard !request.rates.isEmpty else { throw Problem("A speed limit without a speed was left out.") }
            if let old, old.down == request.down, old.up == request.up { throw Problem("“\(old.name)” already has this speed limit.") }
        case .enable, .disable:
            guard old!.enabled != (kind == .enable) else {
                throw Problem("The speed limit for “\(old!.name)” is already \(kind == .enable ? "on" : "paused").")
            }
            request = LimitRequest(kind == .enable ? .resume : .pause, old!)
        case .delete: request = LimitRequest(.remove, old!)
        default: throw Problem("A change mSense can’t make was left out.")
        }
        request.proposed = reason.isEmpty ? "Check every value before you apply it." : reason
        return request
    }
}

extension EditRequest {
    func satisfied(by current: Row) -> Bool {
        if let enabled = intent.requestedEnabled { return current.isEnabled == enabled }
        guard intent == .edit, !seed.isEmpty else { return false }
        return seed.allSatisfy { key, value in
            guard let saved = current[key] else { return false }
            if FormSchema.booleans.contains(key), let proposed = FormSchema.boolean(value) {
                return FormSchema.boolean(saved) == proposed
            }
            return saved == value
        }
    }
}

extension Change {
    /// Fills in an AI's values. Unlike a template, one value that doesn't fit stops the whole change:
    /// a rule that silently falls back to something else could open the network.
    func filled(with seed: Row) throws -> Change {
        var result = self
        result.fields.merge(try schema.validatedSuggestion(seed)) { _, proposed in proposed }
        return result
    }
}
extension FormSchema {
    func validatedSuggestion(_ seed: Row) throws -> Row {
        var fields = Row()
        for (key, value) in seed {
            guard values[key] != nil, JSONFields.visible(key), !FormSchema.excluded.contains(key) else {
                throw Problem(
                    "The proposal uses a setting this firewall doesn’t have (\(key)). Ask again or make the change yourself."
                )
            }
            fields[key] = try fit(value, for: key)
        }
        return fields
    }

    static func boolean(_ value: String) -> String? {
        switch value.lowercased() {
        case "1", "true", "yes", "on": "1"
        case "0", "false", "no", "off", "": "0"
        default: nil
        }
    }

    func fit(_ value: String, for key: String) throws -> String {
        if Self.booleans.contains(key) {
            guard let flag = Self.boolean(value) else {
                throw Problem("“\(value)” doesn’t fit \(Self.title(key).midSentence).")
            }
            return flag
        }
        if value.isEmpty { return "" }
        if let one = self.key(key, matching: value) { return one }
        let parts = many.contains(key) ? value.csv : [value]
        return try parts.map { part in
            if let known = self.key(key, matching: part) { return known }
            // Addresses and ports may also be typed freely. The editor checks them again.
            guard options[key] == nil else {
                throw Problem("This firewall doesn’t offer “\(part)” for \(Self.title(key).midSentence).")
            }
            return part
        }.joined(separator: ",")
    }
}
