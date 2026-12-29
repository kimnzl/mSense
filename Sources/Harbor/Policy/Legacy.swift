import SwiftUI

struct LegacyRuleConfirmation: ViewModifier {
    let ui: Workspace
    let model: Monitor
    let inSheet: Bool

    func body(content: Content) -> some View {
        content
            .alert("You could lose firewall access", isPresented: Binding(
                get: { (ui.sheet != nil) == inSheet && ui.pendingLegacyRule != nil }, set: { if !$0 { ui.pendingLegacyRule = nil } }
            ), presenting: ui.pendingLegacyRule) { row in
                Button("Cancel", role: .cancel) {}
                Button("I understand, continue", role: .destructive) {
                    ui.console(ConsoleRoute.legacy(row, interfaces: model.rows[.interfaces] ?? []),
                               match: row.firstValue("description", "descr"))
                }
            } message: { row in
                Text(row.defaultLANRule?.warning ?? "")
            }
    }
}

extension Workspace {
    func openLegacyRule(_ row: Row, interfaces: [Row]) {
        if row.defaultLANRule != nil {
            pendingLegacyRule = row
            return
        }
        console(ConsoleRoute.legacy(row, interfaces: interfaces), match: row.firstValue("description", "descr"))
    }
}

/// The migration export is converted by OPNsense. Import only a single
/// disabled draft. No legacy IDs are used as targets for native writes.
extension API {
    func legacyRules() async throws -> [Row] {
        let data = try await request("firewall/migration/downloadRules")
        if data.isEmpty {
            let count = try Self.object(await request("firewall/migration/countRules"))
            guard PolicyClient.status(count) == "ok", JSONFields.text(count["count"]) == "0" else {
                throw Problem("Couldn’t verify the empty legacy export.")
            }
            return []
        }
        return try LegacyExport.parse(data)
    }
}

enum LegacyExport {
    static func parse(_ data: Data) throws -> [Row] {
        try records(data).map { row in
            row.filter {
                !$0.key.hasPrefix("@") && !FormSchema.excluded.contains($0.key) && JSONFields.visible($0.key)
            }
        }
    }

    /// Only used internally for matching the migration export to the saved policy.
    static func records(_ data: Data) throws -> [Row] {
        guard data.count <= 8_000_000, let raw = String(data: data, encoding: .utf8) else {
            throw Problem("Couldn’t read the OPNsense CSV export.")
        }
        let input = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")).replacingOccurrences(
            of: "\r\n", with: "\n")
        let first = input.prefix(while: { $0 != "\n" })
        let separator: Character = first.contains(";") ? ";" : ","
        var lines: [[String]] = []
        var buffer = ""
        var fields: [String] = []
        var quoted = false
        var index = input.startIndex
        while index < input.endIndex {
            let char = input[index]
            index = input.index(after: index)
            if char == "\"" {
                if quoted && index < input.endIndex && input[index] == "\"" {
                    buffer.append("\"")
                    index = input.index(after: index)
                } else {
                    quoted.toggle()
                }
            } else if !quoted && char == separator {
                fields.append(buffer)
                buffer = ""
            } else if !quoted && (char == "\n" || char == "\r") {
                fields.append(buffer)
                if fields.count > 1 { lines.append(fields) }
                fields = []
                buffer = ""
            } else {
                buffer.append(char)
            }
        }
        if !buffer.isEmpty || !fields.isEmpty {
            fields.append(buffer)
            lines.append(fields)
        }
        guard !quoted, let header = lines.first, header.contains("description"), header.contains("source_net"),
            header.contains("action"), header.contains("destination_net"), Set(header).count == header.count
        else {
            throw Problem(
                "This release didn’t return a compatible legacy rule export. Use the console to edit the original rules."
            )
        }
        return try lines.dropFirst().map { line in
            guard line.count == header.count else { throw Problem("Incomplete CSV row. No rule was imported.") }
            return Row(uniqueKeysWithValues: zip(header, line))
        }
    }
    static func draft(_ record: Row, schema: FormSchema) throws -> Row {
        var output: Row = ["enabled": "0"]
        var unsupported: [String] = []
        for (key, value) in record where !["enabled", "sequence", "uuid", "legacy", "harbor_export"].contains(key) {
            guard schema.values[key] != nil else {
                if !value.isEmpty && value != "0" { unsupported.append(key) }
                continue
            }
            if !value.isEmpty, let entries = schema.options[key] {
                let ids = value.csv.map { id in entries.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.id }
                if ids.contains(nil) { unsupported.append(key) }
                output[key] = ids.compactMap { $0 }.joined(separator: ",")
            } else {
                output[key] = value
            }
        }
        guard unsupported.isEmpty else {
            throw Problem(
                "Could not map " + unsupported.sorted().joined(separator: ", ")
                    + ". Edit this rule in the legacy console.")
        }
        output["description"] = record.ruleTitle + " · copy"
        return output
    }
}

