import SwiftUI

/// Shown on Overview only when there is something to do.
struct UpdateBanner: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    @Environment(\.narrow) private var narrow
    var body: some View {
        if let run = model.run, run.active {
            card("arrow.triangle.2.circlepath", .ice, run.phase == .restarting ? "Your firewall is restarting" : "Updating your firewall",
                 "Keep it powered on. This can take several minutes.", "Show progress", prominent: false)
        } else if let info = model.update, info.available {
            card("arrow.down.circle.fill", info.state == .upgrade ? .iris : .ice, info.headline, info.facts, "View update", prominent: true)
        }
    }
    func card(_ icon: String, _ tint: Color, _ title: String, _ detail: String, _ action: String, prominent: Bool) -> some View {
        Adaptive(spacing: 14) {
            HStack(spacing: 14) {
                IconBox(name: icon, tint: tint, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).titleFont(15)
                    Text(detail).smallText().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Group {
                if prominent {
                    Button(action) { ui.sheet = .firmware }.buttonStyle(Primary())
                } else {
                    Button(action) { ui.sheet = .firmware }.buttonStyle(Quiet())
                }
            }.wideOnPhone().environment(\.tall, narrow)
        }.panel(16)
    }
}

struct FirmwareSheet: View {
    @Environment(\.handset) private var handset
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    @AppStorage(Monitor.daily) private var daily = true
    @State private var notes: String?
    @State private var loadingNotes = false
    @State private var confirming = false
    @State private var showLog = false
    private var info: FirmwareInfo { model.update ?? FirmwareInfo() }
    var body: some View {
        VStack(spacing: 0) {
            if !Touch.on {
                HStack(spacing: 12) {
                    IconBox(name: "shippingbox", tint: .accent, size: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Firewall software").titleFont(20)
                        Text(model.address).smallText()
                    }
                    Spacer()
                }.padding(.horizontal, 24).padding(.vertical, 18)
                Divider()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let run = model.run { progress(run) } else { status }
                }.padding(.horizontal, Touch.size(24, 16)).padding(.vertical, Touch.size(18, 8))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheetActions { actions }
        .sheetFrame(620, screenHeight(480, 640, margin: 120)).switches().sheetSurface()
        .sheetBar("Firewall software", model.address) { close() }
        .task(id: info.target) {
            notes = nil
            guard info.available, !info.target.isEmpty else { return }
            loadingNotes = true
            notes = await model.releaseNotes(info.target)
            loadingNotes = false
        }
        .alert(info.state == .upgrade ? "Start the major upgrade?" : "Install this update?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button(info.state == .upgrade ? "Upgrade now" : "Update now") {
                let chosen = info
                Task { await model.install(chosen) }
            }
        } message: {
            Text(
                info.state == .upgrade
                    ? "The firewall downloads the new system and restarts several times. Your internet connection will drop, possibly for 10 minutes or longer. It can’t be undone from here, so save a configuration backup first."
                    : info.reboot
                        ? "The firewall restarts when the update is installed. Your internet connection will drop for a few minutes."
                        : "Some services restart while the update is installed, so connections may pause briefly.")
        }
    }
    private func close() {
        if model.run?.active == false { model.run = nil }
        ui.sheet = nil
    }
    @ViewBuilder private var status: some View {
        HStack(spacing: 14) {
            IconBox(
                name: info.available ? "arrow.down.circle.fill" : info.state == .problem ? "exclamationmark.triangle.fill" : info.state == .current ? "checkmark.circle.fill" : "shippingbox",
                tint: info.available ? .ice : info.state == .problem ? .amber : info.state == .current ? .lime : .dim, size: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(info.headline).titleFont(19)
                Text(info.facts).smallText().fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.panel()
        if !model.updateIssue.isEmpty {
            Notice(message: model.updateIssue, icon: "exclamationmark.triangle.fill", tint: .amber)
        } else if info.state == .problem && !info.message.isEmpty {
            Notice(message: info.message, icon: "exclamationmark.triangle.fill", tint: .amber)
        }
        if info.available {
            VStack(alignment: .leading, spacing: 10) {
                Text("What’s new").titleFont()
                if let notes {
                    Text(notes).font(.ui(13)).lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } else if loadingNotes {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Release notes aren’t available from the firewall for this version.").smallText()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.panel()
            if !info.packages.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text(info.packages.count == 1 ? "1 package" : "\(info.packages.count) packages").titleFont().padding(.bottom, 8)
                    // Plain rows: a large update lists a few hundred.
                    LazyVStack(spacing: 0) {
                        ForEach(info.packages) { item in
                            if item.id != info.packages.first?.id { Divider() }
                            HStack(spacing: 8) {
                                Text(item.name).fontWeight(.medium).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(["upgrade", "downgrade"].contains(item.reason) ? item.old + " → " + item.new : item.reason.sentence)
                                    .smallText().monospacedDigit().lineLimit(1)
                            }.padding(.vertical, Touch.size(6, 9))
                        }
                    }
                }.panel()
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $daily) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Check every day").fontWeight(.medium)
                    Text("While mSense is open. Updates are never installed on their own.").smallText()
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.switches().toggleStyle(.switch)
            if !info.checked.isEmpty {
                Divider()
                HStack {
                    Text("Last check").fontWeight(.medium)
                    Spacer()
                    Text(info.checked).smallText()
                }
            }
        }.panel()
    }
    @ViewBuilder private func progress(_ run: FirmwareRun) -> some View {
        let (icon, tint, title, detail): (String, Color, String, String) =
            switch run.phase {
            case .installing:
                ("arrow.triangle.2.circlepath", .ice, run.major ? "Installing the upgrade" : "Installing the update", "The firewall does the work itself. You can close this window, but keep the firewall powered on.")
            case .restarting:
                ("power", .ice, "Restarting the firewall", "Your internet connection is down for now. mSense reconnects on its own.")
            case .finished:
                ("checkmark.circle.fill", .lime, "Your firewall is up to date", "Now running OPNsense \(model.firmware).")
            case .failed(let reason): ("exclamationmark.triangle.fill", .amber, "The update needs attention", reason)
            }
        VStack(spacing: 16) {
            if run.active { ProgressView().controlSize(.large).frame(height: 56) } else { IconBox(name: icon, tint: tint, size: 56) }
            Text(title).titleFont(20).multilineTextAlignment(.center)
            Text(detail).foregroundStyle(Color.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: 440).frame(maxWidth: .infinity).padding(.vertical, 22)
        if !run.log.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Details").titleFont()
                    Spacer()
                    Button(showLog ? "Hide" : "Show") { showLog.toggle() }.buttonStyle(.plain).foregroundStyle(Color.accent)
                        .font(.ui(12, .medium))
                }
                Text(showLog ? String(run.log.suffix(6000)) : run.log.split(separator: "\n").last.map(String.init) ?? "")
                    .font(.ui(11.5, design: .monospaced)).foregroundStyle(Color.dim).textSelection(.enabled)
                    .lineLimit(showLog ? nil : 1).frame(maxWidth: .infinity, alignment: .leading)
            }.panel()
        }
    }
    private var actions: some View {
        ActionBar {
            if let run = model.run {
                RowSpacer()
                if case .failed = run.phase {
                    Button("Open console") {
                        close()
                        ui.console("/ui/core/firmware#status")
                    }.buttonStyle(Quiet())
                }
                if run.active { Button("Hide") { close() }.buttonStyle(Quiet()) } else { Button("Done") { close() }.buttonStyle(Primary()) }
            } else {
                if !Touch.on { Button("Close") { close() }.keyboardShortcut(.cancelAction).buttonStyle(Quiet()) }
                RowSpacer()
                Button(model.checking ? "Checking…" : "Check now") { Task { await model.checkForUpdate() } }
                    .buttonStyle(Quiet()).disabled(model.checking || model.updatesBlocked)
                if info.available {
                    Button(info.state == .upgrade ? "Upgrade" : "Update") { confirming = true }.buttonStyle(Primary())
                        .disabled(model.checking || model.writing || model.updatesBlocked)
                }
            }
        }.padding(.horizontal, handset ? 16 : 22).padding(.vertical, Touch.size(16, 10))
    }
}
