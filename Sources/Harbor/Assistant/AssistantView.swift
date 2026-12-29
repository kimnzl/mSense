import Charts
import SwiftUI

/// The shield from the logo, as the face of the assistant. The tiles drift apart when it is ready to be
/// pressed and light up one after the other while it thinks. Nothing moves the rest of the time.
struct ShieldTiles: View {
    var width: CGFloat = 20
    var apart = false
    var thinking = false
    @Environment(\.accessibilityReduceMotion) private var still
    private static let orange = Color(red: 1, green: 0.48, blue: 0.185)
    private static let silver = Color.dual(0x7D7D84, 0x8B8B92)
    private static let bright = Color.dual(0x2B2B30, 0xF4F4F5)
    var body: some View {
        if thinking && !still {
            TimelineView(.periodic(from: .now, by: 0.28)) { time in
                tiles(lit: Int(time.date.timeIntervalSinceReferenceDate / 0.28) % 4)
                    .animation(.easeInOut(duration: 0.28), value: time.date)
            }
        } else {
            tiles(lit: nil)
        }
    }
    private func tiles(lit: Int?) -> some View {
        // The shield fills 544 of the icon's 1024 points.
        let size = width * 1024 / 544
        let gap = apart ? width * 0.05 : 0
        // Clockwise from the top left.
        let parts: [(AppMark.Tile, Color, CGFloat, CGFloat)] = [
            (AppMark.Tile(), Self.bright, -1, -1), (AppMark.Tile(right: true), Self.silver, 1, -1),
            (AppMark.Tile(right: true, lower: true), Self.orange, 1, 1), (AppMark.Tile(lower: true), Self.silver, -1, 1),
        ]
        return ZStack {
            ForEach(parts.indices, id: \.self) { i in
                let color = lit == nil ? parts[i].1 : lit == i ? Self.orange : Self.silver.opacity(0.45)
                parts[i].0.fill(color).stroke(color, style: .init(lineWidth: size * 56 / 1024, lineJoin: .round))
                    .offset(x: parts[i].2 * gap, y: parts[i].3 * gap)
            }
        }.frame(width: size, height: size).frame(width: width, height: width * 1.1).accessibilityHidden(true)
    }
}

/// The one floating button in the app.
struct AIButton: View {
    @Environment(Workspace.self) private var ui
    @Environment(Assistant.self) private var assistant
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var over = false
    var title: String { assistant.busy ? "Thinking…" : assistant.unread ? "Answer ready" : "Ask AI" }
    var body: some View {
        Button {
            ui.ask()
        } label: {
            HStack(spacing: 11) {
                ShieldTiles(width: 20, apart: over, thinking: assistant.busy)
                Text(title).font(.ui(14, .semibold)).foregroundStyle(Color.ink).contentTransition(.opacity)
            }.padding(.leading, 17).padding(.trailing, 20).frame(height: Touch.size(46, 50))
                .glazed(.regular.interactive(), in: Capsule(), fill: OLED.control)
                .overlay { rim }
                .contentShape(Capsule())
        }.buttonStyle(.plain).shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.16), radius: 18, y: 7)
            .onHover { over = $0 }
            .animation(still ? nil : .spring(duration: 0.35, bounce: 0.35), value: over)
            .help("Ask about your network or describe a change  ⌘J")
            .accessibilityLabel(title)
    }
    /// Light catches the edge from the orange tile's corner.
    private var rim: some View {
        let orange = Color(red: 1, green: 0.48, blue: 0.185)
        return Capsule().strokeBorder(
            AngularGradient(
                stops: [
                    .init(color: orange, location: 0.02), .init(color: orange.opacity(0.25), location: 0.14),
                    .init(color: Color.dim.opacity(0.25), location: 0.35),
                    .init(color: Color.ink.opacity(0.55), location: 0.55),
                    .init(color: Color.dim.opacity(0.25), location: 0.75), .init(color: orange, location: 1),
                ], center: .center, angle: .degrees(over ? 200 : 20)), lineWidth: 1.25
        ).opacity(over || assistant.busy || assistant.unread ? 1 : 0.7)
    }
}

