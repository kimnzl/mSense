import SwiftUI

extension Proposal {
    @MainActor func previewReason(_ model: Monitor) -> String? {
        switch step {
        case .change(let request): return model.editRestriction(request.resource)
        case .service: return model.readOnly || model.pageBlocked(.services) ? "Service actions are unavailable." : nil
        case .limit: return model.readOnly ? "Speed limit changes are unavailable." : nil
        case .vpn: return model.vpnBlocked ? "WireGuard changes are unavailable." : nil
        case .updates: return model.updatesBlocked ? "Firmware changes are unavailable." : nil
        case .page(let page): return model.pageBlocked(page) ? "The account cannot read this page." : nil
        }
    }
}

struct SuggestedField: Identifiable, Equatable {
    let id: String
    let label: String
    let current: String
    let proposed: String

    static func differences(_ request: LimitRequest, current: SpeedLimit?) -> [Self] {
        if request.task == .add || request.task == .edit {
            func rate(_ value: Int?) -> String { value.map(Speed.text) ?? "No limit" }
            let missing = request.task == .add ? "New limit" : "Unknown"
            return [
                Self(id: "down", label: "Download", current: current.map { rate($0.down) } ?? missing, proposed: rate(request.down)),
                Self(id: "up", label: "Upload", current: current.map { rate($0.up) } ?? missing, proposed: rate(request.up)),
            ].filter { $0.current != $0.proposed }
        }
        let state = current.map { $0.enabled ? "On" : "Paused" } ?? "Unknown"
        let next = request.task == .remove ? "Delete" : request.task == .pause ? "Paused" : "On"
        return [Self(id: "state", label: "Speed limit", current: state, proposed: next)]
    }

    static func differences(_ request: EditRequest, schema: FormSchema?) -> [Self] {
        let kind = request.resource
        var values = request.seed
        if let enabled = request.intent.requestedEnabled {
            values = [kind.enabledKey: enabled == (kind != .forward) ? "1" : "0"]
        } else if request.intent.creating, values[kind.enabledKey] == nil {
            values[kind.enabledKey] = kind == .forward ? "1" : "0"
        }
        if request.intent == .add, kind == .rule {
            if values["action"] == nil { values["action"] = "block" }
            if values["interface"] == nil, let lan = schema?.key("interface", matching: "lan") {
                values["interface"] = lan
            }
        }
        if request.intent == .remove {
            return [
                Self(id: "record", label: "Record", current: schema == nil ? "Unknown" : "Present", proposed: "Delete")
            ]
        }
        let current = schema?.values
        return values.keys.sorted().compactMap { key in
            guard JSONFields.visible(key), !FormSchema.excluded.contains(key), let raw = values[key] else { return nil }
            let next = (try? schema?.fit(raw, for: key)) ?? raw
            let old = current?[key]
            if !request.intent.creating, let old {
                if old == next || (schema?.many.contains(key) == true && old.csv.sorted() == next.csv.sorted()) {
                    return nil
                }
            }
            func display(_ value: String) -> String {
                if key == kind.enabledKey { return [key: value].isEnabled ? "Enabled" : "Disabled" }
                return schema?.label(key, value) ?? (value.isEmpty ? "Clear value" : value)
            }
            let label = key == kind.enabledKey ? "State" : FormSchema.title(key, in: kind)
            return Self(
                id: key, label: label, current: request.intent.creating ? "New record" : old.map(display) ?? "Unknown",
                proposed: display(next))
        }
    }
}

