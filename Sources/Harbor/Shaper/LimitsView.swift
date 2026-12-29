import SwiftUI

struct LimitsView: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    var body: some View {
        if let state = model.shaper {
            if !model.shaperIssue.isEmpty {
                Notice(message: model.shaperIssue + " Showing the last successful reading.", icon: "exclamationmark.triangle.fill", tint: .amber)
            }
            if state.limits.isEmpty { welcome } else { list(state) }
            if !state.foreign.isEmpty { console(state.foreign.count) }
        } else if !model.shaperIssue.isEmpty {
            VStack(spacing: 0) {
                EmptyCard(
                    image: SectionID.limits.icon, title: "Couldn’t read the traffic shaper",
                    hint: model.shaperIssue + " The API user needs the privilege Firewall: Shaper.")
                Button("Try again") { Task { await model.readLimits() } }.buttonStyle(Quiet()).padding(.bottom, 24)
            }.panel()
        } else {
            LoadingRows()
        }
    }
    private var welcome: some View {
        VStack(spacing: 0) {
            EmptyCard(
                image: SectionID.limits.icon, title: "No speed limits",
                hint: "Keep one device from using up your whole connection. Set how fast it may download and upload.")
            Button("New speed limit", systemImage: "plus") { ui.sheet = .limit(LimitRequest()) }.buttonStyle(Primary()).disabled(model.readOnly).padding(.bottom, 24)
        }.panel()
    }
    private func list(_ state: ShaperState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                ForEach(state.limits) { limit in
                    if limit.id != state.limits.first?.id { Divider().padding(.leading, Touch.rowText).padding(.trailing, 16) }
                    LimitRow(limit: limit, rival: state.rival(of: limit))
                }
            }.padding(.vertical, 6).panel(0)
            Text("A limit follows the device’s address and slows everything it sends or receives through the firewall. Traffic within its own network isn’t slowed.")
                .smallText().fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
        }
    }
    private func console(_ count: Int) -> some View {
        Adaptive(spacing: 14) {
            HStack(spacing: 14) {
                IconBox(name: "macwindow", tint: .dim)
                VStack(alignment: .leading, spacing: 3) {
                    Text(count == 1 ? "1 other shaper rule" : "\(count) other shaper rules").fontWeight(.semibold)
                    Text("Made in the OPNsense console. mSense leaves these alone.").smallText().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Button("Open console") { ui.console("/ui/trafficshaper#rules") }.buttonStyle(Quiet()).wideOnPhone()
        }.panel()
    }
}

private struct LimitRow: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    @Environment(\.narrow) private var narrow
    let limit: SpeedLimit
    let rival: ShaperState.Foreign?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button { ui.sheet = .limit(LimitRequest(.edit, limit)) } label: {
                    HStack(spacing: 14) {
                        IconBox(name: ResourcesList.deviceIcon(["hostname": limit.name]), tint: limit.enabled ? .ice : .dim)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(limit.name).fontWeight(.semibold).lineLimit(1)
                            Text(limit.name == limit.address ? model.displayInterface(limit.interface) : limit.address).monospacedDigit().smallText().lineLimit(1)
                            if narrow { speeds.padding(.top, 1) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if !narrow { speeds.frame(maxWidth: .infinity, alignment: .leading) }
                        if !narrow || !limit.enabled {
                            Badge(title: limit.enabled ? "On" : "Paused", tone: limit.enabled ? .lime : .dim, icon: limit.enabled ? "circle.fill" : nil)
                                .frame(width: narrow ? nil : 80, alignment: .trailing)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Edits this speed limit")
                Menu { actions } label: { Image(systemName: "ellipsis").accessibilityLabel("Speed limit actions") }
                    .menuIndicator(.hidden).menuGlass(round: true).fixedSize()
            }
            if let rival, limit.enabled {
                Notice(
                    message: "The console rule “\(rival.name)” comes first, so this limit may have no effect. Change the order in the console.",
                    icon: "exclamationmark.triangle.fill", tint: .amber)
            }
        }.padding(.horizontal, 16).padding(.vertical, 12).contextMenu { actions }.disabled(model.writing || model.readOnly)
    }
    private var speeds: some View {
        HStack(spacing: 14) {
            if let rate = limit.down { speed("arrow.down", rate, "Download") }
            if let rate = limit.up { speed("arrow.up", rate, "Upload") }
        }.opacity(limit.enabled ? 1 : 0.55)
    }
    private func speed(_ icon: String, _ rate: Int, _ label: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.ui(11, .semibold)).foregroundStyle(Color.dim)
            Text(Speed.text(rate)).fontWeight(.medium).monospacedDigit().lineLimit(1)
        }.accessibilityElement(children: .ignore).accessibilityLabel(label + " " + Speed.text(rate))
    }
    @ViewBuilder private var actions: some View {
        Button("Edit", systemImage: "pencil") { ui.sheet = .limit(LimitRequest(.edit, limit)) }
        Button(limit.enabled ? "Pause" : "Resume", systemImage: limit.enabled ? "pause" : "play") {
            ui.sheet = .limit(LimitRequest(limit.enabled ? .pause : .resume, limit))
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { ui.sheet = .limit(LimitRequest(.remove, limit)) }
    }
}