/// The side column shows the details of a record, or the assistant.
struct SideColumn: View {
    var body: some View {
        SideContent().oledBackdrop()
            .inspectorColumnWidth(min: Touch.size(290, 330), ideal: Touch.size(330, 390), max: Touch.size(420, 460))
    }
}
struct SideContent: View {
    @Environment(Workspace.self) private var ui
    var body: some View {
        if ui.assistant && ui.inspected == nil { AssistantPanel() } else { InspectorPanel() }
    }
}
extension EnvironmentValues {
    /// The conversation lies over the page instead of beside it.
    @Entry var covering = false
}
#if os(iOS)
    /// The assistant on a phone. Reviews open on top of it, so closing one returns to the conversation.
    struct AssistantSheet<Review: View>: View {
        @Environment(Workspace.self) private var ui
        @ViewBuilder let review: (Sheet) -> Review
        var body: some View {
            NavigationStack { AssistantPanel(bar: true) }
                .environment(\.covering, true)
                .presentationDetents([.large])
                .sheet(item: Bindable(ui).sheet) { review($0) }
        }
    }
#endif

struct AssistantPanel: View {
    @Environment(Workspace.self) private var ui
    @Environment(Monitor.self) private var model
    @Environment(Assistant.self) private var assistant
    @AppStorage(AIProvider.key) private var chosen = ""
    @AppStorage(Theme.key) private var style = Theme.standard
    @Environment(\.colorScheme) private var scheme
    @FocusState private var typing: Bool
    /// The list of earlier conversations.
    @State private var browsing = false
    /// The title and buttons go into the system's bar.
    var bar = false
    /// Bumped when consent is given, which lives in the defaults.
    @State private var agreed = 0
    var provider: AIProvider? { AIProvider.saved(chosen) }
    private var mac: MacLink { .shared }
    var body: some View {
        VStack(spacing: 0) {
            if !bar {
                header
                Divider()
            }
            if ui.choosingAI || provider == nil {
                AIChooser(chosen: provider) { choice in
                    chosen = choice.rawValue
                    ui.choosingAI = false
                    type()
                }
            } else if browsing {
                ChatHistory { browsing = false }
            } else if let provider, !allowed(provider) {
                consent(provider)
            } else if let provider {
                Group {
                    if assistant.messages.isEmpty { welcome(provider) } else { conversation(provider).id(assistant.current) }
                }.docked { composer(provider) }
            }
        }
        #if os(iOS)
        .modifier(PanelBar(on: bar, title: ui.choosingAI ? "" : provider?.title ?? "", empty: assistant.messages.isEmpty, ready: provider != nil, browsing: $browsing))
        #endif
        .onAppear {
            assistant.visible = true
            type()
            takeQuestion()
        }
        .onDisappear { assistant.visible = false }
        .onChange(of: ui.choosingAI) { if ui.choosingAI { browsing = false } }
        .onChange(of: ui.question) { takeQuestion() }
    }
    /// Puts the cursor in the field. On a touch screen the keyboard would hide the suggestions, so it waits for a tap.
    private func type() { typing = !Touch.on }
    private func takeQuestion() {
        guard let question = ui.question else { return }
        ui.question = nil
        browsing = false
        assistant.draft = question
        if let provider, allowed(provider), !ui.choosingAI { ask(question, provider) }
    }
    private func allowed(_ provider: AIProvider) -> Bool {
        _ = agreed
        return UserDefaults.standard.bool(forKey: provider.consentKey)
    }
    private func ask(_ text: String, _ provider: AIProvider) {
        var page = ui.section.rawValue
        if ui.sheet == nil, let item = ui.lastInspected, item.section == ui.section {
            page += ", with “\(item.section.title(item.row))” last opened"
        }
        if Touch.on { typing = false }
        assistant.send(text, provider: provider, model: model, page: page)
    }

