import SwiftUI

struct VPNView: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    @Environment(\.narrow) private var narrow
    var body: some View {
        if let state = model.vpn {
            if !model.vpnIssue.isEmpty {
                Notice(message: model.vpnIssue + " Showing the last successful reading.", icon: "exclamationmark.triangle.fill", tint: .amber)
            }
            if state.tunnels.isEmpty { welcome } else {
                if !state.enabled { switchedOff }
                ForEach(state.tunnels) { VPNCard(tunnel: $0) }
                more.disabled(model.vpnBlocked)
            }
            sessions
        } else if !model.vpnIssue.isEmpty {
            VStack(spacing: 0) {
                EmptyCard(
                    image: "lock.shield", title: "Couldn’t read the VPN settings",
                    hint: model.vpnIssue.contains("WireGuard")
                        ? model.vpnIssue : model.vpnIssue + " The API user needs access to VPN: WireGuard.")
                Button("Try again") { Task { await model.readVPN() } }.buttonStyle(Quiet()).padding(.bottom, 24)
            }.panel()
        } else {
            LoadingRows()
        }
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            option(
                "house.and.flag", .accent, "Reach home from anywhere",
                "Connect your phone or laptop to your own network over a private WireGuard VPN. mSense sets it up and gives each device a QR code to scan.",
                "Set up VPN", primary: true
            ) { ui.sheet = .vpn(.create) }.disabled(model.vpnBlocked)
            option(
                "globe", .iris, "Connect to a VPN service or another site",
                "Use the WireGuard file from your VPN provider, office or another firewall.", "Import file",
                primary: false
            ) { ui.sheet = .vpn(.bringIn) }.disabled(model.vpnBlocked)
            option(
                "macwindow", .dim, "OpenVPN or IPsec", "These need certificates and more settings. Set them up in the OPNsense console.",
                "Open console", primary: false) { ui.console("/ui/openvpn/instances") }
        }
    }
    private func option(_ icon: String, _ tint: Color, _ title: String, _ text: String, _ action: String, primary: Bool, run: @escaping () -> Void) -> some View {
        Adaptive(spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                IconBox(name: icon, tint: tint, size: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).titleFont(15)
                    Text(text).smallText().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Group {
                if primary { Button(action, action: run).buttonStyle(Primary()) } else { Button(action, action: run).buttonStyle(Quiet()) }
            }.wideOnPhone().environment(\.tall, narrow)
        }.panel()
    }
    private var switchedOff: some View {
        Adaptive {
            Notice(message: "WireGuard is turned off, so none of these VPNs are running.", icon: "power", tint: .amber)
            Button("Turn on") {
                Task {
                    do {
                        try await model.changeVPN("WireGuard turned on", model.address, demo: { $0.enabled = true }) {
                            try await $0.turnOn()
                            try await $0.apply()
                        }
                    } catch { model.vpnIssue = error.localizedDescription }
                }
            }.buttonStyle(Quiet()).wideOnPhone().disabled(model.writing || model.vpnBlocked)
        }
    }
    private var more: some View {
        ActionBar {
            Button("New VPN", systemImage: "plus") { ui.sheet = .vpn(.create) }.buttonStyle(Quiet())
            Button("Import file", systemImage: "square.and.arrow.down") { ui.sheet = .vpn(.bringIn) }.buttonStyle(Quiet())
            RowSpacer()
        }
    }
    /// OpenVPN has no native editor, but its connections still belong here.
    @ViewBuilder private var sessions: some View {
        let list = (model.rows[.tunnels] ?? []).filter { $0["provider"] == "OpenVPN" }
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("OpenVPN").titleFont()
                ForEach(list.indices, id: \.self) { i in
                    if i > 0 { Divider() }
                    let state = SectionID.tunnels.status(list[i])
                    HStack(spacing: 14) {
                        IconBox(name: "lock.shield")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(SectionID.tunnels.title(list[i])).fontWeight(.semibold).lineLimit(1)
                            Text(SectionID.tunnels.middle(list[i]).0).smallText().lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Badge(title: state.0, tone: state.1, icon: "circle.fill")
                    }
                }
            }.panel()
        }
    }
}