/// A standalone, read-only snapshot. No reference to an editor or commit action.
struct SuggestionPreview: View {
    @Environment(Monitor.self) private var model
    @Environment(\.dismiss) private var dismiss
    let proposal: Proposal
    let reason: String
    @State private var fields: [SuggestedField] = []
    @State private var linkedForward: Row?
    @State private var loading = true
    @State private var warning = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Badge(title: "Read only", tone: .amber, icon: "lock.fill")
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(proposal.summary).titleFont(18)
                    Text(reason).smallText()
                    if !proposal.reason.isEmpty { Text(proposal.reason).textSelection(.enabled) }
                    if loading { ProgressView("Reading current values…") }
                    if !warning.isEmpty { Notice(message: warning, tint: .amber) }
                    if let linkedForward {
                        Notice(
                            message: "This affects the port forward and its linked firewall rule together.",
                            tint: .amber)
                        ForwardDetails(row: linkedForward)
                    }
                    if !fields.isEmpty {
                        SuggestedChanges(fields: fields)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(22).sheetFrame(640, screenHeight(360, 550, margin: 120)).sheetSurface()
            .task {
                defer { loading = false }
                if case .limit(let request) = proposal.step {
                    await model.readLimits()
                    let current = model.shaperIssue.isEmpty ? model.limit(request.address) : nil
                    fields = SuggestedField.differences(request, current: current)
                    if !model.shaperIssue.isEmpty { warning = model.shaperIssue }
                    else if fields.isEmpty { warning = "The suggested speeds already match the firewall." }
                    return
                }
                if case .service(let service, let action) = proposal.step {
                    let row = model.rows[.services]?.first {
                        $0.firstValue("id", "name") == service.firstValue("id", "name")
                    }
                    let current = model.pageBlocked(.services) ? nil : row
                    fields = [
                        SuggestedField(
                            id: "service", label: "Service action",
                            current: current.map { $0.flag("running") ? "Running" : "Stopped" } ?? "Unknown",
                            proposed: action.rawValue.capitalized)
                    ]
                    return
                }
                guard case .change(let request) = proposal.step else { return }
                if let rule = model.protectedLANRule(for: request) {
                    warning = rule.aiRefusal
                    return
                }
                var schema: FormSchema?
                let kind = request.resource
                if model.live, !model.pageBlocked(kind.section),
                    model.permissions.editors[kind]?.result.blocked != true,
                    request.intent.creating || request.row.hasUUID
                {
                    schema = try? await PolicyClient(api: model.reader()).read(
                        kind, uuid: request.intent.creating ? nil : request.row["uuid"])
                }
                if !request.intent.creating, kind == .rule, let rule = schema?.values.defaultLANRule {
                    warning = rule.aiRefusal
                    return
                }
                if let schema, !request.intent.direct {
                    do {
                        _ = try schema.validatedSuggestion(request.seed)
                    } catch {
                        warning = error.localizedDescription
                        return
                    }
                }
                if kind == .forward {
                    let saved = schema?.values ?? request.row
                    let values = (try? schema?.validatedSuggestion(request.seed)) ?? request.seed
                    let proposed = saved.merging(values) { _, value in value }
                    if proposed["pass"] == "rule" {
                        linkedForward = proposed
                    } else if saved["pass"] == "rule" && !request.intent.creating {
                        linkedForward = saved
                    }
                }
                fields = SuggestedField.differences(request, schema: schema)
                if schema == nil {
                    warning =
                        "Couldn’t verify these values against the firewall. Check the original record before making changes."
                } else if fields.isEmpty {
                    warning = "The suggested values already match the firewall."
                }
            }.onChange(of: model.profile) { dismiss() }
    }
}

struct SuggestedChanges: View {
    @Environment(\.narrow) private var narrow
    let fields: [SuggestedField]
    var body: some View {
        if narrow {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(fields) { field in
                    Text(field.label).fontWeight(.medium)
                    LabeledContent("Current", value: field.current)
                    LabeledContent("Suggested", value: field.proposed).foregroundStyle(Color.amber)
                    if field.id != fields.last?.id { Divider() }
                }
            }.textSelection(.enabled).panel()
        } else {
            comparison
        }
    }
    private var comparison: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
            GridRow {
                Text("Field")
                Text("Current")
                Text("Suggested")
            }.eyebrow()
            ForEach(fields) { field in
                Divider()
                GridRow {
                    Text(field.label).fontWeight(.medium).frame(width: 140, alignment: .leading)
                    Text(field.current).foregroundStyle(Color.dim).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "arrow.right")
                        Text(field.proposed).fontWeight(.semibold)
                    }
                    .foregroundStyle(Color.amber).padding(7).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }.textSelection(.enabled).panel()
    }
}