    private var header: some View {
        HStack(spacing: 11) {
            ShieldTiles(width: 20, thinking: assistant.busy)
            VStack(alignment: .leading, spacing: 1) {
                Text("Ask AI").titleFont(15)
                if browsing && !ui.choosingAI { Text("Earlier conversations").smallText().lineLimit(1) } else if let provider, !ui.choosingAI { Text(provider.title).smallText().lineLimit(1) }
            }
            Spacer(minLength: 4)
            if !assistant.history.isEmpty && !ui.choosingAI && provider != nil {
                Button("Earlier conversations", systemImage: browsing ? "chevron.backward" : "clock.arrow.circlepath") { browsing.toggle() }
                    .labelStyle(.iconOnly).roundGlass().help(browsing ? "Back" : "Earlier conversations")
            }
            if !assistant.messages.isEmpty && !ui.choosingAI && !browsing {
                Button("New conversation", systemImage: "square.and.pencil") {
                    assistant.reset()
                    type()
                }.labelStyle(.iconOnly).roundGlass().help("New conversation")
            }
            if provider != nil {
                Button("Choose AI", systemImage: "slider.horizontal.3") { ui.choosingAI.toggle() }
                    .labelStyle(.iconOnly).roundGlass().help("Choose AI")
            }
            Button("Close", systemImage: "xmark") { ui.assistant = false }.labelStyle(.iconOnly).roundGlass()
                .keyboardShortcut(ui.palette ? nil : .cancelAction).help("Close  Esc")
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func consent(_ provider: AIProvider) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Before you ask").titleFont(19)
                Text(
                    provider == .custom
                        ? "With each question, mSense sends a copy of your settings to the model you chose."
                        : provider == .shared
                        ? "With each question, mSense sends a copy of your settings to the model you set up on \(mac.name)."
                        : Touch.on
                        ? "With each question, mSense sends a copy of your settings to \(provider.title), through \(mac.name) and the login there. Your plan’s usage limits apply."
                        : "With each question, mSense sends a copy of your settings to \(provider.title), using the login on \(thisDevice). Your plan’s usage limits apply."
                ).fixedSize(horizontal: false, vertical: true)
                fact("arrow.up.circle", "Sent", "Firewall rules, aliases, NAT and DNS entries, speed limits, the state of your network, and the names and local addresses of your devices. The live log, DHCP leases or daily traffic totals only when a question needs them.")
                fact("lock", "Never sent", "Your OPNsense key and secret, passwords, VPN keys, and your public internet address as shown by the interfaces.")
                fact("clock", "Kept", "Your conversations, on \(thisDevice) only, until you delete them.")
                fact("hand.raised", "You decide", "The AI can only suggest. Every change opens for your review first.")
                Button {
                    UserDefaults.standard.set(true, forKey: provider.consentKey)
                    agreed += 1
                    type()
                    if !assistant.draft.clean.isEmpty { ask(assistant.draft, provider) }
                } label: {
                    Text("Continue with \(provider == .custom || provider == .shared ? "my model" : provider.title)").frame(maxWidth: .infinity)
                }.buttonStyle(Primary())
            }.padding(18)
        }
    }
    private func fact(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconBox(name: icon, tint: .accent, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold)
                Text(text).smallText().fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func welcome(_ provider: AIProvider) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What should change?").titleFont(22)
                    Text("Describe it in your own words, or ask about your network.").foregroundStyle(Color.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 10)
                VStack(spacing: 8) {
                    ForEach(ideas, id: \.self) { idea in
                        Button {
                            ask(idea, provider)
                        } label: {
                            HStack {
                                Text(idea).multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.up.right").font(.ui(11, .semibold)).foregroundStyle(Color.dim)
                            }.padding(.horizontal, 14).padding(.vertical, Touch.size(11, 13)).contentShape(Rectangle())
                                .fieldSurface(Color.soft.opacity(0.6))
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    var ideas: [String] {
        switch ui.section {
        case .rules: ["Are any of my rules risky?", "Explain my rules in plain words", "Block a device from the internet"]
        case .devices, .leases:
            ["Which devices are on my network?", "Keep a device away from the others", "Give a device a local name"]
        case .aliases: ["Group my computers in an alias", "Which aliases are unused?", "Make an alias for web ports"]
        case .nat, .outbound: ["What is open to the internet?", "Forward a port to a device", "Explain these mappings"]
        case .dns: ["Give a device a local name", "Explain my DNS overrides"]
        case .blocklists: ["Block ads on my network", "What is being blocked for DNS?"]
        case .logs: ["What is being blocked right now?", "Does anything here look unusual?"]
        case .limits: ["Limit how fast a device downloads", "Which devices have a speed limit?"]
        case .tunnels: ["Can VPN devices reach my network?", "Help me set up a VPN"]
        case .services: ["Is everything running that should be?", "What does each service do?"]
        default: ["Make my home network more secure", "Block ads on my network", "How much did I download yesterday?"]
        }
    }

    private func conversation(_ provider: AIProvider) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(assistant.messages) { message in
                        AIMessageView(message: message, retry: retry(message, provider)).padding(.top, 18).id(message.id)
                    }
                    if assistant.busy {
                        HStack(spacing: 10) {
                            ShieldTiles(width: 16, thinking: true)
                            Text(assistant.stage).smallText().contentTransition(.opacity)
                        }.padding(.vertical, 18).id("busy")
                    }
                }.padding(.horizontal, 18).padding(.bottom, 18).frame(maxWidth: .infinity, alignment: .leading)
            }.scrollDismissesKeyboard(.interactively)
            .onChange(of: assistant.messages.count) {
                guard let last = assistant.messages.last else { return }
                withAnimation(.snappy) {
                    if last.role == .person { scroll.scrollTo("busy", anchor: .bottom) } else {
                        scroll.scrollTo(start, anchor: .top)
                    }
                }
            }
            .onAppear { scroll.scrollTo(start, anchor: .top) }
        }
    }
    /// A long answer is read from its beginning, with the question above it unless that would fill the panel.
    private var start: UUID? {
        guard let last = assistant.messages.last else { return nil }
        guard let question = assistant.messages.last(where: { $0.role == .person }), question.text.count < 240 else {
            return last.id
        }
        return question.id
    }
    private func retry(_ message: AIMessage, _ provider: AIProvider) -> (() -> Void)? {
        guard message.role == .problem, message.id == assistant.messages.last?.id,
            let question = assistant.messages.last(where: { $0.role == .person })
        else { return nil }
        return { ask(question.text, provider) }
    }

    private func composer(_ provider: AIProvider) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask or describe a change", text: Bindable(assistant).draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...6).focused($typing).padding(.vertical, 7)
                    .onSubmit { ask(assistant.draft, provider) }
                Button(assistant.busy ? "Stop" : "Send", systemImage: assistant.busy ? "stop.fill" : "arrow.up") {
                    if assistant.busy { assistant.stop() } else { ask(assistant.draft, provider) }
                }.labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 13, weight: .bold))
                    .foregroundStyle(!ready ? Color.dim : quiet ? Color.white : Color.page).frame(width: Touch.size(30, 36), height: Touch.size(30, 36))
                    .background(!ready ? Color.soft : quiet ? Color.accentButton : Color.ink, in: Circle()).contentShape(Circle()).disabled(!ready)
                    .help(assistant.busy ? "Stop" : "Send  Return")
            }.padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
                .background(Color.soft.opacity(0.75), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                // Answers scroll behind the field on a touch screen.
                .background(Touch.on ? Color.page : .clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(
                        typing ? Color.accent.opacity(0.6) : Color.hair.opacity(0.8)))
            Text(model.readOnly ? "Read only · Choose Show to preview changes." : "AI can be wrong. Nothing changes until you apply it.").font(.ui(11)).foregroundStyle(Color.dim)
        }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 12)
    }
    /// No bright white on true black.
    private var quiet: Bool { style == Theme.oled.rawValue && scheme == .dark }
    private var ready: Bool { assistant.busy || !assistant.draft.clean.isEmpty }
}

