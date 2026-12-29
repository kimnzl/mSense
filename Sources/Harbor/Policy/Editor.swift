import SwiftUI

struct Editor: View {
    @Environment(\.handset) private var handset
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    let request: EditRequest
    @State var change: Change?
    @State var reviewing = false
    @State private var error = ""
    @State private var busy = false
    @State private var revision: String?
    @State private var started: Date?
    @State private var currentID = ""
    @State private var confirmed = false
    @State private var pairConfirmed = false
    @State private var lockoutConfirmed = false
    @State private var uncertain = false
    @State private var staged = false
    @State private var previous: [Row] = []
    @State private var waitingForExpiry = false
    @State private var demoPending = false
    @State private var expirationChecked = false
    @State private var seconds = 60
    @State private var rulePage = 0
    var timed: Bool { model.usesTimer(for: request.resource) }
    private var live: Bool {
        #if DEBUG && os(iOS)
            model.live || Shots.posing
        #else
            model.live
        #endif
    }
    var target: String { live ? model.profile.address : "Demo · local changes only" }
    var isPending: Bool { revision != nil || demoPending }
    var title: String { request.operation }
    private func logFailure(_ stage: String, _ reason: String, unconfirmed: Bool = false) {
        let name = change.map { item in
            let old = item.resource.title(item.original)
            let label = item.intent == .edit && old != item.title ? old + " → " + item.title : item.title
            return title + " · " + label
        } ?? title
        model.logFailure(name, stage: stage, reason: reason, ai: request.proposed != nil, unconfirmed: unconfirmed)
    }
    /// Matches the "New rule" button that opened it.
    var heading: String { request.intent == .add ? "New " + request.resource.rawValue : title }
    var height: CGFloat { screenHeight(520, 730, margin: 110) }
    @Environment(\.scenePhase) private var phase
    @State private var opened: Row?
    @State private var discarding = false
    var edited: Bool {
        guard let change, let opened, !request.intent.direct else { return false }
        return change.fields != opened
    }
    /// The system close button on iPhone and iPad. Asks first if something was typed.
    var closable: Bool { !busy && (!isPending || expirationChecked) }
    var body: some View {
        if let rule = change?.protectedLANRule, !lockoutConfirmed {
            VStack(spacing: 18) {
                IconBox(name: "exclamationmark.triangle.fill", tint: .amber, size: 52)
                Text("You could lose firewall access").titleFont(21)
                Text(rule.warning).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Cancel") { ui.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
                    Spacer()
                    Button("I understand, continue") { lockoutConfirmed = true }.buttonStyle(Primary(danger: true))
                }.padding(.top, 8)
            }.sheetFit(490, padding: 26)
        } else {
            editor
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            if !Touch.on { HStack(spacing: 12) {
                IconBox(name: request.resource.section.icon, tint: .accent, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isPending ? "Verify your connection" : reviewing ? "Review change" : heading).titleFont(20)
                    Text(target).smallText()
                }
                Spacer()
                if let change, !reviewing && !isPending {
                    Toggle(
                        "Enabled",
                        isOn: Binding(
                            get: { change.fields.isEnabled },
                            set: { value in
                                self.change?.fields[change.resource.enabledKey] =
                                    (change.resource == .forward ? !value : value) ? "1" : "0"
                            })
                    ).toggleStyle(HarborSwitch(greenWhenOn: true))
                }
            }.padding(.horizontal, 24).padding(.vertical, 18)
            Divider() }
            if let reason = request.proposed, !isPending {
                Notice(message: "Suggested by AI. " + reason, icon: "sparkle", tint: .amber)
                    .padding(.horizontal, Touch.size(22, 16)).padding(.top, 12)
            }
            if request.legacySource != nil && !isPending {
                Notice(
                    message:
                        "This creates a separate rule. Check the sequence and criteria. The original legacy rule is unchanged.",
                    tint: .amber
                ).padding(.horizontal, Touch.size(22, 16)).padding(.top, 10)
            }
            if let binding = Binding($change) {
                if isPending {
                    pending(binding.wrappedValue)
                } else if reviewing {
                    Review(change: binding.wrappedValue, timed: timed, confirmed: $confirmed, pairConfirmed: $pairConfirmed)
                } else {
                    FieldsView(change: binding, page: $rulePage)
                }
            } else if busy {
                ProgressView("Reading available options…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyCard(
                    image: "exclamationmark.triangle", title: "Editor unavailable",
                    hint: "Check API access or open OPNsense Console."
                ).frame(maxHeight: .infinity)
            }
            if !Touch.on { ErrorNotice(message: error).padding(.horizontal, 22) }
        }.sheetActions { VStack(spacing: 0) {
            if Touch.on { ErrorNotice(message: error, solid: true).padding(.horizontal, 16) }
            ActionBar {
                if busy {
                    ProgressView().controlSize(.small)
                    Text(change == nil ? "Loading…" : "Waiting for OPNsense…").smallText()
                    RowSpacer()
                } else if isPending {
                    if expirationChecked {
                        RowSpacer()
                        Button("Close") { close() }.buttonStyle(Quiet())
                    } else {
                        if started == nil { Button("Close without restoring") { close() }.buttonStyle(Quiet()) }
                        RowSpacer()
                        Button { Task { await restorePrevious() } } label: {
                            ViewThatFits(in: .horizontal) {
                                Text(Touch.on ? "Restore previous" : "Restore previous rules")
                                Text("Restore")
                            }
                        }.buttonStyle(Quiet()).accessibilityLabel("Restore previous rules")
                            .disabled(waitingForExpiry)
                        if started != nil && !uncertain {
                            Button("Keep changes") { Task { await keep() } }.buttonStyle(Primary()).disabled(
                                seconds <= 5 || waitingForExpiry)
                        }
                    }
                } else {
                    if !Touch.on {
                        Button(staged ? "Close" : "Cancel") { close() }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
                    }
                    RowSpacer()
                    if change == nil {
                        Button("Open console") { ui.console("/") }.buttonStyle(Quiet())
                        Button("Retry") { Task { await load() } }.buttonStyle(Primary())
                    } else if staged {
                        Button("Check console") { ui.console("/") }.buttonStyle(Quiet())
                    } else if reviewing {
                        if !request.intent.direct {
                            Button("Back") {
                                reviewing = false
                                error = ""
                                confirmed = false
                                pairConfirmed = false
                            }.buttonStyle(Quiet())
                        }
                        Button(live ? (timed ? "Apply with rollback" : "Save and apply") : "Apply in demo") {
                            Task { await apply() }
                        }.buttonStyle(Primary(danger: request.intent == .remove))
                            .disabled(model.writing || model.editRestriction(request.resource) != nil || (model.live && !timed && !confirmed)
                                || (change?.linkedWarning != nil && !pairConfirmed))
                    } else {
                        Button("Review changes", systemImage: "arrow.right") {
                            let issues = change?.errors() ?? []
                            error = issues.joined(separator: "\n")
                            if issues.isEmpty { reviewing = true } else { logFailure("Review", error) }
                        }.buttonStyle(Primary()).keyboardShortcut(.return, modifiers: .command)
                    }
                }
            }.padding(.horizontal, handset ? 16 : 22).padding(.vertical, Touch.size(16, 10))
        } }.sheetFrame(730, height).switches().sheetSurface()
            .sheetBar(
                isPending ? "Verify your connection" : reviewing ? "Review change" : heading, target, closable: closable
            ) { if edited && !staged && !isPending { discarding = true } else { close() } }
            .alert("Discard your changes?", isPresented: $discarding) {
                Button("Discard", role: .destructive) { close() }
                Button("Keep editing", role: .cancel) {}
            } message: {
                Text("What you entered will be lost.")
            }
            .interactiveDismissDisabled(Touch.on ? busy || isPending || edited || staged : busy || isPending || change != nil)
            .task { if change == nil { await load() } }
            .task(id: started) {
                guard let started else { return }
                while !Task.isCancelled && !expirationChecked {
                    seconds = max(0, min(60, Int(ceil(60 - Date().timeIntervalSince(started)))))
                    if seconds == 0 {
                        waitingForExpiry = true
                        if !busy && Date().timeIntervalSince(started) > 66 {
                            await inspectTimeout()
                            return
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                }
            }
    }
    @ViewBuilder func pending(_ change: Change) -> some View {
        VStack(spacing: 20) {
            Spacer()
            if started != nil && !expirationChecked {
                ZStack {
                    Circle().stroke(Color.hair, lineWidth: 9)
                    Circle().trim(from: 0, to: Double(seconds) / 60).stroke(
                        seconds > 15 ? Color.accent : Color.amber, style: StrokeStyle(lineWidth: 9, lineCap: .round)
                    ).rotationEffect(.degrees(-90))
                    Text("\(seconds)s").font(.ui(32, .semibold, design: .rounded)).monospacedDigit()
                }.frame(width: 110, height: 110)
            } else {
                IconBox(name: "shield", tint: .amber, size: 56)
            }
            Text(
                expirationChecked
                    ? "Rollback window closed"
                    : waitingForExpiry
                        ? "Checking rollback…" : uncertain ? "Review the firewall state" : "Changes applied"
            ).titleFont(22)
            Text(change.title).font(.headline)
            Text(
                expirationChecked
                    ? "Review the refreshed list before making another change."
                    : uncertain
                        ? "The result could not be confirmed. Restoring the savepoint affects all filter changes since it was created."
                        : "Check that the intended traffic works and you can still reach the firewall. Keep the changes before the timer expires or OPNsense will attempt to restore the previous rules."
            )
            .multilineTextAlignment(.center).lineSpacing(3).frame(maxWidth: 475)
            if !live { Badge(title: "Simulation · your firewall is untouched", tone: .amber) }
            Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(20)
    }
    func load() async {
        busy = true
        error = ""
        defer { busy = false }
        do {
            var prepared = try await model.prepare(request)
            if let legacy = request.legacySource {
                let draft = try LegacyExport.draft(legacy, schema: prepared.schema)
                prepared.fields.merge(draft) { _, new in new }
            }
            change = prepared
            opened = prepared.fields
            reviewing = request.intent.direct
            if request.proposed != nil && !reviewing {
                let issues = prepared.errors()
                error = issues.joined(separator: "\n")
                reviewing = issues.isEmpty
            }
        } catch { self.error = error.localizedDescription }
    }
    func close() {
        model.writing = false
        ui.sheet = nil
        if staged || expirationChecked { ui.reload = UUID() }
    }
    func apply() async {
        guard let change, !busy, !model.writing, !isPending,
            change.linkedWarning == nil || pairConfirmed,
            change.protectedLANRule == nil || lockoutConfirmed else { return }
        if let reason = model.editRestriction(change.resource) {
            error = reason
            return
        }
        model.syncMigrationStatus()
        guard !model.migrationPending else { ui.sheet = .migration; return }
        guard change.errors().isEmpty else {
            error = change.errors().joined(separator: "\n")
            logFailure("Validate before applying", error)
            return
        }
        busy = true
        model.writing = true
        error = ""
        defer {
            busy = false
            if !isPending { model.writing = false }
        }
        if !model.live {
            previous = model.rows[change.resource.section] ?? []
            model.simulate(change)
            if timed {
                demoPending = true
                started = Date()
            } else {
                await finish("Saved in demo")
            }
            return
        }
        let api = API(model.profile)
        defer { api.session.invalidateAndCancel() }
        do {
            let receipt = try await PolicyClient(api: api).commit(
                change, timed: timed, lockoutConfirmed: lockoutConfirmed, pairConfirmed: pairConfirmed)
            currentID = receipt.uuid
            if let id = receipt.revision {
                revision = id
                started = receipt.started
            } else {
                await finish("Applied")
            }
        } catch let failure as CommitFailure {
            model.recordWriteFailure(failure, resource: change.resource)
            uncertain = true
            staged = true
            currentID = failure.savedID ?? ""
            revision = failure.revision
            started = failure.revision == nil ? nil : failure.started
            self.error = failure.message + " Check for pending settings before retrying."
            logFailure(failure.stage, self.error, unconfirmed: true)
        } catch {
            model.recordWriteFailure(error, resource: change.resource)
            self.error = error.localizedDescription
            logFailure(error is ValidationFailure ? "Save" : "Preflight", self.error)
        }
    }
    func keep() async {
        guard !busy, let change, let started, Date().timeIntervalSince(started) < 55 else { return }
        busy = true
        defer { busy = false }
        if let revision {
            let api = API(model.profile)
            defer { api.session.invalidateAndCancel() }
            do {
                let client = PolicyClient(api: api)
                try await client.verify(change, id: currentID)
                guard Date().timeIntervalSince(started) < 56 else {
                    throw Problem("Too little time left to keep this change safely.")
                }
                try await client.keep(revision)
            } catch {
                self.error = error.localizedDescription
                logFailure("Verify and keep", self.error, unconfirmed: true)
                return
            }
        }
        await finish("Kept")
    }
    func restorePrevious() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        if let revision {
            let api = API(model.profile)
            defer { api.session.invalidateAndCancel() }
            do {
                let client = PolicyClient(api: api)
                try await client.revert(revision)
                if let change { try await client.verifyRestoration(change, id: currentID) }
                if started != nil {
                    do { try await client.keep(revision) } catch {
                        self.error =
                            "Restored the previous rules. Waiting for the original timer to finish before allowing more changes."
                        logFailure("Cancel rollback timer", self.error + " " + error.localizedDescription, unconfirmed: true)
                        waitingForExpiry = true
                        return
                    }
                }
            } catch {
                self.error = error.localizedDescription
                logFailure("Restore previous rules", self.error, unconfirmed: true)
                return
            }
        } else if demoPending {
            model.rows[request.resource.section] = previous
        }
        await finish("Restored previous rules")
    }
    func inspectTimeout() async {
        guard let change else { return }
        busy = true
        defer {
            expirationChecked = true
            busy = false
        }
        model.writing = false
        if demoPending {
            model.rows[request.resource.section] = previous
            error = ""
        } else {
            await model.refresh(only: [change.resource.section])
            let api = API(model.profile)
            defer { api.session.invalidateAndCancel() }
            do {
                try await PolicyClient(api: api).verifyRestoration(change, id: currentID)
                error = ""
            } catch {
                self.error =
                    "Could not confirm rollback. Check the active firewall settings in OPNsense. "
                    + error.localizedDescription
            }
        }
        logFailure("Confirmation expired", error.isEmpty ? "Previous rules restored." : error,
            unconfirmed: !error.isEmpty)
    }
    func finish(_ outcome: String) async {
        guard let change else { return }
        model.writing = false
        let restored = outcome.hasPrefix("Restored")
        if !restored { model.completed.insert(request.id) }
        let summary = change.displayKeys.map { FormSchema.title($0) + " → " + (change.fields[$0] ?? "") }.joined(
            separator: " · ")
        let detail = change.linkedWarning.map { title + " · Linked firewall rule\n" + $0 } ?? title
        model.report(
            outcome + " · " + change.title, detail + (summary.isEmpty ? "" : "\n" + summary),
            ai: request.proposed != nil, stage: model.live ? outcome : "Simulation · " + outcome)
        if change.startsDisabled && !restored {
            model.notice = "Rule saved disabled. Use the switch in Firewall Rules to enable it."
        }
        ui.sheet = nil
        ui.go(change.linkedWarning != nil && ui.section == .rules ? .rules : change.resource.section)
        if model.live {
            while model.busy && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(120)) }
            await model.refresh(only: change.linkedWarning == nil ? [change.resource.section] : [.nat, .rules])
        }
    }
}

/// Takes only the room it needs. A very long message scrolls.
struct ErrorNotice: View {
    let message: String
    var solid = false
    var body: some View {
        if !message.isEmpty {
            let notice = Notice(message: message, icon: "exclamationmark.triangle.fill", tint: .coral)
                .background(solid ? Color.page : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Group {
                if message.count > 260 { ScrollView { notice }.frame(height: 110) } else { notice }
            }.padding(.vertical, 8)
        }
    }
}
