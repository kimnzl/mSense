import SwiftUI
import UniformTypeIdentifiers

struct MigrationSheet:View {
    @StateObject var flow = MigrationFlow()
    var body:some View {MigrationScreen(flow:flow).sheetFrame(846,screenHeight(510,716,margin:115))}
}

struct MigrationScreen:View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @ObservedObject var flow:MigrationFlow
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var showBackupPermission = false
    @State private var confirmRetirement = false
    @State private var confirmRecovery = false
    @State private var confirmTrial = false
    @State private var selectedArchive:URL?
    @State private var choosing = false
    @State private var exported:URL?
    @Environment(\.narrow) private var narrow
    @Environment(\.handset) private var handset
    var archived:Bool {flow.copy != nil || flow.demo}
    var body:some View {
        VStack(spacing:0) {
            if !Touch.on {HStack(spacing:12) {
                IconBox(name:"arrow.left.arrow.right.square.fill",size:39)
                VStack(alignment:.leading,spacing:3) {
                    Text(flow.demo ? "Rehearse a migration":"Migrate firewall rules").titleFont(20)
                    Text(flow.demo ? "17 sample rules  ·  No firewall connection" : model.address + "  ·  OPNsense " + model.firmware).smallText()
                }
                Spacer()
                stateBadge
                Button("Close",systemImage:"xmark.circle.fill"){close()}.buttonStyle(.plain).labelStyle(.iconOnly)
                    .font(.ui(19)).foregroundStyle(Color.dim).keyboardShortcut(.cancelAction)
                    .disabled(flow.busy)
            }.padding(.horizontal,23).padding(.vertical,16).background(Color.tile.opacity(0.35))
            Divider()}
            if ![.resume,.restore,.unlock].contains(flow.page) {progress.padding(.horizontal,handset ? 16 : 25).padding(.top,Touch.size(15,8))}
            if !flow.error.isEmpty || !flow.result.isEmpty {
                let text = flow.error.isEmpty ? flow.result : flow.error
                let notice = Notice(message:text,icon:flow.error.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",tint:flow.error.isEmpty ? .lime:.coral)
                Group {
                    if text.count > 200 {ScrollView {notice}.frame(height:Touch.size(65,100))} else {notice}
                }.padding(.horizontal,Touch.size(22,16)).padding(.top,10)
            }
            Group {
                if flow.page == .review,let plan = flow.plan {
                    MigrationReview(flow:flow,plan:plan)
                } else if flow.page == .review {
                    if flow.busy {ProgressView(flow.taskLabel)}
                    else {EmptyCard(image:"shield",title:"Rule review unavailable",hint:"Refresh to reconnect and check the migration API.")}
                } else {
                    ScrollViewReader {page in
                        ScrollView {content.frame(maxWidth:670,alignment:.leading).padding(.vertical,Touch.size(4,15)).padding(.horizontal,Touch.size(0,16)).frame(maxWidth:.infinity)}
                            .onKeyboard {withAnimation {page.scrollTo("phrase",anchor:.bottom)}}
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(.horizontal,Touch.size(22,0)).padding(.vertical,Touch.size(15,0))
                .disabled(flow.busy)
        }.sheetActions {
            ActionBar(spacing:10) {
                if flow.busy {
                    ProgressView().controlSize(.small)
                    Text(flow.taskLabel).smallText()
                    RowSpacer()
                } else {actions}
            }.padding(.horizontal,handset ? 16 : 22).padding(.vertical,Touch.size(0,10)).frame(minHeight:64).background(Touch.on ? Color.clear : Color.tile.opacity(0.35))
        }.sheetSurface()
            .sheetBar(flow.demo ? "Rehearse a migration" : "Migrate firewall rules",
                      flow.demo ? "17 sample rules · No connection" : model.address,
                      closable:!flow.busy) {close()}
            .interactiveDismissDisabled(flow.busy)
             .task {
                await flow.start(model)
                if let index = ui.migrationIndex,flow.plan?.items.indices.contains(index) == true {flow.selected = index}
                ui.migrationIndex = nil
            }
            .task(id:flow.page) {
                while [.trial,.waiting].contains(flow.page) && !Task.isCancelled {
                    do {try await Task.sleep(for:.milliseconds(500))} catch {return}
                    await flow.updateClock(model)
                }
            }
            .fileImporter(isPresented:$choosing,allowedContentTypes:[.data]) {picked($0)}
            .onChange(of:flow.page) {
                password = "";repeatPassword = "";selectedArchive = nil
            }
            .alert("Check the latest configuration?",isPresented:$showBackupPermission) {
                Button("Cancel",role:.cancel){}
                Button("Check in memory"){Task{await flow.scan(model,full:true)}}
            } message:{
                Text("OPNsense provides a complete backup, which can contain secrets. mSense reads it in memory on \(thisDevice) to compare the rules and look for NAT links. Nothing is written to disk or to the firewall.")
            }
            .alert("Start the live test?",isPresented:$confirmTrial) {
                Button("Cancel",role:.cancel){}
                Button("Start timed test"){Task{await flow.test(model)}}
            } message:{
                Text("mSense will enable the reviewed copies, reload the filter and check a new management connection. The originals stay saved. If you lose access, wait for rollback and use the direct console if needed.")
            }
            .alert("Remove all original filter rules?",isPresented:$confirmRetirement) {
                Button("Cancel",role:.cancel){}
                Button("Remove originals and reload",role:.destructive){Task{await flow.retire(model)}}
            } message:{
                Text("This clears the entire legacy filter set on \(model.address). The verified native rules will take over. The timed rollback cannot restore the originals. Recovery may require direct console access.")
            }
            .alert("Restore the pre-migration revision?",isPresented:$confirmRecovery) {
                Button("Cancel",role:.cancel){}
                Button("Restore and reload",role:.destructive){Task{await flow.restore(model)}}
            } message:{
                Text("This removes the staged or migrated copies. After the originals have been removed, recovery restores the full configuration. The firewall filter will reload.")
            }
    }
    @ViewBuilder var stateBadge:some View {
        if flow.demo {Badge(title:"Demo",tone:.amber,icon:"sparkles")}
        else if flow.journal == nil {Badge(title:"Read only",tone:.accent,icon:"lock.fill")}
        else if flow.page == .done {Badge(title:"Verified",tone:.lime,icon:"checkmark.shield.fill")}
        else {Badge(title:"Recovery point saved",tone:.ice,icon:"clock.arrow.circlepath")}
    }
    var progress:some View {
        HStack(spacing:9) {
            ForEach(Array(["Review","Backup","Live test","Switch"].enumerated()),id:\.offset) {i,title in
                if i>0 {Rectangle().fill(i <= flow.step ? Color.accent.opacity(0.42):Color.hair).frame(height:1)}
                HStack(spacing:7) {
                    ZStack {
                        Circle().fill(i <= flow.step ? Color.accentFill : Color.soft).frame(width:21,height:21)
                        if i < flow.step || flow.page == .done {Image(systemName:"checkmark").foregroundStyle(.white).font(.system(size:11,weight:.bold))}
                        else {Text(String(i+1)).font(.system(size:11,weight:.bold)).foregroundStyle(i == flow.step ? Color.white:Color.dim)}
                    }
                    if !narrow || i == flow.step {Text(title).font(.ui(12, .semibold)).foregroundStyle(i <= flow.step ? Color.ink : Color.dim)}
                }.fixedSize().accessibilityElement(children:.ignore).accessibilityLabel("Step \(i+1), \(title)")
            }
        }
    }

    @ViewBuilder var actions:some View {
        switch flow.page {
        case .review:
            if !flow.demo {
                Button("Unlock backup",systemImage:"lock.open"){flow.openUtility(.unlock)}.buttonStyle(Quiet())
                Button("Refresh",systemImage:"arrow.clockwise"){Task{await flow.scan(model,full:false)}}.buttonStyle(Quiet())
            }
            RowSpacer()
            if let plan = flow.plan {
                if !plan.verified {
                    Button("Check backup",systemImage:"checkmark.shield"){showBackupPermission = true}.buttonStyle(Primary()).disabled(plan.count == 0)
                } else {
                    Button("Continue to backup",systemImage:"arrow.right"){ flow.page = .backup }.buttonStyle(Primary()).disabled(!plan.ready)
                }
            }
        case .backup:
            Button("Back"){flow.page = .review}.buttonStyle(Quiet())
            RowSpacer()
            if archived, let plan = flow.plan {
                Button(
                    handset ? "Stage rules" : flow.demo ? "Stage sample rules" : "Stage \(plan.count) disabled rules",
                    systemImage: "square.stack.3d.up"
                ) { Task { await flow.stage(model) } }
                .buttonStyle(Primary()).disabled(!flow.consent.canStage(plan) || model.busy || model.editRestriction(.rule) != nil)
            } else {
                Button(Touch.on ? "Save encrypted backup" : "Save encrypted backup…",systemImage:"lock.doc"){saveBackup()}.buttonStyle(Primary())
                    .disabled(password.clean.count < 12 || password != repeatPassword)
            }
        case .staged:
            restoreButton
            RowSpacer()
            Button(flow.demo ? "Start practice test" : "Start 60-second test", systemImage: "timer") {
                if flow.demo { Task { await flow.test(model) } } else { confirmTrial = true }
            }.buttonStyle(Primary()).disabled(!flow.confirmStart || model.busy || model.readOnly)
        case .trial:
            Button("Let test expire"){flow.testEnded = true}.buttonStyle(Quiet()).disabled(flow.testEnded)
            RowSpacer()
            if let plan = flow.plan {
                Button("Keep trial",systemImage:"checkmark"){Task{await flow.keep(model)}}.buttonStyle(Primary())
                    .disabled(flow.seconds <= 10 || !flow.consent.canKeep(plan) || flow.testEnded)
            }
        case .waiting:
            RowSpacer()
            Text("Checking automatically when the rollback window closes").smallText()
        case .retire:
            restoreButton
            RowSpacer()
            if let plan = flow.plan {
                Button(flow.demo ? "Finish rehearsal" : "Switch to native rules", systemImage: "arrow.left.arrow.right")
                {
                    if flow.demo { Task { await flow.retire(model) } } else { confirmRetirement = true }
                }.buttonStyle(Primary(danger: !flow.demo)).disabled(!flow.consent.canRetire(plan) || model.readOnly)
            }
        case .installed:
            restoreButton
            RowSpacer()
            Button("Reload and verify"){Task{await flow.reload(model)}}.buttonStyle(Primary()).disabled(!flow.confirmStart)
        case .done:
            restoreButton
            RowSpacer()
            Button("Show managed rules",systemImage:"shield.fill"){close(managed:true)}.buttonStyle(Primary())
        case .resume:
            Button("Unlock backup"){flow.openUtility(.unlock)}.buttonStyle(Quiet())
            if flow.plan?.ready == true && flow.journal != nil {restoreButton}
            RowSpacer()
            Button("Recheck saved state",systemImage:"arrow.clockwise"){Task{await flow.resume(model)}}.buttonStyle(Primary())
        case .restore:
            Button("Back"){flow.back()}.buttonStyle(Quiet())
            RowSpacer()
            if let journal = flow.journal {
                Button("Restore original policy"){confirmRecovery = true}.buttonStyle(Primary(danger:true))
                    .disabled(flow.consent.phrase != "RESTORE \(journal.count)")
            }
        case .unlock:
            Button("Back"){flow.back()}.buttonStyle(Quiet())
            RowSpacer()
            Button(Touch.on ? "Export recovery XML" : "Export recovery XML…",systemImage:"lock.open"){saveXML()}.buttonStyle(Primary(danger:true))
                .disabled(selectedArchive == nil || password.isEmpty || !flow.confirmStart)
        }
    }
    @ViewBuilder var restoreButton:some View {
        if !flow.demo {
            Button("Recovery",systemImage:"clock.arrow.circlepath"){flow.openUtility(.restore)}.buttonStyle(Quiet())
        }
    }
    func close(managed:Bool=false) {
        guard !flow.busy else {return}
        model.syncMigrationStatus()
        if managed {
            ui.go(.rules)
            ui.ruleFilter = "Managed"
        } else {ui.sheet = nil}
        if model.live && (managed || flow.hasSession || !flow.result.isEmpty) {
            Task {await model.refresh(only:[.rules])}
        }
    }
}

extension MigrationScreen {
    @ViewBuilder var content:some View {
        VStack(alignment:.leading,spacing:16) {
            if flow.page == .unlock {
                heading("Unlock a recovery copy","lock.open","This works offline. " + (Touch.on ? "mSense saves the unencrypted configuration to its own folder, where only this device can read it while unlocked." : "mSense will ask where to save the unencrypted configuration."))
                HStack(spacing:12) {
                    Button("Choose backup…"){choosing = true}.buttonStyle(Quiet())
                    Text(selectedArchive?.lastPathComponent ?? "No backup selected").smallText().lineLimit(1)
                }
                SecureField("Recovery password",text:$password).technical().inputStyle()
                Notice(message:"The XML contains confidential settings, including credentials and private keys. Save it only to a private location on encrypted storage. Keep it out of email, chat and synced folders.",icon:"exclamationmark.triangle.fill",tint:.amber)
                loneCheck("I understand this creates a plaintext configuration file.",$flow.confirmStart)
                if let exported {
                    VStack(alignment:.leading,spacing:12) {
                        Label(exported.lastPathComponent,systemImage:"doc.text").fontWeight(.semibold)
                        Text("Saved in Files under On My \(Touch.phone ? "iPhone" : "iPad") → mSense. Delete it here once you have used it.").smallText().fixedSize(horizontal:false,vertical:true)
                        HStack {
                            ShareLink(item:exported).buttonStyle(Quiet())
                            Button("Delete copy",systemImage:"trash",role:.destructive) {
                                do {try FileManager.default.removeItem(at:exported);self.exported = nil;flow.result = "The unencrypted copy was deleted."}
                                catch {flow.error = error.localizedDescription}
                            }.buttonStyle(Quiet())
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).panel()
                }
            } else if flow.page == .resume {
                heading("Check migration status","clock.arrow.circlepath","mSense found a local recovery record. Recheck compares the current and original backups in memory. It never repeats a write.")
                if let j = flow.journal {
                    summary(j.count,j.enabled)
                    recoveryInfo(j)
                    Notice(message:"While a migration is open, mSense pauses other configuration changes. If a test was interrupted, let its timer finish before taking action.")
                }
            } else if flow.page == .restore, let j = flow.journal {
                heading("Restore original rules","arrow.uturn.backward.circle","Confirm recovery only after checking the saved state. This reloads the filter and can interrupt connections.")
                recoveryInfo(j)
                Notice(message:"Before removal, recovery restores the native filter model with the originals still present. After removal, it restores the full original configuration. mSense stops if it detects changes outside the reviewed rules.",icon:"exclamationmark.triangle.fill",tint:.amber)
                Text("Type RESTORE \(j.count) to authorize recovery.").fontWeight(.medium)
                TextField("RESTORE \(j.count)",text:$flow.consent.phrase).modifier(PhraseInput()).inputStyle().id("phrase")
            } else if let plan = flow.plan {
                switch flow.page {
                case .backup:
                    heading("Protect the original configuration","lock.shield","Stage every rule with its switch off. mSense leaves all original rules in place and requests no reload during this step.")
                    if flow.demo {
                        Notice(message:"Rehearsal uses synthetic rules throughout. Backup, activation and removal are simulated. No file is saved and there are no network requests.",icon:"sparkles",tint:.iris)
                    } else if let receipt = flow.copy {
                        HStack {
                            IconBox(name:"lock.doc.fill",tint:.lime)
                            VStack(alignment:.leading,spacing:3) {
                                Text(receipt.archive.lastPathComponent).fontWeight(.semibold).lineLimit(1)
                                Text("Encrypted, reopened and checked byte for byte").smallText()
                            }
                            Spacer()
                            revealButton(receipt.archive)
                        }.panel(12)
                    } else {
                        VStack(alignment:.leading,spacing:12) {
                            Text("Create an encrypted recovery file").titleFont()
                            Text("Choose a new password of at least 12 characters and keep it separately. mSense cannot recover a lost password. Use Unlock backup to export the XML if you need it.").smallText().fixedSize(horizontal:false,vertical:true)
                            SecureField("Recovery password",text:$password).technical().inputStyle()
                            SecureField("Repeat recovery password",text:$repeatPassword).technical().inputStyle()
                            if !repeatPassword.isEmpty && password != repeatPassword {
                                Text("The passwords don’t match.").foregroundStyle(Color.coral).font(.caption)
                            }
                        }.panel()
                        Notice(message:"The backup includes the entire firewall configuration. " + (Touch.on ? "The encrypted file is stored in mSense’s folder in the Files app. Share a copy to somewhere safe, because deleting mSense also deletes it." : "Choose a private location on this Mac.") + " Saving it makes no firewall changes.")
                    }
                    if archived {
                        confirmationList(plan,final:false)
                        if !flow.demo {
                            Text("Staging saves a fresh recovery point and writes \(plan.count) disabled copies to \(model.address).").smallText()
                        }
                    }
                case .staged:
                    heading("Ready for a timed test","timer","The \(plan.count) copies are disabled. The original \(plan.active) enabled rules are still in place. The test will turn on exactly those \(plan.active) copies and reload the filter.")
                    summary(plan.count,plan.active)
                    if let j = flow.journal {recoveryInfo(j)}
                    Notice(message:"New rules run before the matching originals. Use fresh connections to check management, DNS, internet access and traffic that should be blocked. A successful connection alone cannot prove every policy works.",icon:"exclamationmark.triangle.fill",tint:.amber)
                    loneCheck("I can test now and have independent recovery access.",$flow.confirmStart)
                case .trial:
                    heading(flow.testEnded || flow.seconds == 0 ? "Waiting for rollback":"Test new connections","timer","The original rules remain saved. Let the timer expire if anything looks wrong. mSense closes confirmation with ten seconds left.")
                    timerPanel
                    if !flow.testEnded && flow.seconds > 0 {
                        VStack(alignment:.leading,spacing:13) {
                            Toggle("I opened a new management connection.",isOn:$flow.consent.management)
                            Toggle("DNS, internet access and required services work.",isOn:$flow.consent.passed)
                            Toggle("Traffic that should be blocked is still blocked.",isOn:$flow.consent.blocked)
                            if !plan.marked.isEmpty {Toggle("I checked the service related to the old NAT reference.",isOn:$flow.consent.relatedTraffic)}
                        }.frame(maxWidth:.infinity,alignment:.leading).panel()
                        Text("Keeping the trial leaves both sets saved for further testing.").smallText()
                    } else {
                        Notice(message:"mSense will check the saved state after the timer. If access does not return, use the direct console and the recovery point below.",tint:.amber)
                        if let j = flow.journal {recoveryInfo(j)}
                    }
                case .waiting:
                    heading("Trial confirmed","checkmark.circle","The originals stay in place while mSense waits out the full rollback window. You can continue checking new connections.")
                    timerPanel
                    Notice(message:"mSense will recheck the rule order and all editor fields before showing the final switch. Nothing is removed automatically.")
                case .retire:
                    heading("Switch to native rules","arrow.left.arrow.right.square","The confirmed trial survived the rollback window. Check all affected networks and any scheduled policies before you retire the originals.")
                    Notice(message:"The switch removes all \(plan.count) original filter rules at once and reloads the firewall. Timed undo cannot bring them back. Use the recovery file or direct console if necessary. No NAT rules will be removed.",icon:"exclamationmark.triangle.fill",tint:.amber)
                    confirmationList(plan,final:true)
                    Text("Type MIGRATE \(plan.count) to confirm the full set.").fontWeight(.medium)
                    TextField("MIGRATE \(plan.count)",text:$flow.consent.phrase).modifier(PhraseInput()).inputStyle().id("phrase")
                case .installed:
                    heading("Verify the final reload","arrow.clockwise","The native rules are saved and the originals are absent. The reload was interrupted or its result is unknown. mSense can reload and verify without repeating the removal.")
                    summary(plan.count,plan.active)
                    loneCheck("Reload the verified filter and recheck access.",$flow.confirmStart)
                case .done:
                    heading(flow.demo ? "Rehearsal complete":"Your rules are ready","checkmark.shield.fill",flow.demo ? "Try editing and toggling these sample rules. Changes stay in demo mode." : "mSense verified all \(plan.count) saved rules and opened a new management connection. Recheck your services with fresh connections before ending the maintenance window.")
                    summary(plan.count,plan.active)
                    Notice(message:"" + (Touch.phone ? "Tap a rule to see and edit it." : "Click a rule to edit it.") + " Use its switch to review an enable or disable action, or choose New rule to add one.",icon:"cursorarrow.click.2",tint:.accent)
                    if let j = flow.journal {recoveryInfo(j)}
                default:EmptyView()
                }
            }
        }.checkStyle().lineSpacing(2)
    }
    func heading(_ name:String,_ icon:String,_ help:String) -> some View {
        HStack(alignment:.top,spacing:14) {
            IconBox(name:icon,size:Touch.size(42,48))
            VStack(alignment:.leading,spacing:7) {
                Text(name).titleFont(Touch.size(22,19))
                Text(help).font(.ui(13)).foregroundStyle(Color.dim).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
        }
    }
    func summary(_ count:Int,_ enabled:Int) -> some View {
        HStack(spacing:narrow ? 12:16) {
            ForEach([("Rules",count),("Enabled",enabled),("Disabled",count-enabled)],id:\.0) {pair in
                HStack(spacing:narrow ? 5:9) {
                    Text(String(pair.1)).titleFont(23)
                    Text(pair.0).smallText()
                    Spacer(minLength:0)
                }.lineLimit(1).minimumScaleFactor(0.8)
            }
        }.panel(14)
    }
    var timerPanel:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(flow.page == .trial ? "Rollback timer":"Verification in").fontWeight(.semibold)
                Spacer()
                Text("\(flow.seconds)s").font(.ui(24, .semibold, design: .rounded)).monospacedDigit()
            }
            GeometryReader { size in
                Capsule().fill(Color.hair).overlay(alignment:.leading) {
                    Capsule().fill(flow.seconds <= 10 && flow.page == .trial ? Color.amber:Color.accent)
                        .frame(width:size.size.width*min(1,CGFloat(flow.seconds)/(flow.page == .trial ? 60:70)))
                }
            }.frame(height:7).accessibilityHidden(true)
        }.panel()
    }
    func recoveryInfo(_ j:MigrationJournal) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Label("Independent recovery",systemImage:"lifepreserver").fontWeight(.semibold)
            Text("On the firewall’s local or VM console, choose 13) Restore a backup. Review the pre-migration entry and its differences before restoring. Console time may use a different time zone.").smallText().fixedSize(horizontal:false,vertical:true)
            Text(j.originalDate.formatted(date:.abbreviated,time:.standard) + " on " + thisDevice + "  ·  config-" + j.baseline + ".xml")
                .font(.ui(11.5, .medium, design: .monospaced)).textSelection(.enabled)
        }.frame(maxWidth:.infinity,alignment:.leading).panel(14)
    }
    /// One switch gets the same card as a list of them on a touch screen.
    @ViewBuilder func loneCheck(_ text:String,_ on:Binding<Bool>) -> some View {
        if Touch.on {Toggle(text,isOn:on).frame(maxWidth:.infinity,alignment:.leading).panel()} else {Toggle(text,isOn:on)}
    }
    func confirmationList(_ plan:MigrationPlan, final:Bool) -> some View {
        VStack(alignment:.leading,spacing:13) {
            Toggle("I can reach the direct console even if the network fails.",isOn:$flow.consent.console)
            Toggle("No pending changes or other administrators are editing this firewall.",isOn:$flow.consent.exclusive)
            Toggle(final ? "I tested fresh connections and verified the relevant schedules." : "I reviewed the order, schedules, addresses, ports and enabled states.",isOn:$flow.consent.reviewed)
            if !plan.marked.isEmpty {
                let numbers = plan.marked.map{"#"+String($0)}.joined(separator:", ")
                Toggle(final ? "I tested the traffic covered by \(numbers) independently." : "I reviewed \(numbers). The old NAT reference will be removed from this independent rule.",isOn:$flow.consent.relatedTraffic)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).panel()
    }
}

extension MigrationScreen {
    @ViewBuilder func revealButton(_ url:URL) -> some View {
        #if os(macOS)
            Button("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting([url])}.buttonStyle(Quiet())
        #else
            ShareLink(item:url).buttonStyle(Quiet())
        #endif
    }
    /// A new name every time, so an earlier recovery copy is never replaced.
    static func stamped(_ name:String,_ type:String) -> URL {
        let stamp = Date().formatted(.verbatim("\(year:.defaultDigits)-\(month:.twoDigits)-\(day:.twoDigits)-\(hour:.twoDigits(clock:.twentyFourHour,hourCycle:.zeroBased))\(minute:.twoDigits)\(second:.twoDigits)",timeZone:.current,calendar:Calendar(identifier:.gregorian)))
        return URL.documentsDirectory.appending(path:name+"-"+stamp+"."+type)
    }
    func saveBackup() {
        #if os(macOS)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "mSense-"+Date().formatted(.iso8601.year().month().day())+".harborbackup"
            panel.title = "Save encrypted recovery copy"
            panel.message = "Choose a private location. Keep your recovery password separately."
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK,let url = panel.url else {return}
        #else
            let url = Self.stamped("mSense","harborbackup")
        #endif
        let secret = password
        password = ""
        repeatPassword = ""
        Task {await flow.protect(model,to:url,password:secret)}
    }
    func picked(_ result:Result<URL,Error>) {
        do {
            selectedArchive = try result.get()
            flow.confirmStart = false
            flow.error = ""
            flow.result = ""
        } catch {flow.error = error.localizedDescription}
    }
    func saveXML() {
        guard let url = selectedArchive,flow.confirmStart else {return}
        #if os(macOS)
            let panel = NSSavePanel()
            panel.title = "Export unencrypted OPNsense configuration"
            panel.message = "Choose a new file on encrypted storage. Existing files will be left untouched."
            panel.nameFieldStringValue = "config-recovery.xml"
            guard panel.runModal() == .OK,let target = panel.url else {return}
        #else
            let target = Self.stamped("config-recovery","xml")
        #endif
        let secret = password
        password = ""
        flow.confirmStart = false
        flow.error = ""
        flow.result = ""
        flow.taskLabel = "Unlocking local recovery copy…"
        Task {
            defer {flow.taskLabel = ""}
            do {
                try await Task.detached(priority:.userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer {if scoped {url.stopAccessingSecurityScopedResource()}}
                    try RecoveryCopy.export(from:url,to:target,password:secret)
                    #if os(iOS)
                        do {
                            // Readable only while the device is unlocked, and never part of a device backup.
                            try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:target.path)
                            var file = target
                            var values = URLResourceValues()
                            values.isExcludedFromBackup = true
                            try file.setResourceValues(values)
                        } catch {
                            try? FileManager.default.removeItem(at:target)
                            throw error
                        }
                    #endif
                }.value
                if Touch.on {exported = target}
                flow.result = "Recovery XML exported. Keep this file private."
            } catch {flow.error = error.localizedDescription}
        }
    }
}

private struct PhraseInput:ViewModifier {
    func body(content:Content) -> some View {
        #if os(macOS)
            content
        #else
            content.autocorrectionDisabled().textInputAutocapitalization(.characters)
        #endif
    }
}