extension View {
    /// The message field below the conversation. On iPhone and iPad the text fades out behind it.
    @ViewBuilder fileprivate func docked(@ViewBuilder _ bar: () -> some View) -> some View {
        #if os(macOS)
            self
            bar()
        #else
            safeAreaBar(edge: .bottom, spacing: 0) { bar() }.scrollEdgeEffectStyle(.soft, for: .bottom)
        #endif
    }
}

private struct AIMessageView: View {
    @Environment(Monitor.self) private var model
    let message: AIMessage
    let retry: (() -> Void)?
    var body: some View {
        switch message.role {
        case .person:
            Text(message.text).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color.pick(0.2), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 36)
        case .problem:
            VStack(alignment: .leading, spacing: 10) {
                Notice(message: message.text, icon: "exclamationmark.triangle.fill", tint: .amber)
                if let retry { Button("Try again") { retry() }.buttonStyle(Quiet()) }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 14) {
                if !message.text.isEmpty {
                    Text(Self.styled(message.text)).lineSpacing(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !message.usage.isEmpty { UsageCard(days: message.usage, asked: message.date) }
                let visible = message.proposals.filter { !$0.alreadySatisfied(model) }
                let steps = visible.filter(\.changes).count
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                    ProposalCard(proposal: item, number: steps > 1 && item.changes ? index + 1 : nil)
                }
                if !message.left.isEmpty {
                    Notice(message: message.left.joined(separator: "\n"), icon: "hand.raised.fill", tint: .amber)
                }
            }
        }
    }
    /// Bold and code, but no links: an address in an answer may come from someone else on the network.
    static func styled(_ raw: String) -> AttributedString {
        guard
            var text = try? AttributedString(
                markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(raw) }
        for run in text.runs where run.link != nil { text[run.range].link = nil }
        return text
    }
}

