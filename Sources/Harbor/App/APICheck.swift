import SwiftUI

/// Only read blank editor forms. A successful GET cannot establish write privileges.
struct APICheck: Identifiable, Sendable {
    let resource: Resource
    let result: AccessResult
    var status: String { result.state.rawValue }
    var message: String { result.message }
    var id: Resource { resource }
    var passed: Bool { message.isEmpty }

    static func read(_ resource: Resource, from client: PolicyClient) async throws -> Self {
        let path = resource.root + "/get" + resource.noun
        try Task.checkCancellation()
        do {
            _ = try await client.read(resource)
            return Self(resource: resource, result: AccessResult(nil, path: path))
        } catch {
            try Task.checkCancellation()
            return Self(resource: resource, result: AccessResult(error, path: path))
        }
    }

    static func report(_ results: [Self], firmware: String, mode: APIVersion) -> String {
        let version = OPNsenseVersion(parsing: firmware).map { "\($0.major).\($0.minor)" } ?? "Unknown"
        let header = [
            "OPNsense release family · " + version, "API mode · " + mode.rawValue,
            "Read-only editor checks. Write access was not tested.",
        ]
        return
            (header
            + results.map {
                // Only include fixed labels and route names. Network errors may contain private host names.
                [$0.resource.section.rawValue, $0.status, "GET /api/" + $0.resource.root + "/get" + $0.resource.noun]
                    .joined(separator: " · ")
            }).joined(separator: "\n")
    }
}

struct APICheckPanel: View {
    @Environment(Monitor.self) private var model
    @State private var expanded = false
    private var access: Permissions { model.permissions }
    private var results: [APICheck] { Resource.allCases.compactMap { access.editors[$0] } }
    private var report: String {
        let forms = APICheck.report(results, firmware: model.firmware, mode: model.profile.apiVersion)
        let pages = SectionID.network.compactMap { id in
            access.pages[id].map { id.rawValue + " · " + $0.state.rawValue }
        }
        let denied = Resource.allCases.compactMap {
            access.deniedWrites[$0] == nil ? nil : $0.section.rawValue + " · Write denied"
        }
        var lines = [forms, "Page reads"] + pages
        if let vpn = access.vpn { lines.append("WireGuard settings · " + vpn.state.rawValue) }
        if let firmware = access.firmware { lines.append("Firmware status · " + firmware.state.rawValue) }
        if model.readOnly { lines.append("Read-only mode is on") }
        return (lines + denied)
            .joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Adaptive {
                Text("API access").titleFont()
                Spacer()
                if access.running { ProgressView().controlSize(.small) }
                Button(access.running ? "Checking…" : "Refresh permissions", systemImage: "arrow.clockwise") {
                    model.startPermissions(manual: true)
                }.buttonStyle(Quiet()).disabled(access.running || model.writing)
            }
            Text(
                "Checks page reads and blank editor forms for the connected account. No changes are sent. Read access does not prove write access."
            )
            .smallText().fixedSize(horizontal: false, vertical: true)
            if model.readOnly {
                Notice(
                    message:
                        "Read-only mode is on. AI suggestions open as previews. Change this setting only if the account has write access.",
                    tint: .amber)
            }
            if !access.deniedWrites.isEmpty {
                Notice(message: "OPNsense denied a write. Affected editors are disabled.", tint: .amber)
                ForEach(Resource.allCases, id: \.self) { kind in
                    if let denial = access.deniedWrites[kind] {
                        Text(kind.section.rawValue + " · " + denial).smallText().textSelection(.enabled)
                    }
                }
                Button("Allow another attempt after correcting permissions") {
                    model.permissions.deniedWrites = [:]
                }.buttonStyle(.borderless).disabled(access.running || model.writing)
                Text("Clears the local write warning only. You still need to review and apply each change.").smallText()
            }
            ForEach(results) { check in
                row(check.resource.section.rawValue + " editor", check.result)
            }
            if let vpn = access.vpn { row("WireGuard settings", vpn) }
            if let firmware = access.firmware { row("Firmware status", firmware) }
            let blocked = access.pages.values.filter { $0.blocked }.count
            DisclosureGroup(
                blocked == 0 ? "Page permissions" : "Page permissions · \(blocked) restricted", isExpanded: $expanded
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("DHCP leases and VPN show whether at least one provider responded.").smallText()
                    ForEach(SectionID.network) { section in
                        if let result = access.pages[section] {
                            row(section.rawValue, result)
                        } else {
                            LabeledContent(section.rawValue, value: "Not checked")
                        }
                    }
                }.padding(.top, 6)
            }
            DisclosureGroup("Troubleshooting steps") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        "1. For an authentication error, check the firewall address, key and secret. Verify any changed certificate before accepting it."
                    )
                    Text(
                        "2. For access denied, check the account and its groups under System → Access → Users. Grant only the listed privileges you need."
                    )
                    Text(
                        "3. If reads work but saves fail, check System: Deny config write. Keep it for read-only accounts. Compare Change History details with the firewall logs and check pending changes before retrying."
                    )
                    Text(
                        "4. For unavailable features, check the firmware and API version setting. Try Automatic. For timeouts, verify connectivity and firewall load."
                    )
                    Text(
                        "5. Refresh permissions after making corrections. A write denial stays in place until you allow another attempt or reconnect."
                    )
                }.smallText().padding(.top, 6).textSelection(.enabled)
            }
            if let checked = access.checked {
                HStack {
                    Text("Checked " + checked.formatted(date: .abbreviated, time: .standard)).smallText()
                    Spacer()
                    Button("Copy report", systemImage: "doc.on.doc") { Clipboard.copy(report) }
                        .buttonStyle(.borderless).disabled(access.running)
                }
            }
        }.panel()
    }

    @ViewBuilder private func row(_ label: String, _ result: AccessResult) -> some View {
        Divider()
        HStack {
            Text(label)
            Spacer()
            Badge(title: result.state.rawValue, tone: result.state == .readable ? .lime : .amber)
        }
        if !result.message.isEmpty { Text(result.message).smallText().textSelection(.enabled) }
    }
}
