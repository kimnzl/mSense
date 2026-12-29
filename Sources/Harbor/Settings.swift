import SwiftUI
import UniformTypeIdentifiers

extension Profile {
    mutating func importCredentials(_ data: Data) throws {
        guard data.count < 16384, let file = String(data: data, encoding: .utf8) else {
            throw Problem("Choose the small text file downloaded when you created an OPNsense API key.")
        }
        var entries: Row = [:]
        for line in file.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 {
                let name = String(pair[0]).clean.lowercased().trimmingCharacters(
                    in: CharacterSet(charactersIn: "\u{FEFF}"))
                if entries[name] != nil { throw Problem("The file contains more than one set of credentials.") }
                entries[name] = String(pair[1]).clean.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        guard let key = entries["key"], !key.isEmpty, let secret = entries["secret"], !secret.isEmpty else {
            throw Problem("The file must include key= and secret= on separate lines.")
        }
        self.key = key
        self.secret = secret
    }
}

private struct ForgetStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
            content.buttonStyle(.plain).foregroundStyle(Color.coral)
        #else
            content.buttonStyle(Quiet()).tint(Color.coral).foregroundStyle(Color.coral)
        #endif
    }
}

struct ConnectionSheet: View {
    var model: Monitor
    @State var draft: Profile
    @State private var forgetting: Profile?
    @State private var showAccess = false
    @State private var importing = false
    @Environment(Workspace.self) private var ui: Workspace?
    @AppStorage("aiProvider") private var ai = ""
    @State private var info = ""
    @State private var issue = ""
    @AppStorage("harborStyle") var style = Theme.standard
    @AppStorage(Accent.key) private var accentHex = Accent.standard
    @AppStorage("auto") var auto = true
    @AppStorage("showHarborMenu") var menu = false
    #if os(iOS)
        @AppStorage(Shelf.alerts, store: Shelf.settings) private var alerts = false
    #endif
    @Environment(\.dismiss) var dismiss
    private var adding: Bool { model.live && ui?.adding == true }
    /// The form is for a firewall that isn't connected yet.
    private var blank: Bool { adding || !model.live }
    var changed: Bool {
        blank || model.profile.login != draft.login
    }
    var importButton: some View {
        Button("Import key", systemImage: "key") { importing = true }.buttonStyle(Quiet())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !Touch.on { HStack(spacing: 11) {
                AppMark()
                VStack(alignment: .leading, spacing: 3) {
                    Text("mSense settings").titleFont(20)
                    Text(model.live ? "OPNsense " + model.firmware : "Connect your first firewall").smallText()
                }
                Spacer()
                if model.live { Button("API access", systemImage: "key") { showAccess = true }.buttonStyle(Quiet()) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
            } }
            if Touch.on || !adding { PairCard { ui?.sheet = .pairing } }
            if model.previewMode {
                Adaptive {
                    Text("You’re practicing with sample data.").fontWeight(.medium)
                    RowSpacer()
                    Button("Return to firewall") {
                        dismiss()
                        Task { await model.returnFromDemo() }
                    }.buttonStyle(Primary()).wideOnPhone().environment(\.tall, true)
                }.panel()
            } else {
                if model.live && !adding {
                    if Touch.on {
                        Button("API access", systemImage: "key") { showAccess = true }.buttonStyle(Quiet())
                    }
                    FirewallList {
                        clear(Profile())
                        ui?.adding = true
                    } forget: { forgetting = $0 }
                }
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(adding ? "New firewall" : "Firewall connection").titleFont(15)
                        Spacer()
                        if !Touch.on {
                            Button("Import key file", systemImage: "doc.badge.plus") { importing = true }
                                .buttonStyle(Quiet()).fixedSize()
                        }
                    }
                    Grid(alignment: .leading, verticalSpacing: 11) {
                        GridRow {
                            Text("Address").fontWeight(.medium)
                            TextField("https://firewall.local", text: $draft.address).technical().inputStyle()
                                .onChange(of: draft.address) {
                                    guard draft.address != model.profile.address else { return }
                                    draft.pin = ""
                                    // Saved credentials never go to another address. Ones just typed or imported stay.
                                    if draft.key == model.profile.key || draft.secret == model.profile.secret {
                                        draft.key = ""
                                        draft.secret = ""
                                    }
                                    model.observed = ""
                                    issue = ""
                                    info = ""
                                    model.error = ""
                                }
                        }
                        GridRow {
                            Text("API key").fontWeight(.medium)
                            SecureField("Key", text: $draft.key).technical().inputStyle()
                        }
                        GridRow {
                            Text("API secret").fontWeight(.medium)
                            SecureField("Secret", text: $draft.secret).technical().inputStyle()
                        }
                        GridRow {
                            Text("API version").fontWeight(.medium)
                            Picker("API version", selection: $draft.apiVersion) {
                                ForEach(APIVersion.allCases) { version in
                                    Text(version.rawValue).tag(version)
                                }
                            }.labelsHidden()
                        }
                    }
                    Toggle("Read-only mode · Show AI suggestions without applying changes", isOn: $draft.readOnly)
                        .help("Enable for accounts with System: Deny config write. Also blocks service actions and updates in mSense.")
                    if !info.isEmpty { Text(info).smallText() }
                    if !issue.isEmpty || !model.error.isEmpty {
                        Text(issue.isEmpty ? model.error : issue).foregroundStyle(Color.coral).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if Touch.on && !model.error.isEmpty && model.observed.isEmpty && blank {
                        Notice(
                            message:
                                "If iOS asked about devices on your local network, allow it and connect again. You can change this in the Settings app under Apps → mSense."
                        )
                    }
                    if !model.observed.isEmpty {
                        Text(model.observed).font(.ui(11, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle(
                            "I verified this fingerprint against the firewall certificate",
                            isOn: Binding(
                                get: { draft.pin == model.observed }, set: { draft.pin = $0 ? model.observed : "" }))
                    } else if !draft.pin.isEmpty {
                        DisclosureGroup("Pinned certificate · SHA-256") {
                            Text(draft.pin).font(.caption.monospaced()).textSelection(.enabled)
                        }.smallText()
                    }
                    Text(
                        "Create a key from the user’s row in System → Access → Users. Credentials are stored in " + (Touch.on ? "this device’s" : "your login") + " Keychain after a successful API read."
                    ).smallText().fixedSize(horizontal: false, vertical: true)
                    if Touch.on && !blank {
                        ActionBar {
                            Button("Try demo") {
                                dismiss()
                                model.tryDemo()
                            }.buttonStyle(Quiet())
                            importButton
                        }
                    }
                    if Touch.on && adding { ActionBar { importButton } }
                    ActionBar {
                        if adding { Button("Cancel") { stopAdding() }.buttonStyle(Quiet()) }
                        if Touch.on && !model.live { importButton }
                        if !blank {
                            Button("Forget firewall", role: .destructive) { forgetting = model.profile }.modifier(ForgetStyle())
                            if !Touch.on { Button("Try demo") {
                                dismiss()
                                model.tryDemo()
                            }.buttonStyle(Quiet()) }
                        }
                        RowSpacer()
                        if model.busy { ProgressView().controlSize(.small) }
                        Button(changed ? "Connect" : Touch.on ? "Test" : "Test connection") {
                            Task {
                                issue = ""
                                let test = !changed
                                draft.key = draft.key.clean
                                draft.secret = draft.secret.clean
                                if test { await model.refresh() } else { await model.refresh(connecting: draft, adding: adding) }
                                if model.error.isEmpty {
                                    if test {
                                        info =
                                            "Connected. \(model.rows.count) sections loaded, \(model.issues.count) unavailable."
                                    } else {
                                        ui?.adding = false
                                        dismiss()
                                    }
                                }
                            }
                        }.buttonStyle(Primary())
                            .disabled(
                                draft.key.isEmpty || draft.secret.isEmpty
                                    || (!model.observed.isEmpty && draft.pin != model.observed))
                    }
                }.panel()
            }
            VStack(alignment: .leading, spacing: Touch.size(13, 14)) {
                if Touch.on { Text("Appearance").titleFont() }
                Adaptive {
                    Text(Touch.on ? "Theme" : "Appearance").fontWeight(.medium)
                    RowSpacer()
                    GlassTabs(
                        items: Theme.allCases.map { .init(id: $0.rawValue, title: $0.rawValue) }, selection: $style, fill: true
                    ).modifier(RowWidth(width: 320))
                }
                Divider()
                Adaptive {
                    Text("Accent color").fontWeight(.medium).fixedSize()
                    RowSpacer()
                    AccentPicker()
                }
                Divider()
                if Touch.on {
                    Toggle(isOn: $auto) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Auto-refresh").fontWeight(.medium)
                            Text("Traffic every 4 seconds").smallText()
                        }
                    }
                } else { HStack {
                    Text("Auto-refresh").fontWeight(.medium)
                    Spacer()
                    Text("Traffic every 4 seconds").smallText()
                    Toggle("Auto-refresh", isOn: $auto).toggleStyle(.switch).labelsHidden()
                } }
                #if os(macOS)
                Divider()
                HStack {
                    Text("Show mSense in the menu bar").fontWeight(.medium)
                    Spacer()
                    Toggle("Show mSense in the menu bar", isOn: $menu).toggleStyle(.switch).labelsHidden()
                }
                #endif
                Divider()
                HStack {
                    Text("AI assistant").fontWeight(.medium)
                    Spacer()
                    Text(AIProvider.saved(ai)?.title ?? "Not set up").smallText()
                    Button(AIProvider.saved(ai) == nil ? "Set up" : "Change") {
                        if Touch.on { ui?.sheet = nil } else { dismiss() }
                        ui?.ask()
                        ui?.choosingAI = true
                    }.buttonStyle(Quiet(small: true))
                }
                #if os(iOS)
                Divider()
                HStack {
                    Text("Alerts").fontWeight(.medium)
                    Spacer()
                    Text(alerts ? "On" : "Off").smallText()
                    Button(alerts ? "Change" : "Set up") { ui?.sheet = .alerts }.buttonStyle(Quiet(small: true))
                }
                #endif
                Divider()
                HStack {
                    Text("Privacy policy").fontWeight(.medium)
                    Spacer()
                    Button("Read") { ui?.sheet = .privacy }.buttonStyle(Quiet(small: true))
                }
            }.panel()
        }.switches().sheetFit(545, padding: 23, height: 840, grows: true)
            .sheet(isPresented: $showAccess) {
                VStack {
                    ScrollView { APICheckPanel().environment(model) }
                    Button("Done") { showAccess = false }.keyboardShortcut(.cancelAction)
                }.padding(18).sheetFrame(540, screenHeight(400, 680, margin: 120))
            }
            // The page can be kept after closing, so it follows a firewall that was forgotten or came from the Mac.
            .onChange(of: model.profile.login) { draft = model.profile }
            .onAppear { if adding { clear(Profile()) } }
            .onDisappear { ui?.adding = false }
            .sheetBar(
                "Settings", model.live ? "OPNsense " + model.firmware : model.previewMode ? "Demo" : "Connect your first firewall",
                closable: !model.busy
            ) { dismiss() }
            .tint(Color.accent).disabled(model.busy).interactiveDismissDisabled(model.busy)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 16384 else {
                        throw Problem("Choose the original API key file.")
                    }
                    try draft.importCredentials(Data(contentsOf: url))
                    issue = ""
                    info = "Key and secret imported. Check the address before connecting."
                } catch { issue = error.localizedDescription }
            }
            .alert(
                "Forget \(forgetting?.title ?? "this firewall")?",
                isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), presenting: forgetting
            ) { item in
                Button("Forget firewall", role: .destructive) {
                    Task {
                        await model.forget(item.id)
                        if !model.live { dismiss() }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its address, key and secret are removed from this device’s Keychain, and its Ask AI conversations and change history are deleted.")
            }
    }
    private func clear(_ new: Profile) {
        draft = new
        info = ""
        issue = ""
        model.error = ""
        model.observed = ""
    }
    private func stopAdding() {
        ui?.adding = false
        clear(model.profile)
    }
}