/// Downloads and uploads per day, for answers about traffic.
private struct UsageCard: View {
    let days: [DayUsage]
    let asked: Date
    @State private var picked: Date?
    var body: some View {
        let calendar = Calendar.current
        // The day before the question, which may be from an earlier week.
        let before = calendar.date(byAdding: .day, value: -1, to: asked) ?? asked
        let yesterday = days.last { calendar.isDate($0.day, inSameDayAs: before) }
        let chosen = picked.flatMap { date in days.first { calendar.isDate($0.day, inSameDayAs: date) } }
        let shown = chosen ?? yesterday ?? days[days.count - 1]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(name(shown.day)).fontWeight(.semibold)
                Spacer(minLength: 8)
                Text(shown.interface).smallText()
            }
            HStack(spacing: 22) {
                figure("Downloaded", shown.received, "arrow.down")
                figure("Uploaded", shown.sent, "arrow.up")
            }
            Chart(days) { item in
                BarMark(x: .value("Day", item.day, unit: .day), y: .value("Downloaded", item.received), width: .ratio(0.62))
                    .foregroundStyle(item == shown ? Color.accent : Color.dim.opacity(0.35)).cornerRadius(5)
                    .accessibilityLabel(name(item.day)).accessibilityValue(Usage.text(item.received) + " downloaded")
            }.chartYAxis(.hidden).chartXSelection(value: $picked)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
                    }
                }.frame(height: 110)
        }.panel(14, radius: 18)
    }
    private func name(_ day: Date) -> String {
        Calendar.current.isDateInToday(day)
            ? "Today so far"
            : Calendar.current.isDateInYesterday(day) ? "Yesterday" : day.formatted(.dateTime.weekday(.wide).day().month())
    }
    private func figure(_ title: String, _ bytes: Double, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: icon).smallText()
            Text(Usage.text(bytes)).font(.ui(21, .semibold)).monospacedDigit()
        }
    }
}

private struct ProposalCard: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    @Environment(Assistant.self) private var assistant
    @Environment(\.covering) private var covering
    let proposal: Proposal
    let number: Int?
    @State private var preview: Proposal?
    var danger: Bool {
        if case .change(let request) = proposal.step { return request.intent == .remove }
        if case .limit(let request) = proposal.step { return request.task == .remove }
        return false
    }
    var body: some View {
        let done = proposal.done(model)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                IconBox(name: done ? "checkmark" : proposal.icon, tint: done ? .lime : danger ? .coral : .accent, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text((number.map { "\($0). " } ?? "") + proposal.label).smallText()
                    Text(proposal.title).fontWeight(.semibold).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            let values = proposal.values(model)
            if !values.isEmpty && !done {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
                    ForEach(values.prefix(9), id: \.0) { name, value in
                        GridRow {
                            Text(name).foregroundStyle(Color.dim)
                            Text(value).fontWeight(.medium).lineLimit(3)
                        }
                    }
                }.font(.ui(12))
            }
            if !proposal.reason.isEmpty && !done {
                Text(proposal.reason).smallText().fixedSize(horizontal: false, vertical: true)
            }
            if let reason = proposal.previewReason(model), !done || proposal.waiting(model) != nil {
                Text(reason).smallText()
                Button {
                    if done, let row = proposal.waiting(model), case .change(let request) = proposal.step {
                        preview = Proposal(step: .change(EditRequest(resource: request.resource, intent: .enable, row: row)),
                                           reason: "The saved record is still switched off.")
                    } else {
                        preview = proposal
                    }
                } label: {
                    Label("Show", systemImage: "eye").frame(maxWidth: .infinity)
                }.buttonStyle(Quiet()).buttonSizing(.flexible).disabled(blocked)
                .sheet(item: $preview) { item in
                    SuggestionPreview(proposal: item, reason: reason).environment(model)
                }
            } else if done {
                if let row = proposal.waiting(model), case .change(let request) = proposal.step {
                    if request.resource == .rule, let rule = row.defaultLANRule {
                        Notice(message: rule.aiRefusal, icon: "hand.raised.fill", tint: .amber)
                    } else {
                        HStack {
                            Text("Saved, still switched off").smallText()
                            Spacer(minLength: 6)
                            Button("Switch on") {
                                ui.edit(EditRequest(resource: request.resource, intent: .enable, row: row,
                                    proposed: "Switch on the saved suggestion."))
                            }.buttonStyle(Quiet(small: true)).disabled(blocked)
                        }
                    }
                } else {
                    Text("Done").smallText()
                }
            } else if case .change(let request) = proposal.step, let rule = model.protectedLANRule(for: request) {
                Notice(message: rule.aiRefusal, icon: "hand.raised.fill", tint: .amber)
            } else {
                Button {
                    guard proposal.previewReason(model) == nil else { return }
                    assistant.mark(proposal.id)
                    proposal.open(ui, covering: covering)
                } label: {
                    Text(proposal.changes ? "Review" : "Open").frame(maxWidth: .infinity)
                }.buttonStyle(Quiet()).buttonSizing(.flexible).disabled(blocked)
            }
        }.panel(14, radius: 18)
    }
    private var blocked: Bool { model.writing || ui.sheet != nil }
}