struct LegacyBrowser: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @State var records: [Row] = []
    @State var busy = true
    @State var message = ""
    @State var filter = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !Touch.on { HStack {
                Text("Copy a legacy rule").titleFont(20)
                Spacer()
                Button("Back") { ui.sheet = .migration }
                Button("Done") { ui.sheet = nil }.keyboardShortcut(.cancelAction)
            } }
            Notice(
                message:
                    "Choose one original to open a disabled native draft. The original remains active if it was enabled. Review every field and the new sequence before saving. Avoid running overlapping rules.",
                icon: "doc.on.doc", tint: .ice)
            if busy {
                ProgressView("Loading OPNsense migration export…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !message.isEmpty {
                Notice(message: message, tint: .amber)
                Button("Open legacy rules") { ui.console("/firewall_rules.php") }.buttonStyle(Quiet())
                Spacer()
            } else {
                SearchBox(text: $filter, hint: "Filter original rules")
                List {
                    ForEach(Array(records.enumerated()), id: \.offset) { i, row in
                        if row.matches(filter) {
                            Adaptive {
                                HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(row.ruleTitle).fontWeight(.medium)
                                    Text(
                                        model.displayInterface(row.ruleInterface) + " · " + row.field("action") + " · "
                                            + row.endpoint("source") + " → " + row.endpoint("destination")
                                    ).smallText()
                                }
                                Spacer()
                                Badge(title: row.isEnabled ? "On" : "Off", tone: row.isEnabled ? .lime : .dim)
                                }
                                HStack {
                                    Button("Open") {
                                        ui.openLegacyRule(row, interfaces: model.rows[.interfaces] ?? [])
                                    }.buttonStyle(Quiet())
                                    Button("Copy to draft") { ui.edit(EditRequest(legacySource: row)) }.buttonStyle(
                                        Quiet()).disabled(model.editRestriction(.rule) != nil)
                                }
                            }.padding(.vertical, 6)
                        }
                    }
                }.listStyle(.inset).scrollContentBackground(Touch.on ? .hidden : .automatic).clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }.padding(Touch.size(22, 16)).sheetFrame(650, 530).sheetSurface()
            .modifier(LegacyRuleConfirmation(ui: ui, model: model, inSheet: true))
            .sheetBar("Copy a legacy rule") { ui.sheet = nil }
            .task {
                defer { busy = false }
                if model.live {
                    let api = API(model.profile)
                    defer { api.session.invalidateAndCancel() }
                    do { records = try LegacyExport.parse(await api.request("firewall/migration/downloadRules")) } catch
                    { message = error.localizedDescription }
                } else {
                    records = Demo.rules.filter { $0.origin == .legacy }.map { item in
                        var row = item
                        row["legacy"] = nil
                        row["interface"] = "lan"
                        row["source_net"] = "lan"
                        row["ipprotocol"] = "inet"
                        row["direction"] = "in"
                        return row
                    }
                }
                if records.isEmpty && message.isEmpty { message = "No legacy filter rules were returned." }
            }
    }
}
