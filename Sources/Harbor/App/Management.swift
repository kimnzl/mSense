import SwiftUI

struct InspectorPanel: View {
    @Environment(Workspace.self) var ui
    @Environment(Monitor.self) var model
    /// Set when shown as its own page on a phone, where the back button closes it.
    var pushed: Inspected?
    var body: some View {
        if let item = pushed ?? ui.inspected {
            content(
                item.section,
                item.current(in: item.section == .rules ? model.rules(for: ui.ruleFilter) : model.rows[item.section] ?? [])
            )
        } else {
            Color.clear
        }
    }
    func content(_ section: SectionID, _ row: Row) -> some View {
        let mark = ResourcesList.icon(section, row)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if pushed == nil {
                    HStack(alignment: Touch.on ? .center : .top) {
                    IconBox(name: mark.0, tint: mark.1, size: 44)
                    Spacer()
                    more(section, row).menuIndicator(.hidden).menuGlass(round: true).fixedSize().help("More actions")
                    Button("Close", systemImage: "xmark") { ui.inspected = nil }.labelStyle(.iconOnly)
                        .roundGlass().keyboardShortcut(ui.palette ? nil : .cancelAction)
                        .help("Close  Esc")
                    }
                }
                HStack(spacing: 14) {
                if pushed != nil { IconBox(name: mark.0, tint: mark.1, size: 48) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(section.title(row)).titleFont(19).lineLimit(3).textSelection(.enabled)
                    // A pushed page already names the kind of record in its title.
                    if section == .rules || pushed == nil {
                        Text(section == .rules ? row.origin.rawValue + " rule" : section.rawValue).smallText()
                    }
                }
                }
                if section == .rules, let owner = model.linkedForward(row) {
                    ForwardDetails(row: owner)
                    HStack {
                        Text(owner.isEnabled ? "Both enabled" : "Both disabled")
                        ForwardToggle(row: owner)
                    }
                } else if section == .nat && row["pass"] == "rule" {
                    ForwardDetails(row: row)
                } else if section == .rules && row.origin != .managed {
                    if row.origin == .legacy || row.origin == .linked {
                        Notice(
                            message: row.origin == .linked
                                ? "This legacy rule has a NAT reference. Enabling its port forward may also allow traffic through this rule. Verify both entries in the OPNsense console before changing either."
                                : "This is an original filter rule. Review migration to enable native editing for the complete set."
                        )
                        if row.origin == .linked, let version = OPNsenseVersion(parsing: model.firmware), version.major == 25 {
                            Button("View legacy port forwards", systemImage: "link") {
                                ui.console("/firewall_nat.php")
                            }.buttonStyle(Quiet())
                        }
                        Button("Review migration", systemImage: "arrow.left.arrow.right.square") {
                            ui.reviewMigration(row)
                        }.buttonStyle(Primary()).wideOnPhone().environment(\.tall, true)
                    } else {
                        Notice(message: "OPNsense manages automatic rules through the associated settings.")
                    }
                }
                if section == .services && row.flag("locked") {
                    Notice(message: "OPNsense marks this service as locked. Management actions are unavailable.")
                }
                Inspector(section: section, row: row)
            }.padding(.vertical, 16).gutter(16)
        }.id(section.title(row) + section.rawValue)
            .toolbar { if pushed != nil { ToolbarItem { more(section, row).tint(Color.ink) } } }
    }
    func more(_ section: SectionID, _ row: Row) -> some View {
        Menu {
            if section == .rules { RuleMenu(row: row) } else { ResourceMenu(section: section, row: row) }
        } label: {
            Image(systemName: "ellipsis").accessibilityLabel("More actions")
        }
    }
}

struct SystemView: View {
    @Environment(\.narrow) private var narrow
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    var item: Row { model.rows[.system]?.first ?? [:] }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Appliance(full: true).panel()
            UpdateBanner()
            if model.live { APICheckPanel() }