/// Earlier conversations about this firewall.
private struct ChatHistory: View {
    @Environment(Assistant.self) private var assistant
    let close: () -> Void
    @State private var confirm = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(assistant.history) { item in row(item) }
                Button("Delete all", role: .destructive) { confirm = true }.buttonStyle(Quiet(small: true))
                    .frame(maxWidth: .infinity).padding(.top, 10)
            }.padding(18)
        }.alert("Delete all conversations?", isPresented: $confirm) {
            Button("Delete all", role: .destructive) {
                assistant.deleteAll()
                close()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can’t be undone. Changes you already applied stay on the firewall.")
        }
    }
    private func row(_ item: Conversation) -> some View {
        let open = item.id == assistant.current
        return HStack(spacing: 0) {
            Button {
                assistant.show(item.id)
                close()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).fontWeight(open ? .semibold : .regular).lineLimit(2).multilineTextAlignment(.leading)
                    Text(item.date.formatted(.relative(presentation: .named))).smallText()
                }.padding(.leading, 14).padding(.vertical, Touch.size(10, 12))
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(open ? .isSelected : [])
            Button("Delete conversation", systemImage: "trash") {
                withAnimation(.snappy) { assistant.delete(item.id) }
                if assistant.history.isEmpty { close() }
            }.labelStyle(.iconOnly).buttonStyle(.plain).font(.ui(13)).foregroundStyle(Color.dim)
                .frame(width: 46, height: 44).contentShape(Rectangle()).help("Delete")
        }.fieldSurface(open ? Color.pick(0.2) : Color.soft.opacity(0.6))
    }
}

