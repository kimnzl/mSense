import SwiftUI

// Written by AppStore/pages.py, which also makes the web page. Change the text there.
struct PrivacySheet: View {
    @Environment(Workspace.self) private var ui
    static let updated = "29 December 2026"
    static let intro = "mSense does not collect any data. It is a remote control for your own OPNsense firewall. There is no mSense account and no mSense server, and the developer receives none of your data."
    static let parts: [(title: String, text: String)] = [
        ("What stays on your device",
            "Your firewall’s address, API key and secret are kept in the Keychain of your device. Settings and Ask AI conversations are kept in the app’s own storage, with up to 100 conversations for each firewall. The latest 200 change results per firewall can include network addresses, configuration values and errors. Change history and conversations are left out of device backups."),
        ("Your firewall",
            "The app talks directly to the firewall you enter. It reads its state, and changes settings only when you confirm a change. Opening the OPNsense Console shows your firewall’s own web interface."),
        ("Widgets and alerts",
            "Widgets, and alerts if you turn them on, read the state of your firewall directly from your device while the app is closed. The last state, a day of traffic totals and, for alerts about new devices, the names and addresses of devices on your network are kept on your device only. Alerts are made on your device. No server takes part."),
        ("Ask AI",
            "Ask AI is optional and sends nothing until you set it up and agree. With each question, the app sends your question, the conversation, and a copy of your firewall settings to the AI you chose: rules, aliases, NAT and DNS entries, speed limits, the state of your network, and the names and local addresses of your devices. The live log, DHCP leases and daily traffic totals are sent only when a question needs them. Your API key and secret, passwords and VPN keys are never sent. The provider or server you choose handles this data under its own privacy policy, so choose one you trust to protect it."),
        ("Your Mac",
            "If you pair an iPhone or iPad with mSense on your Mac, questions travel to that Mac over an encrypted connection, and the Mac passes them to the AI you chose. The Mac holds an answer in memory for up to 30 minutes, so your device can fetch it after a lost connection. Pairing also copies the address, API key and secret of each firewall from the Mac to your device over the same connection, so you don’t have to enter them again. Removing the pairing doesn’t delete that login. Forget firewall does."),
        ("Camera and local network",
            "The camera is used only to scan the pairing code. No picture is saved or sent. Local network access is used to reach your firewall, your Mac and your own AI model."),
        ("No data collection, no tracking",
            "The app has no analytics, no advertising and no third-party code. If you choose to share diagnostics with developers in your device’s settings, Apple may send the developer anonymous crash reports."),
        ("Deleting your data",
            "Forget firewall in Settings deletes the saved login, the state kept for widgets and alerts, change history and the conversations about that firewall. Remove Mac in Ask AI deletes the pairing. You can delete single conversations at any time. To stop using an AI, choose another one or stop asking questions: nothing is sent without a question. To delete what an AI provider has already received, contact that provider."),
        ("Contact",
            "Ask privacy questions through the mSense support page. If this policy changes, the new version appears here with a new date."),
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !Touch.on {
                HStack {
                    Text("Privacy policy").titleFont(20)
                    Spacer()
                    Button("Done") { ui.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
                }
            }
            Text(Self.intro).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            ForEach(Self.parts, id: \.title) { part in
                VStack(alignment: .leading, spacing: 5) {
                    Text(part.title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    Text(part.text).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Last updated: " + Self.updated).smallText()
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            .sheetFit(560, padding: 26, height: 760).sheetBar("Privacy policy") { ui.sheet = nil }
    }
}