            lines
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: narrow ? 2 : 4), spacing: 10) {
                Button("Updates", systemImage: "shippingbox") { ui.sheet = .firmware }.buttonStyle(Quiet())
                Button("Backups", systemImage: "externaldrive") { ui.console("/diag_backup.php") }.buttonStyle(Quiet())
                Button("Connection", systemImage: "gearshape") { ui.sheet = .settings }.buttonStyle(Quiet())
                Button("Open console", systemImage: "macwindow") { ui.console("/") }.buttonStyle(Quiet())
            }.buttonSizing(.flexible).environment(\.tall, Touch.on).frame(maxWidth: narrow ? .infinity : 640)
        }
    }
    /// The same value rows as on every details page.
    var lines: some View {
        let rows = [
            ("Local time", item.firstValue("datetime")), ("Last boot", item.firstValue("boottime")),
            ("Load averages", item.firstValue("loadavg")), ("Software", item.firstValue("versions")),
            ("ZFS ARC", item.firstValue("arc_frmt")),
            (
                "Rule confirmation",
                model.usesTimer(for: .rule)
                    ? "60-second rollback" : "Manual review"
            ),
        ].filter { !$0.1.isEmpty }
        return VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                if i > 0 { Divider().padding(.horizontal, 16) }
                CopyLine(label: rows[i].0, value: rows[i].1)
            }
        }.padding(.vertical, 2).panel(0)
    }
}
struct HistoryFilter {
    enum Outcome: String, CaseIterable {
        case all = "All results", failed = "Failed", unconfirmed = "Unconfirmed", succeeded = "Succeeded"
    }
    var query = ""
    var outcome = Outcome.all
    var aiOnly = false

    func matches(_ entry: HistoryEntry) -> Bool {
        guard !aiOnly || entry.ai, outcome == .all || entry.status == outcome.rawValue else { return false }
        let text = [entry.title, entry.stage, entry.details, entry.status].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains(String($0)) }
    }
}

struct ActivityView: View {
    @State private var filter = HistoryFilter()
    @Environment(Monitor.self) var model
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if !model.historyIssue.isEmpty {
                Notice(message: model.historyIssue, tint: .amber)
            }
            if model.history.isEmpty {
                EmptyCard(
                    image: "list.bullet.clipboard", title: "No changes yet",
                    hint:
                        "The last 200 changes and AI action results for this firewall are saved on this device. The web console keeps its own history."
                )
            }
            let entries = model.history.filter(filter.matches)
            if !model.history.isEmpty {
                TextField("Search changes and details", text: $filter.query)
                    .textFieldStyle(.roundedBorder)
                Adaptive {
                    Picker("Result", selection: $filter.outcome) {
                        ForEach(HistoryFilter.Outcome.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                    Toggle("AI only", isOn: $filter.aiOnly).checkStyle().fixedSize()
                    Spacer()
                    Text("\(entries.count) of \(model.history.count)").smallText()
                    if filter.aiOnly || filter.outcome != .all || !filter.query.isEmpty {
                        Button("Clear filters") { filter = HistoryFilter() }.buttonStyle(.borderless)
                    }
                }
                if entries.isEmpty {
                    EmptyCard(image: "magnifyingglass", title: "No matching changes",
                              hint: "Try a different search or clear the filters.")
                }
            }
            ForEach(entries) { entry in
                Divider()
                HStack(alignment: .top, spacing: 14) {
                    IconBox(
                        name: entry.success ? "checkmark" : "exclamationmark.triangle",
                        tint: entry.success ? .lime : .amber)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.title).fontWeight(.semibold).textSelection(.enabled)
                            if entry.ai { Badge(title: "AI", icon: "sparkles") }
                        }
                        DisclosureGroup("Details") {
                            VStack(alignment: .leading, spacing: 6) {
                                if !entry.stage.isEmpty { Text(entry.stage).fontWeight(.medium) }
                                Text(entry.details).smallText().textSelection(.enabled)
                                Button("Copy details", systemImage: "doc.on.doc") { Clipboard.copy(entry.diagnostic) }
                                    .buttonStyle(.borderless)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        Badge(title: entry.status, tone: entry.success ? .lime : .amber)
                        Text(entry.date.formatted(date: .abbreviated, time: .standard)).smallText()
                    }.fixedSize()
                }
            }
        }.panel().onChange(of: model.address) { filter = HistoryFilter() }
    }
}