/// Which AI to use, and what each one needs.
private struct AIChooser: View {
    let chosen: AIProvider?
    let use: (AIProvider) -> Void
    @State private var picked: AIProvider?
    @State private var note = ""
    @State private var checking = false
    @State private var removing = false
    @Environment(Workspace.self) private var ui
    private var mac: MacLink { .shared }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Choose your AI").titleFont(19)
                    Text(
                        Touch.on
                            ? "Use the AIs on your Mac, or a model of your own."
                            : "Use a subscription you already have, or a model of your own."
                    ).foregroundStyle(Color.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.bottom, 2)
                if Touch.on { macCard }
                ForEach(AIProvider.offered.filter { !Touch.on || $0 == .custom }) { item in row(item) }
                if Touch.on && picked == .custom {
                    hint("desktopcomputer", "A model on your computer has to accept connections from your network. In Ollama and LM Studio this is a switch in the settings. Then use the computer’s address here.")
                }
                if !Touch.on {
                    Button { ui.sheet = .pairing } label: {
                        Label("Use these on your iPhone or iPad", systemImage: "iphone").frame(maxWidth: .infinity)
                    }.buttonStyle(Quiet())
                }
            }.padding(18)
        }.scrollDismissesKeyboard(.interactively).onAppear { picked = chosen }
            .task(id: mac.mac?.key.id) { if Touch.on && mac.mac != nil { await check() } }
    }
    /// The paired Mac with the AIs it offers, or the way to pair one.
    @ViewBuilder private var macCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let known = mac.mac {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(known.name).fontWeight(.semibold)
                        Text("Your paired Mac").smallText()
                    }
                    Spacer(minLength: 4)
                    if checking { ProgressView().controlSize(.small) }
                    Menu {
                        Button("Check again", systemImage: "arrow.clockwise") { Task { await check() } }
                        Button("Remove Mac", systemImage: "trash", role: .destructive) { removing = true }
                    } label: { Image(systemName: "ellipsis").accessibilityLabel("Options for \(known.name)") }
                        .menuIndicator(.hidden).menuGlass(round: true).fixedSize()
                        .confirmationDialog("Remove \(known.name)?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove Mac", role: .destructive) {
                                note = ""
                                mac.forget()
                            }
                        } message: { Text("To use its AIs again, pair it again.") }
                }
                ForEach(mac.providers) { item in
                    Divider()
                    Button { use(item) } label: {
                        HStack(spacing: 10) {
                            Text(item.title).fontWeight(.medium)
                            Spacer(minLength: 4)
                            if chosen == item {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.lime).accessibilityLabel("In use")
                            } else {
                                Image(systemName: "chevron.right").font(.ui(11, .semibold)).foregroundStyle(Color.dim).accessibilityHidden(true)
                            }
                        }.frame(minHeight: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if !note.isEmpty {
                    Text(note).smallText().fixedSize(horizontal: false, vertical: true)
                } else if mac.providers.isEmpty && !checking {
                    Text("No AI is set up on this Mac yet. Set one up in Ask AI there, then check again.").smallText()
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Your Mac").fontWeight(.semibold)
                    Text("Your Claude, Gemini or ChatGPT subscription, through mSense on your Mac").smallText()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button { ui.sheet = .pairing } label: { Text("Use my Mac").frame(maxWidth: .infinity) }.buttonStyle(Primary())
            }
        }.frame(maxWidth: .infinity, alignment: .leading).panel(14, radius: 18)
    }
    private func check() async {
        checking = true
        defer { checking = false }
        do {
            try await mac.refresh()
            note = ""
        } catch is CancellationError {} catch { note = error.localizedDescription }
    }
    private func hint(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.dim).frame(width: 22).accessibilityHidden(true)
            Text(text).smallText().fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 4)
    }
    private func row(_ item: AIProvider) -> some View {
        let open = picked == item
        let missing = item.tool != nil && item.executable == nil
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { picked = open ? nil : item }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).fontWeight(.semibold)
                        Text(item.detail).smallText().multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if chosen == item {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.lime).accessibilityLabel("In use")
                    } else if missing {
                        Text("Not installed").smallText()
                    } else {
                        Image(systemName: "chevron.down").font(.ui(11, .semibold)).foregroundStyle(Color.dim)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                if missing {
                    Text("mSense couldn’t find “\(item.tool ?? "")” on this Mac. Install it, then sign in with “\(item.signIn)” in Terminal.")
                        .smallText().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let guide = item.guide { Link("How to install", destination: guide).font(.ui(12, .medium)) }
                } else if item == .custom {
                    CustomModel { use(item) }
                } else {
                    ModelField(item: item)
                    Button {
                        use(item)
                    } label: {
                        Text("Use \(item.title)").frame(maxWidth: .infinity)
                    }.buttonStyle(Primary())
                }
            }
        }.panel(14, radius: 18)
    }
}
private struct ModelField: View {
    let item: AIProvider
    @AppStorage private var model: String
    init(item: AIProvider) {
        self.item = item
        _model = AppStorage(wrappedValue: "", item.modelKey)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Model").smallText()
            TextField("Automatic", text: $model).inputStyle()
        }
    }
}
private struct CustomModel: View {
    let use: () -> Void
    @AppStorage(AIEndpoint.addressKey) private var address = ""
    @AppStorage(AIProvider.custom.modelKey) private var model = ""
    @State private var key = ""
    @State private var stored = false
    @State private var models: [String] = []
    @State private var note = ""
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            field("Address") { TextField(AIEndpoint.example, text: $address).technical().inputStyle() }
            field("Key, if your server needs one") {
                SecureField(stored ? "Saved in your Keychain" : "Optional", text: $key).technical().inputStyle()
            }
            field("Model") {
                HStack(spacing: 8) {
                    TextField("Name of the model", text: $model).technical().inputStyle()
                    if !models.isEmpty {
                        Menu {
                            ForEach(models, id: \.self) { name in Button(name) { model = name } }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down").accessibilityLabel("Choose a model")
                        }.menuIndicator(.hidden).menuGlass(round: true).fixedSize()
                    }
                }
            }
            if !note.isEmpty { Text(note).smallText().fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Find models") { Task { await find() } }.buttonStyle(Quiet()).disabled(busy || address.clean.isEmpty)
                if busy { ProgressView().controlSize(.small) }
                Spacer(minLength: 4)
                Button("Use this") {
                    do {
                        _ = try AIEndpoint(address: address, model: model, key: "").base()
                        try saveKey()
                        use()
                    } catch { note = error.localizedDescription }
                }.buttonStyle(Primary()).disabled(address.clean.isEmpty || model.clean.isEmpty)
            }
        }
        // The keyboard covers the buttons below, so Return looks for models.
        .submitLabel(.done).onSubmit { if Touch.on && !busy && !address.clean.isEmpty { Task { await find() } } }
        // A saved key belongs to the server it was entered for.
        .onChange(of: address) {
            models = []
            note = ""
            UserDefaults.standard.set(false, forKey: AIProvider.custom.consentKey)
            if stored {
                try? AIEndpoint.keep("")
                stored = false
            }
        }
    }
    private func field(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).smallText()
            content()
        }
    }
    private func saveKey() throws {
        guard !key.clean.isEmpty else { return }
        try AIEndpoint.keep(key.clean)
        key = ""
        stored = true
    }
    private func find() async {
        busy = true
        note = ""
        defer { busy = false }
        do {
            try saveKey()
            models = try await AIEndpoint.saved().models()
            if model.clean.isEmpty, let first = models.first { model = first }
            note = models.isEmpty ? "The server has no models yet." : models.count == 1 ? "Found 1 model." : "Found \(models.count) models."
        } catch { note = error.localizedDescription }
    }
}

