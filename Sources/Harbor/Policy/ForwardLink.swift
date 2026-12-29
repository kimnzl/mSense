import SwiftUI

/// Register rule (pass=rule) has one writable owner. The automatic filter
/// entry has no stable parent UUID and disappears while the forward is off.
struct ForwardLink {
    let forward: Row
    init?(_ row: Row) {
        guard row["pass"] == "rule", Resource.forward.editable(row) else { return nil }
        forward = row
    }

    static func targetPort(_ row: Row) -> String {
        let port = row.firstValue("destination.port")
        let local = row.firstValue("local-port")
        guard !local.isEmpty else { return port }
        let bounds = port.split(separator: "-")
        if bounds.count == 2, let from = UInt16(bounds[0]), let to = UInt16(bounds[1]),
            let start = UInt16(local), to > from
        {
            return local + "-" + String(Int(start) + Int(to) - Int(from))
        }
        return local
    }

    var rule: Row {
        [
            "uuid": "forward-" + forward.firstValue("uuid"), "is_automatic": "1",
            "description": Resource.forward.title(forward), "action": "pass", "direction": "in",
            "interface": forward.firstValue("interface"), "protocol": forward.firstValue("protocol"),
            "ipprotocol": forward.firstValue("ipprotocol"), "enabled": forward.isEnabled ? "1" : "0",
            "source_net": forward.firstValue("source.network", fallback: "any"),
            "source_port": forward.firstValue("source.port"), "source_not": forward.firstValue("source.not"),
            "destination_net": forward.firstValue("target"), "destination_port": Self.targetPort(forward),
            "log": forward.firstValue("log"),
        ]
    }

    // Only annotate a live automatic row when it uniquely matches the DNAT
    // priority and translated tuple. Never infer a link to a manual rule.
    func matches(_ row: Row) -> Bool {
        guard forward.isEnabled, row.origin == .automatic, row.isEnabled,
            row.firstValue("sort_order").hasPrefix("500000."), row.firstValue("action", fallback: "pass") == "pass",
            row.firstValue("description", "descr") == forward.firstValue("descr", "description"),
            row.flag("source_not") == forward.flag("source.not")
        else { return false }
        let expected = rule
        return [
            "interface", "ipprotocol", "protocol", "source_net", "source_port", "destination_net", "destination_port",
        ].allSatisfy { key in
            let fallback = key == "source_net" ? "any" : ""
            return row.firstValue(key, fallback: fallback).lowercased()
                == expected.firstValue(key, fallback: fallback).lowercased()
        }
    }

    static func list(_ rules: [Row], forwards: [Row], activeOnly: Bool) -> [Row] {
        let links = forwards.compactMap(Self.init)
        guard !links.isEmpty else { return rules }
        let byTarget = Dictionary(grouping: links) { $0.forward.firstValue("target").lowercased() }
        var represented = Set<String>()
        var list = rules.map { row in
            guard row.origin == .automatic, row.firstValue("sort_order").hasPrefix("500000.") else { return row }
            let candidates = byTarget[row.firstValue("destination_net").lowercased()] ?? []
            let matches = candidates.filter { $0.matches(row) }
            guard matches.count == 1, let link = matches.first, let id = link.rule["uuid"],
                represented.insert(id).inserted
            else { return row }
            var result = row
            result["uuid"] = id
            result["description"] = link.rule["description"]
            result["action"] = "pass"
            return result
        }
        if !activeOnly {
            for link in links {
                let rule = link.rule
                if !represented.contains(rule.firstValue("uuid")) { list.append(rule) }
            }
        }
        return list
    }
}

extension Monitor {
    func linkedForward(_ rule: Row) -> Row? {
        guard rule.origin == .automatic, let id = rule["uuid"], id.hasPrefix("forward-"), !pageBlocked(.nat) else {
            return nil
        }
        return rows[.nat]?.first { row in
            row["uuid"] == String(id.dropFirst(8)) && ForwardLink(row) != nil
        }
    }
}

extension Change {
    var linkedWarning: String? {
        guard resource == .forward else { return nil }
        let wasLinked = !intent.creating && original["pass"] == "rule"
        let linked = intent != .remove && fields["pass"] == "rule"
        guard linked || wasLinked else { return nil }
        if intent == .remove { return "Deleting this port forward also removes its linked firewall rule." }
        if !linked { return "Changing the filter association removes the linked firewall rule." }
        if fields.isEnabled {
            return !wasLinked || !original.isEnabled
                ? "Enabling this port forward also enables its linked firewall rule. Matching traffic can reach the target."
                : "This change also updates the linked firewall rule. Matching traffic can reach the target."
        }
        return wasLinked && original.isEnabled
            ? "Disabling this port forward also disables its linked firewall rule. New connections may stop working."
            : "The port forward and its linked firewall rule will both be disabled."
    }
}

struct ForwardDetails: View {
    @Environment(Monitor.self) private var model
    let row: Row
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(Resource.forward.title(row), systemImage: "link").fontWeight(.semibold)
            Text(
                [
                    model.displayInterface(row.ruleInterface), row.family,
                    row.firstValue("protocol", fallback: "any").uppercased(),
                ].joined(separator: " · "))
            Text(
                "Port forward · " + (row.flag("destination.not") ? "Except " : "")
                    + model.displayEndpoint(row, "destination") + " → " + target)
            Text(
                "Firewall rule · Pass " + (row.flag("source.not") ? "except " : "")
                    + model.displayEndpoint(row, "source") + " → " + target)
        }.font(.ui(13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    var target: String {
        model.displayEndpoint(
            [
                "destination_net": row.firstValue("target", fallback: "Unknown"),
                "destination_port": ForwardLink.targetPort(row),
            ], "destination")
    }
}

struct ForwardToggle: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    let row: Row
    var body: some View {
        Toggle(
            "Enabled",
            isOn: Binding(
                get: { row.isEnabled },
                set: { on in
                    ui.edit(EditRequest(resource: .forward, intent: on ? .enable : .disable, row: row))
                })
        ).toggleStyle(HarborSwitch(compact: true))
            .disabled(model.editRestriction(.forward) != nil || model.migrationPending || model.writing)
            .help(
                row["pass"] == "rule"
                    ? "Review both the port forward and linked firewall rule" : "Review port forward state")
    }
}