enum ServiceAction: String, Identifiable, Codable {
    case start, stop, restart
    var id: Self { self }
    static func available(for row: Row) -> [Self] {
        row.flag("locked") ? [] : row.flag("running") ? [.restart, .stop] : [.start]
    }
    func path(_ row: Row) throws -> String {
        let id = row.firstValue("id", "name")
        guard Self.available(for: row).contains(self),
            id.range(of: "^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*(/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*)?$", options: .regularExpression)
                != nil
        else { throw Problem("This service can only be managed in the console.") }
        return "core/service/" + rawValue + "/" + id
    }
}
struct ServiceSheet: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    let service: Row
    let action: ServiceAction
    let ai: Bool
    @State private var message = ""
    @State private var busy = false
    var title: String { action.rawValue.capitalized + " " + service.firstValue("description", "name") }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !Touch.on {
                Text(title + "?").titleFont(19)
                Text(model.address).smallText()
            }
            Notice(
                message:
                    "Service changes take effect immediately and may interrupt connectivity. There’s no automatic rollback.",
                icon: "exclamationmark.triangle", tint: .amber)
            if !message.isEmpty { Text(message).foregroundStyle(Color.coral) }
            ActionBar {
                if busy { ProgressView().controlSize(.small) }
                RowSpacer()
                if !Touch.on {
                    Button("Cancel") { ui.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
                }
                Button(action.rawValue.capitalized) { Task { await run() } }.buttonStyle(
                    Primary(danger: action != .start)
                ).disabled(!message.isEmpty || model.readOnly || model.pageBlocked(.services))
            }
        }.sheetFit(450, padding: 24, short: true).sheetBar(title + "?", model.address, closable: !busy) { ui.sheet = nil }
            .disabled(busy).interactiveDismissDisabled(busy)
    }
    func run() async {
        guard !model.writing && !busy && !model.readOnly && !model.pageBlocked(.services) else { return }
        model.syncMigrationStatus()
        guard !model.migrationPending else { ui.sheet = .migration; return }
        busy = true
        model.writing = true
        defer {
            busy = false
            model.writing = false
        }
        var stage = "Check service status"
        var commandAttempted = false
        do {
            if model.live {
                let api = API(model.profile)
                defer { api.session.invalidateAndCancel() }
                let items = try await api.fetch(.services)
                guard let current = items.first(where: { $0["id"] == service["id"] }),
                    current["running"] == service["running"]
                else { throw Problem("Service status changed. Refresh the list.") }
                let path = try action.path(current)
                stage = "Send service command"
                commandAttempted = true
                try await PolicyClient(api: api).checked(path)
                stage = "Verify service status"
                try await Task.sleep(for: .seconds(1))
                let rows = try await api.fetch(.services)
                model.rows[.services] = rows
                guard let result = rows.first(where: { $0["id"] == service["id"] }),
                    result.flag("running") == (action != .stop)
                else {
                    throw Problem("Command sent. The requested state could not be verified. Refresh before retrying.")
                }
            } else if let i = model.rows[.services]?.firstIndex(where: { $0["id"] == service["id"] }) {
                model.rows[.services]?[i]["running"] = action == .stop ? "0" : "1"
            } else {
                throw Problem("Service no longer available. Refresh the list.")
            }
            let done = action == .stop ? "Stopped " : action == .start ? "Started " : "Restarted "
            model.report(done + service.firstValue("description", "name"), model.address, ai: ai,
                stage: model.live ? "Service status verified" : "Simulated service change")
            ui.sheet = nil
        } catch {
            if (error as? Problem)?.readOnly == true { model.enforceReadOnly() }
            message = error.localizedDescription
            model.logFailure(title, stage: stage, reason: message, ai: ai, unconfirmed: commandAttempted)
        }
    }
}