#if os(iOS)
    /// The assistant's buttons in the bar of its sheet.
    private struct PanelBar: ViewModifier {
        @Environment(Workspace.self) private var ui
        @Environment(Assistant.self) private var assistant
        let on: Bool
        let title: String
        let empty: Bool
        let ready: Bool
        @Binding var browsing: Bool
        private var listing: Bool { browsing && !ui.choosingAI }
        func body(content: Content) -> some View {
            if on {
                content.background { Ambient(tone: .accent, strength: 0.6).ignoresSafeArea() }
                    .navigationTitle(listing ? "Conversations" : "Ask AI").navigationSubtitle(listing ? "" : title).toolbarTitleDisplayMode(.inline)
                    .titleFade()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) { ui.assistant = false }.tint(Color.ink)
                        }
                        // Three buttons would push the title aside, so an open conversation keeps the choice of AI in the title.
                        if ready && !empty && !ui.choosingAI && !listing {
                            ToolbarTitleMenu {
                                Button("Choose AI", systemImage: "slider.horizontal.3") { ui.choosingAI = true }
                            }
                        }
                        if ready && !ui.choosingAI && !assistant.history.isEmpty {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button(
                                    listing ? "Back" : "Earlier conversations",
                                    systemImage: listing ? "checkmark" : "clock.arrow.circlepath"
                                ) { browsing.toggle() }.tint(Color.ink)
                            }
                        }
                        if !empty && !ui.choosingAI && !listing {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("New conversation", systemImage: "square.and.pencil") { assistant.reset() }.tint(Color.ink)
                            }
                        }
                        if ready && !listing && (empty || ui.choosingAI) {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Choose AI", systemImage: "slider.horizontal.3") { ui.choosingAI.toggle() }.tint(Color.ink)
                            }
                        }
                    }
            } else {
                content
            }
        }
    }
#endif
