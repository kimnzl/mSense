import SwiftUI

struct QuickSearch: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @State private var query = ""
    @FocusState private var focus: Bool
    @State private var selected: Int? = 0
    struct Hit {
        let section: SectionID
        let name: String
        let hint: String
        var row: Row?
        var create = false
        var ask = ""
    }
    var hits: [Hit] { Self.hits(query, model: model) }
    static func hits(_ query: String, model: Monitor) -> [Hit] {
        var list = [Hit(section: .rules, name: "New firewall rule", hint: Touch.on ? "Create" : "⌘N", create: true)]
        list += SectionID.groups.flatMap { $0.1 }.enumerated().map {
            Hit(section: $1, name: $1.rawValue, hint: $0 < 9 && !Touch.on ? "⌘\($0 + 1)" : "Go")
        }
        list.removeAll { model.pageBlocked($0.section) || ($0.create && model.editRestriction(.rule) != nil) }
        guard !query.clean.isEmpty else { return list }
        list = list.filter { $0.name.localizedCaseInsensitiveContains(query.clean) }
        for id in [
            SectionID.rules, .devices, .interfaces, .gateways, .aliases, .leases, .dns, .blocklists, .nat, .outbound, .services,
            .tunnels, .logs,
        ] {
            if model.pageBlocked(id) { continue }
            var found = (id == .rules ? model.inventory : model.rows[id] ?? []).filter { $0.matches(query) }
            if id == .logs {
                // One entry per rule. The newest event stands for the rest.
                var seen = Set<String>()
                found = found.filter { seen.insert(id.title($0)).inserted }
            }
            for row in found.prefix(10) {
                list.append(Hit(section: id, name: id.title(row), hint: id.rawValue, row: row))
            }
        }
        // Names that contain the words come before rows that only match in another field.
        let named = { (hit: Hit) in hit.name.localizedCaseInsensitiveContains(query.clean) }
        list = list.filter(named) + list.filter { !named($0) }
        list.append(Hit(section: .overview, name: "Ask AI: " + query.clean, hint: Touch.on ? "Ask" : "⌘J", ask: query.clean))
        return list
    }
    func choose(_ item: Hit) { Self.open(item, ui: ui) }
    static func open(_ item: Hit, ui: Workspace) {
        ui.palette = false
        if !item.ask.isEmpty {
            ui.ask(item.ask)
        } else if item.create {
            ui.new(.rule)
        } else {
            ui.go(item.section)
            if let row = item.row { ui.inspect(item.section, row) }
        }
    }
    var body: some View {
        let items = hits
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.ui(19, .medium)).foregroundStyle(Color.dim)
                TextField("Go to a page, device, rule or address", text: $query).textFieldStyle(.plain).technical()
                    .font(.ui(20))
                    .focused($focus)
                    .onSubmit { if let selected, items.indices.contains(selected) { choose(items[selected]) } }
                    .onKeyPress(.downArrow) {
                        selected = min(items.count - 1, (selected ?? -1) + 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        selected = max(0, (selected ?? 1) - 1)
                        return .handled
                    }
                Button(Touch.on ? "Close" : "Esc") { ui.palette = false }.keyboardShortcut(.cancelAction).buttonStyle(Quiet(small: true))
            }.padding(18)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if items.isEmpty {
                            EmptyCard(
                                image: "magnifyingglass", title: "No matches",
                                hint: "Try an IP address or section name.")
                        }
                        ForEach(items.indices, id: \.self) { i in
                            let item = items[i]
                            Button {
                                choose(item)
                            } label: {
                                HStack {
                                    Image(systemName: item.create ? "plus" : item.ask.isEmpty ? item.section.icon : "bubble.left").foregroundStyle(
                                        Color.accent
                                    ).frame(width: 24)
                                    Text(item.name).font(.ui(14, .medium)).lineLimit(1)
                                    if let row = item.row {
                                        Text(item.section.middle(row, model: model).0).smallText().lineLimit(1)
                                    }
                                    Spacer()
                                    Text(item.hint).smallText()
                                }.padding(.horizontal, 12).frame(height: Touch.size(40, 48)).background(
                                    selected == i ? Color.pick(0.2) : .clear,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                ).contentShape(Rectangle())
                            }.buttonStyle(.plain).id(i).onHover { if $0 { selected = i } }
                        }
                    }.padding(10)
                }.scrollIndicators(.never).onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
            }
        }.frame(maxWidth: 620, maxHeight: 470).clipShape(.rect(cornerRadius: 28)).glazed(.regular, in: .rect(cornerRadius: 28))
            .shadow(color: .black.opacity(0.25), radius: 40, y: 18)
            .accessibilityAddTraits(.isModal).onAppear { focus = true }.onChange(of: query) { selected = 0 }
    }
}
struct Guide: View {
    private var narrow: Bool { Touch.phone }
    func tip(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Color.accent).frame(width: 24)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
    @Environment(Workspace.self) var ui
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !Touch.on {
                HStack(spacing: 12) {
                    AppMark()
                    Text("mSense for OPNsense").titleFont(22)
                }
            }
            Text(
                "Use the native dashboard for monitoring and day-to-day changes. Open Console for the complete OPNsense interface, including plugins, backups and legacy settings."
            )
            if narrow {
                tip("hand.tap", "Tap a rule, device or gateway to see its details. Touch and hold it for quick actions.")
                tip("arrow.down", "Pull down on any page to refresh it.")
                tip("magnifyingglass", "Search finds pages, devices, rules and addresses.")
                tip("doc.on.doc", "Tap a value to copy it.")
            } else { ForEach(
                [
                    ["Go anywhere", "⌘K"], ["Ask AI", "⌘J"], ["Jump to a page", "⌘1 – ⌘9"], ["New rule", "⌘N"], ["Filter a list", "⌘F"], ["Refresh", "⌘R"],
                    ["Settings", "⌘,"], ["Review changes", "⌘Return"],
                ], id: \.self
            ) { pair in
                LabeledContent(pair[0], value: pair[1])
            } }
            Notice(
                message:
                    "Changes to managed rules use timed confirmation on supported releases. Other operations may take effect immediately. Keep a current backup."
            )
            if !Touch.on {
                HStack {
                    Button("Rule migration") { ui.sheet = .migration }.buttonStyle(Quiet())
                    Spacer()
                    Button("Done") { ui.sheet = nil }.keyboardShortcut(.defaultAction).buttonStyle(Primary())
                }
            }
        }.sheetFit(472, padding: 26, height: 440).sheetBar("mSense Guide") { ui.sheet = nil }
    }
}
