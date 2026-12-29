import SwiftUI

struct Review: View {
    @Environment(Monitor.self) var model
    let change: Change
    let timed: Bool
    @Binding var confirmed: Bool
    @Environment(\.narrow) private var narrow
    private func value(_ key: String, in row: Row) -> String {
        if change.resource == .forward && key == "disabled" {
            return row.isEnabled ? "Enabled" : "Disabled"
        }
        return change.schema.label(key, row[key] ?? "")
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    if !narrow { Badge(title: change.headline, tone: change.intent == .remove ? .coral : .accent) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(change.title).titleFont(narrow ? 19 : 17).textSelection(.enabled)
                        if narrow {
                            Text(change.headline).font(.ui(12, .medium))
                                .foregroundStyle(change.intent == .remove ? Color.coral : Color.dim)
                        }
                    }
                    Spacer()
                    if change.intent != .remove {
                        Badge(
                            title: change.fields.isEnabled ? "Enabled" : "Disabled",
                            tone: change.fields.isEnabled ? .lime : .dim)
                    }
                }
                if change.resource == .rule { RuleSentence(change: change) }
                if timed {
                    Notice(
                        message:
                            "You’ll have up to 60 seconds to confirm. OPNsense will attempt to restore the previous filter configuration if you don’t keep the change. Avoid simultaneous edits.",
                        icon: "clock.arrow.circlepath", tint: .accent)
                }
                if timed && model.live && model.managed.isEmpty && change.intent.creating {
                    Notice(
                        message:
                            "For your first native rule, save it disabled first. If no filter configuration exists yet, the firewall may not be able to restore it.",
                        icon: "exclamationmark.triangle.fill", tint: .amber)
                }
                if model.live {
                    Text(
                        change.resource == .host
                            ? "Applying reloads Unbound, including other pending DNS edits."
                            : change.resource == .blocklist
                            ? "Applying downloads the lists and updates Unbound. This can take a minute or two."
                            : "Applying reloads the filter and may activate other pending changes. Keep an alternative way to reach the firewall."
                    ).smallText().fixedSize(horizontal: false, vertical: true)
                    if !timed {
                        Toggle("I understand this change applies immediately without timed rollback.", isOn: $confirmed)
                            .font(.ui(13, .medium)).foregroundStyle(Color.amber)
                    }
                }
                if let warning = change.orderWarning(among: model.managed) {
                    Notice(message: warning, icon: "exclamationmark.triangle.fill", tint: .amber)
                }
                ForEach(change.warnings, id: \.self) { text in
                    Notice(message: text, icon: "exclamationmark.triangle.fill", tint: .amber)
                }
                if change.intent != .remove {
                    VStack(alignment: .leading, spacing: 12) {
                        if !narrow { HStack {
                            Text("Field").frame(width: 154, alignment: .leading)
                            if !change.intent.creating {
                                Text("Current").frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text("Proposed").frame(maxWidth: .infinity, alignment: .leading)
                        }.eyebrow() }
                        ForEach(change.displayKeys, id: \.self) { key in
                            let state = change.resource == .forward && key == "disabled"
                            if !narrow || key != change.displayKeys.first { Divider() }
                            if narrow {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(state ? "State" : FormSchema.title(key, in: change.resource)).smallText()
                                    let new = value(key, in: change.fields)
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        if !change.intent.creating {
                                            let old = value(key, in: change.original)
                                            Text(old.isEmpty ? "Empty" : old).foregroundStyle(Color.dim)
                                            Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(Color.dim)
                                        }
                                        Text(new.isEmpty ? "Empty" : new).fontWeight(.medium).foregroundStyle(Color.accent)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            } else { HStack(alignment: .top) {
                                Text(state ? "State" : FormSchema.title(key, in: change.resource)).foregroundStyle(Color.dim).frame(
                                    width: 154, alignment: .leading)
                                if !change.intent.creating {
                                    Text(value(key, in: change.original)).frame(
                                        maxWidth: .infinity, alignment: .leading)
                                }
                                Text(value(key, in: change.fields)).foregroundStyle(Color.accent)
                                    .fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                            }.textSelection(.enabled) }
                        }
                    }.panel(16)
                }
            }.padding(narrow ? 16 : 22)
        }
    }
}
