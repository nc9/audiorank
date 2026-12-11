// Popover UI. System colours and fonts only; sentence-case labels; no decorative motion.
import AppKit
import SwiftUI

struct PopoverView: View {
    @ObservedObject var m: Model
    let quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PrivacyBar(m: m)
            DeviceSection(m: m, kind: .output)
            Divider()
            DeviceSection(m: m, kind: .input)
            Divider()
            DeviceSection(m: m, kind: .camera)
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Toggle("Auto-switch by priority", isOn: $m.enabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Pick the highest-ranked device when something connects or disconnects")
            Spacer()
            Button {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
            } label: { Image(systemName: "gearshape") }
                .help("Sound settings")
            Button(action: quit) { Image(systemName: "power") }
                .help("Quit AudioRank")
                .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .font(.callout)
    }
}

struct PrivacyBar: View {
    @ObservedObject var m: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                PrivacyButton(on: $m.micsOff, onIcon: "mic.slash.fill", offIcon: "mic",
                              onLabel: "Mics off", offLabel: "Mics on",
                              help: "Hardware-mute every microphone, including ones that connect later")
                PrivacyButton(on: $m.soundOff, onIcon: "speaker.slash.fill", offIcon: "speaker.wave.2",
                              onLabel: "Sound off", offLabel: "Sound on",
                              help: "Mute every audio output")
            }
            ForEach(Kind.audio) { k in
                if let names = m.unprotected[k], !names.isEmpty {
                    Text("No mute or volume control, still live: \(names.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct PrivacyButton: View {
    @Binding var on: Bool
    let onIcon: String
    let offIcon: String
    let onLabel: String
    let offLabel: String
    let help: String

    var body: some View {
        Button { on.toggle() } label: {
            Label(on ? onLabel : offLabel, systemImage: on ? onIcon : offIcon)
                .font(.callout.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.red : Color(nsColor: .quaternarySystemFill)))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityValue(on ? "On" : "Off")
    }
}

struct DeviceSection: View {
    @ObservedObject var m: Model
    let kind: Kind
    private let rowHeight: CGFloat = 26

    var body: some View {
        let rows = m.rows[kind] ?? []
        VStack(alignment: .leading, spacing: 8) {
            CurrentCard(m: m, kind: kind)
            Text("Priority")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            List {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    DeviceRow(m: m, kind: kind, row: row, index: i, count: rows.count)
                        .frame(height: rowHeight)
                        .listRowInsets(EdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 2))
                        .listRowSeparator(.hidden)
                }
                .onMove { m.move(kind, from: $0, to: $1) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .environment(\.defaultMinListRowHeight, rowHeight)
            .frame(height: CGFloat(rows.count) * rowHeight + 2)
        }
    }
}

struct CurrentCard: View {
    @ObservedObject var m: Model
    let kind: Kind

    var body: some View {
        let dev = m.current[kind]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol(for: dev, kind))
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(dev?.name ?? "None")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if kind == .camera, let dev, m.camerasInUse.contains(dev.uid) {
                    InUseBadge()
                } else if let b = m.battery(for: dev) {
                    BatteryView(b: b)
                } else if let dev, !transportLabel(dev.transport).isEmpty {
                    Text(transportLabel(dev.transport))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let v = m.volumes[kind] {
                HStack(spacing: 8) {
                    Image(systemName: kind == .input ? "mic.fill" : "speaker.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                    Slider(value: Binding(get: { Double(v) }, set: { m.setVolume(kind, Float($0)) }), in: 0...1)
                        .controlSize(.small)
                        .accessibilityLabel(kind == .input ? "Input gain" : "Volume")
                    Text("\(Int((v * 100).rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 26, alignment: .trailing)
                }
            }
            if kind == .input { MeterRow(m: m) }
            if kind == .camera {
                Text("Followed by FaceTime and apps that use the system camera. Zoom and browsers keep their own choice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .quaternarySystemFill)))
    }
}

struct MeterRow: View {
    @ObservedObject var m: Model

    var body: some View {
        switch m.meter {
        case .live:
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                LevelMeter(level: m.level, peak: m.peak)
                    .frame(height: 8)
                    .accessibilityLabel("Input level")
                    .accessibilityValue("\(Int(m.level * 100)) percent")
                Spacer().frame(width: 26)
            }
        case .bluetooth:
            note("Level hidden: opening a Bluetooth mic drops it to call quality")
        case .muted:
            note("All microphones are muted")
        case .denied:
            HStack {
                note("Allow microphone access to see the input level")
                Button("Open") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        case .unavailable:
            EmptyView()
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Segmented meter: 24 cells, green to amber to red, with a peak marker.
struct LevelMeter: View {
    let level: Float
    let peak: Float
    private let cells = 24

    var body: some View {
        GeometryReader { g in
            let gap: CGFloat = 2
            let w = (g.size.width - gap * CGFloat(cells - 1)) / CGFloat(cells)
            let lit = Int((level * Float(cells)).rounded())
            let pk = min(cells - 1, Int((peak * Float(cells)).rounded(.down)))
            HStack(spacing: gap) {
                ForEach(0..<cells, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color(i).opacity(i < lit || (i == pk && peak > 0.02) ? 1 : 0.18))
                        .frame(width: w)
                }
            }
        }
    }

    private func color(_ i: Int) -> Color {
        let f = Float(i) / Float(cells)
        return f >= 0.9 ? .red : f >= 0.75 ? .orange : .green // ≈ -6 dBFS and -15 dBFS
    }
}

struct BatteryView: View {
    let b: Battery

    var body: some View {
        HStack(spacing: 8) {
            if let l = b.left { cell("L", l) }
            if let r = b.right { cell("R", r) }
            if let c = b.caseLevel { cell("Case", c) }
            if b.left == nil, b.right == nil, let s = b.single { cell(nil, s) }
        }
        .accessibilityElement(children: .combine)
    }

    private func cell(_ label: String?, _ pct: Int) -> some View {
        VStack(spacing: 1) {
            Image(systemName: batterySymbol(pct))
                .font(.system(size: 12))
                .foregroundStyle(pct <= 20 ? Color.red : Color.secondary)
            Text(label.map { "\($0) \(pct)%" } ?? "\(pct)%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(pct <= 20 ? Color.red : Color.secondary)
        }
    }
}

/// Shown whenever any app has a camera open.
struct InUseBadge: View {
    var body: some View {
        Label("In use", systemImage: "video.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.green)
            .help("An app has this camera open")
    }
}

func batterySymbol(_ p: Int) -> String {
    switch p {
    case ..<13: "battery.0percent"
    case ..<38: "battery.25percent"
    case ..<63: "battery.50percent"
    case ..<88: "battery.75percent"
    default: "battery.100percent"
    }
}

struct DeviceRow: View {
    @ObservedObject var m: Model
    let kind: Kind
    let row: Row
    let index: Int
    let count: Int
    @State private var hover = false

    var body: some View {
        let live = row.dev != nil
        HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 12, alignment: .trailing)
            Image(systemName: symbol(for: row.dev, kind))
                .frame(width: 18)
                .foregroundStyle(row.isCurrent ? Color.accentColor : Color.secondary)
            Text(row.name)
                .lineLimit(1)
                .fontWeight(row.isCurrent ? .semibold : .regular)
            Spacer(minLength: 6)
            if let b = m.battery(for: row.dev), let p = minLevel(b) {
                Text("\(p)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(p <= 20 ? Color.red : Color.secondary)
            }
            if kind == .camera, m.camerasInUse.contains(row.uid) {
                InUseBadge()
            } else if row.blocked {
                Text("Never auto")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !live {
                Text("Not connected")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            if row.isCurrent {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .opacity(live ? 1 : 0.55)
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).fill(hover && live ? Color.primary.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if live { m.use(kind, row.uid) } }
        .help(live ? "Click to use now. Drag to reorder." : "Not connected. Drag to reorder.")
        .contextMenu {
            Button("Use now") { m.use(kind, row.uid) }.disabled(!live)
            Divider()
            Button("Move to top") { m.move(kind, row.uid, by: .min) }.disabled(index == 0)
            Button("Move up") { m.move(kind, row.uid, by: -1) }.disabled(index == 0)
            Button("Move down") { m.move(kind, row.uid, by: 1) }.disabled(index == count - 1)
            Button("Move to bottom") { m.move(kind, row.uid, by: .max) }.disabled(index == count - 1)
            Divider()
            Toggle("Never auto-select", isOn: Binding(get: { row.blocked }, set: { _ in m.toggleBlock(kind, row.uid) }))
            Button("Forget") { m.forget(kind, row.uid) }.disabled(live)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(row.isCurrent ? [.isSelected, .isButton] : .isButton)
    }

    private func minLevel(_ b: Battery) -> Int? {
        [b.left, b.right].compactMap { $0 }.min() ?? b.single
    }
}