struct LimitSheet: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    let request: LimitRequest
    @State private var address: String
    @State private var down: String
    @State private var up: String
    @State private var issue = ""
    @State private var busy = false
    init(request: LimitRequest) {
        self.request = request
        _address = State(initialValue: request.address)
        _down = State(initialValue: Speed.field(request.down))
        _up = State(initialValue: Speed.field(request.up))
    }
    private var fields: Bool { [.add, .edit].contains(request.task) }
    private var name: String { request.name.isEmpty ? model.deviceName(address.clean) : request.name }
    private var button: String {
        switch request.task {
        case .add, .edit: "Apply limit"
        case .pause: "Pause limit"
        case .resume: "Resume limit"
        case .remove: "Delete limit"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !Touch.on {
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.headline).titleFont(20)
                    Text(model.address).smallText()
                }
            }
            if let reason = request.proposed { Notice(message: "Suggested by AI. " + reason, icon: "sparkle", tint: .amber) }
            if request.task == .add && request.address.isEmpty { picker } else { device }
            if fields {
                HStack(alignment: .top, spacing: 14) {
                    speed("Download", "arrow.down", $down)
                    speed("Upload", "arrow.up", $up)
                }
                Text("Leave a field empty for no limit. Give the device a fixed address in OPNsense, as the limit stays with the address.")
                    .smallText().fixedSize(horizontal: false, vertical: true)
                if let place, model.hasIPv6(place) {
                    Notice(message: "This network also uses IPv6. The limit covers the device’s IPv4 traffic only, so IPv6 connections stay at full speed.")
                }
            } else {
                Text(explanation).fixedSize(horizontal: false, vertical: true)
            }
            if !issue.isEmpty { Notice(message: issue, icon: "exclamationmark.triangle.fill", tint: .coral) }
            ActionBar {
                if busy { ProgressView().controlSize(.small) }
                RowSpacer()
                if !Touch.on { Button("Cancel") { ui.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(Quiet()) }
                Button(button) { Task { await run() } }.keyboardShortcut(.defaultAction).buttonStyle(Primary(danger: request.task == .remove))
                    .disabled(model.readOnly || (fields && (address.clean.isEmpty || down.clean.isEmpty && up.clean.isEmpty)))
            }
        }.disabled(busy).sheetFit(460, padding: 24, height: 560, short: !fields)
            .sheetBar(request.headline, model.address, closable: !busy) { ui.sheet = nil }
            .interactiveDismissDisabled(busy)
    }
    private var place: String? {
        model.limit(address.clean)?.interface ?? (try? model.home(of: address.clean))?["identifier"]
    }
    private var explanation: String {
        switch request.task {
        case .pause: "The device gets full speed again. The limit stays saved, so you can resume it at any time."
        case .resume: "The limit applies again: " + SpeedLimit.summary(request.down, request.up) + "."
        default: "The device gets full speed again. mSense removes the pipe and the rule it made for this limit."
        }
    }
    private var device: some View {
        HStack(spacing: 14) {
            IconBox(name: ResourcesList.deviceIcon(["hostname": name]), tint: .ice, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).titleFont(16).lineLimit(1)
                Text(name == address ? "Address" : address).monospacedDigit().smallText()
            }
            Spacer(minLength: 0)
        }
    }
    /// Known devices that have no limit yet.
    private var choices: [(name: String, address: String)] {
        var seen = Set((model.shaper?.limits ?? []).map(\.address))
        return [(SectionID.devices, "ip"), (.leases, "address")].flatMap { section, key in (model.rows[section] ?? []).map { ($0, key) } }
            .compactMap { row, key in
                guard let address = row[key], (try? model.home(of: address)) != nil, seen.insert(address).inserted else { return nil }
                return (model.deviceName(address), address)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private var picker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Device").font(.ui(13, .medium))
            HStack(spacing: 10) {
                TextField("Device address", text: $address, prompt: Text("192.168.1.50").foregroundStyle(Color.dim)).inputStyle().technical().accessibilityLabel("Device address")
                Menu {
                    ForEach(choices, id: \.address) { item in
                        Button(item.name == item.address ? item.address : item.name + " · " + item.address) { address = item.address }
                    }
                } label: { Text("Choose") }.menuGlass(round: false).fixedSize().disabled(choices.isEmpty)
            }
            Text(name == address.clean ? "Choose a device or enter its address." : name).smallText()
        }
    }
    private func speed(_ label: String, _ icon: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(label, systemImage: icon).font(.ui(13, .medium))
            HStack(spacing: 8) {
                TextField(label, text: value, prompt: Text("No limit").foregroundStyle(Color.dim)).textFieldStyle(.plain).monospacedDigit()
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    .accessibilityLabel(label + " in megabits per second")
                Text("Mbit/s").smallText().accessibilityHidden(true)
            }.padding(.horizontal, Touch.size(10, 13)).frame(minHeight: Touch.size(34, 44)).fieldSurface(Color.soft.opacity(0.75))
        }.frame(maxWidth: .infinity)
    }
    private func run() async {
        guard !busy else { return }
        issue = ""
        busy = true
        defer { busy = false }
        do {
            var order = request
            order.address = address.clean
            order.name = name
            if fields { (order.down, order.up) = (try Speed.parse(down), try Speed.parse(up)) }
            try await model.run(order)
            ui.sheet = nil
        } catch { issue = error.localizedDescription }
    }
}