private struct VPNCard: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    @Environment(\.narrow) private var narrow
    @State private var issue = ""
    @State private var removing: Removal?
    let tunnel: VPNTunnel
    private struct Removal: Identifiable {
        var peer: VPNPeer?
        var id: String { peer?.id ?? "tunnel" }
    }
    private var running: Bool { tunnel.enabled && model.vpn?.enabled == true }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                IconBox(name: tunnel.outgoing ? "globe" : "lock.shield", tint: running ? .lime : .dim, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tunnel.name).titleFont(16).lineLimit(1)
                    Text(facts).smallText().lineLimit(2)
                }
                Spacer(minLength: 8)
                if !narrow { Badge(title: running ? (tunnel.up || !model.live ? "Running" : "Starting") : "Off", tone: running ? .lime : .dim, icon: "circle.fill") }
                Menu {
                    if !tunnel.outgoing { Button("Add device", systemImage: "plus") { ui.sheet = .vpn(.device(tunnel)) } }
                    Button("Edit", systemImage: "pencil") { ui.sheet = .vpn(.edit(tunnel)) }
                    Button(tunnel.enabled ? "Turn off" : "Turn on", systemImage: "power") { toggle() }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { removing = Removal() }
                } label: {
                    Image(systemName: "ellipsis").accessibilityLabel("VPN actions")
                }.menuIndicator(.hidden).menuGlass(round: true).fixedSize()
            }
            if !issue.isEmpty { Notice(message: issue, icon: "exclamationmark.triangle.fill", tint: .coral) }
            if !tunnel.outgoing && tunnel.enabled { steps }
            Divider()
            HStack {
                Text(tunnel.outgoing ? "Connections" : "Devices").titleFont()
                Spacer()
                if !tunnel.outgoing {
                    Button("Add device", systemImage: "plus") { ui.sheet = .vpn(.device(tunnel)) }.buttonStyle(Quiet())
                        .disabled(model.writing || model.vpnBlocked)
                }
            }
            if tunnel.peers.isEmpty {
                Text("No devices yet. Add your phone or laptop to get its QR code.").smallText()
            }
            ForEach(tunnel.peers) { peer in
                if peer.id != tunnel.peers.first?.id { Divider().padding(.leading, 50) }
                line(peer)
            }
        }.panel().disabled(model.writing || model.vpnBlocked)
            .alert(
                removing?.peer.map { "Remove “\($0.name)”?" } ?? "Delete “\(tunnel.name)”?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
            ) { item in
                Button("Cancel", role: .cancel) {}
                Button(item.peer == nil ? "Delete" : "Remove", role: .destructive) { remove(item.peer) }
            } message: { item in
                Text(
                    item.peer == nil
                        ? "The VPN and its \(tunnel.peers.count == 1 ? "device" : "\(tunnel.peers.count) devices") stop working. If you’re connected through it now, you’ll lose access. This can’t be undone."
                        : "It can’t connect anymore. To use it again you need to add it as a new device.")
            }
    }
    private var facts: String {
        var parts: [String] = []
        if let network = tunnel.addresses.first { parts.append(network) }
        if !tunnel.port.isEmpty { parts.append("Port " + tunnel.port) }
        if narrow && !running { parts.insert("Off", at: 0) }
        return parts.joined(separator: " · ")
    }
    /// What the firewall still blocks. Hidden once everything is in place.
    @ViewBuilder private var steps: some View {
        let all = Monitor.VPNStep.allCases.map { ($0, model.isDone($0, tunnel)) }
        // Once the VPN works, only the optional step is left to mention.
        let needed = all.contains { $0.0 != .internet && !$0.1 }
        let list = needed ? all : all.filter { !$0.1 }
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if needed { Text("Let the firewall allow it").fontWeight(.semibold) }
                ForEach(list.indices, id: \.self) { i in
                    let (step, done) = list[i]
                    HStack(spacing: 12) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.ui(16)).foregroundStyle(done ? Color.lime : Color.dim)
                            .accessibilityLabel(done ? "Done" : "To do")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title(step)).font(.ui(13, .medium))
                            if !done { Text(note(step)).smallText().fixedSize(horizontal: false, vertical: true) }
                        }
                        Spacer(minLength: 8)
                        if !done { Button("Review") { ui.edit(model.request(step, tunnel)) }.buttonStyle(Quiet()).fixedSize() }
                    }
                }
            }.padding(14).background(Color.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
    private func title(_ step: Monitor.VPNStep) -> String {
        switch step {
        case .port: "Accept connections from the internet"
        case .access: "Let VPN devices reach your network"
        case .internet: "Let VPN devices use your internet"
        }
    }
    private func note(_ step: Monitor.VPNStep) -> String {
        switch step {
        case .port: "Opens port \(tunnel.port) for the VPN only."
        case .access: "Adds a rule for traffic from the VPN."
        case .internet: "Optional. Needed for devices that send all their traffic home."
        }
    }
    private func line(_ peer: VPNPeer) -> some View {
        HStack(spacing: 14) {
            IconBox(name: peer.host.isEmpty ? ResourcesList.deviceIcon(["hostname": peer.name]) : "network", tint: !peer.enabled ? .dim : peer.status == .online ? .lime : .ice)
            VStack(alignment: .leading, spacing: 3) {
                Text(peer.name).fontWeight(.semibold).lineLimit(1)
                Text((peer.host.isEmpty ? peer.addresses.first ?? "" : peer.host) + " · " + peer.summary).smallText().lineLimit(1)
            }
            Spacer(minLength: 8)
            if !narrow && peer.received + peer.sent > 0 {
                Text("↓ " + Format.bytes(String(peer.received)) + "   ↑ " + Format.bytes(String(peer.sent))).smallText().monospacedDigit()
            }
            Menu {
                Button("Rename", systemImage: "pencil") { ui.sheet = .vpn(.rename(tunnel, peer)) }
                Button(peer.enabled ? "Turn off" : "Turn on", systemImage: "power") { toggle(peer) }
                Divider()
                Button("Remove", systemImage: "trash", role: .destructive) { removing = Removal(peer: peer) }
            } label: {
                Image(systemName: "ellipsis").frame(width: Touch.size(26, 40), height: Touch.size(26, 40)).contentShape(Rectangle())
                    .accessibilityLabel("Actions for " + peer.name)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.opacity(peer.enabled ? 1 : 0.6)
    }
    private func run(_ title: String, _ details: String, demo: @escaping (inout VPNState) -> Void, _ work: @escaping (VPNClient) async throws -> Void) {
        issue = ""
        Task {
            do { try await model.changeVPN(title, details, demo: demo, work) } catch { issue = error.localizedDescription }
        }
    }
    private func toggle() {
        let on = !tunnel.enabled
        run((on ? "Turned on " : "Turned off ") + tunnel.name, "WireGuard VPN") { state in
            if let i = state.tunnels.firstIndex(where: { $0.id == tunnel.id }) { state.tunnels[i].enabled = on }
        } _: { client in
            try await client.change(tunnel: tunnel.id, ["enabled": on ? "1" : "0"])
            try await client.apply()
        }
    }
    private func toggle(_ peer: VPNPeer) {
        let on = !peer.enabled
        let links = model.links(peer)
        run((on ? "Turned on " : "Turned off ") + peer.name, "Device of " + tunnel.name) { state in
            state.edit(peer.id) { $0.enabled = on }
        } _: { client in
            try await client.change(peer: peer.id, tunnels: links, ["enabled": on ? "1" : "0"])
            try await client.apply()
        }
    }
    private func remove(_ peer: VPNPeer?) {
        if let peer {
            run("Removed " + peer.name, "Device of " + tunnel.name) { state in
                for i in state.tunnels.indices { state.tunnels[i].peers.removeAll { $0.id == peer.id } }
            } _: { client in
                try await client.remove(peer: peer.id)
                try await client.apply()
            }
        } else {
            // Devices that also belong to another VPN stay.
            let own = tunnel.peers.filter { model.links($0) == [tunnel.id] }.map(\.id)
            run("Deleted " + tunnel.name, "WireGuard VPN") { $0.tunnels.removeAll { $0.id == tunnel.id } } _: { client in
                try await client.remove(tunnel: tunnel.id)
                for id in own { try await client.remove(peer: id) }
                try await client.apply()
            }
        }
    }
}
extension VPNState {
    mutating func edit(_ peer: String, _ change: (inout VPNPeer) -> Void) {
        for i in tunnels.indices { for j in tunnels[i].peers.indices where tunnels[i].peers[j].id == peer { change(&tunnels[i].peers[j]) } }
    }
}
extension Monitor {
    func links(_ peer: VPNPeer) -> [String] { (vpn?.tunnels ?? []).filter { $0.peers.contains { $0.id == peer.id } }.map(\.id) }
}
