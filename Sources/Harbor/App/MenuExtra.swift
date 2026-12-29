#if os(macOS)
import Charts
import SwiftUI

/// A glanceable status card for the menu bar.
struct MenuExtra: View {
    var model: Monitor
    var ui: Workspace
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    var blocked: Bool { ui.sheet != nil || model.writing }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                IconBox(
                    name: model.live ? model.health.icon : "sparkles", tint: model.live ? model.health.tone : .amber,
                    size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.live ? model.health.headline : "Demo network").font(.system(size: 14, weight: .semibold))
                    Text(
                        model.live
                            ? model.applianceName + " · " + model.updated.formatted(date: .omitted, time: .standard)
                            : "Sample data"
                    ).smallText().lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if let last = model.samples.last {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) {
                        speed("arrow.down.circle.fill", last.incoming, .accent)
                        speed("arrow.up.circle.fill", last.outgoing, .upload)
                        Spacer()
                        Text(model.interfaces.first { $0["name"] == model.selected }?.field("label") ?? "").smallText()
                    }
                    Chart {
                        AreaPlot(model.samples, x: .value("Time", \.id), y: .value("Mbps", \.incoming)).interpolationMethod(.monotone)
                            .foregroundStyle(
                                LinearGradient(colors: [Color.accent.opacity(0.5), Color.accent.opacity(0)], startPoint: .top, endPoint: .bottom))
                        LinePlot(model.samples, x: .value("Time", \.id), y: .value("Mbps", \.incoming)).interpolationMethod(.monotone)
                            .foregroundStyle(Color.accent)
                    }.chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 46).accessibilityHidden(true)
                }.panel(12, radius: 16)
            }
            let gateways = model.rows[.gateways] ?? []
            ForEach(gateways.indices, id: \.self) { i in
                HStack(spacing: 8) {
                    Circle().fill(Health.online(gateways[i]) ? Color.lime : Color.amber).frame(width: 7, height: 7)
                    Text(gateways[i].field("name")).fontWeight(.medium)
                    Spacer()
                    Text(Health.gatewayState(gateways[i]) + " · " + gateways[i].field("delay")).smallText()
                }
            }
            if let info = model.update, info.available {
                Button { show { ui.sheet = .firmware } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.ice)
                        Text(info.headline).fontWeight(.medium)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(blocked)
            }
            HStack(spacing: 8) {
                tile("Rules", "shield.lefthalf.filled") { ui.go(.rules) }.disabled(model.pageBlocked(.rules))
                tile("Log", "waveform.path.ecg") { ui.go(.logs) }.disabled(model.pageBlocked(.logs))
                tile("Devices", "desktopcomputer") { ui.go(.devices) }.disabled(model.pageBlocked(.devices))
                tile("New rule", "plus") { ui.new(.rule) }.disabled(model.editRestriction(.rule) != nil)
            }.disabled(blocked)
            HStack {
                Button("Open mSense") { show {} }.buttonStyle(Primary())
                Spacer()
                if model.live {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.reload() } }
                        .labelStyle(.iconOnly).roundGlass()
                        .disabled(model.fetching || blocked)
                }
                Button("Quit mSense", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly)
                    .roundGlass().keyboardShortcut("q").disabled(model.writing)
                    .help("Quit mSense")
            }
        }.font(.system(size: 12.5)).padding(16).frame(width: 330).oledBackdrop().tint(Color.accent)
    }
    func speed(_ icon: String, _ value: Double, _ tone: Color) -> some View {
        let rate = Format.rate(value)
        return HStack(spacing: 5) {
            Image(systemName: icon).foregroundStyle(tone)
            Text(rate.0 + " " + rate.1).fontWeight(.semibold).monospacedDigit()
        }
    }
    func tile(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button { show(action) } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.accent).frame(height: 18)
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.ink)
            }.frame(maxWidth: .infinity).padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(.plain).glazed(.regular.interactive(), in: .rect(cornerRadius: 14))
    }
    func show(_ action: () -> Void) {
        dismiss()
        openWindow(id: "main")
        NSApp.activate()
        if !blocked { action() }
    }
}
#endif
