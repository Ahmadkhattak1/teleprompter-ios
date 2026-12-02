import SwiftUI

/// State chips for exposure, white balance and focus, a Lock-all button, and a small editor
/// that opens when you tap a chip. Works while framing and while recording (changes ramp smoothly).
struct QuickControls: View {
    enum Control: String { case exposure, whiteBalance, focus }

    @Environment(AppSettings.self) private var settings
    let camera: CameraController
    let vertical: Bool
    /// While recording only focus stays, to keep the screen clear.
    var recording: Bool = false
    @Binding var expanded: Control?

    /// Modes before "Lock all", restored when you tap it again.
    @State private var beforeLock: (ExposureMode, WhiteBalanceMode, FocusMode)?

    private var p: Preset { settings.active }
    /// Every control in the side column (horizontal mode) gets the same width, so they line up.
    static let columnWidth: CGFloat = 92
    private var allLocked: Bool {
        p.exposure.mode == .lock && p.whiteBalance.mode == .lock && p.focus.mode == .lock
    }

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            if recording {
                chip(.focus, text: focusText, active: p.focus.mode != .auto)
            } else {
                fullSet
            }
        }
    }

    @ViewBuilder private var fullSet: some View {
            Button {
                settings.orientation = settings.orientation == .landscape ? .vertical : .landscape
            } label: {
                Label(settings.orientation == .landscape ? "16:9" : "9:16",
                      systemImage: settings.orientation == .landscape ? "rectangle" : "rectangle.portrait")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(width: vertical ? Self.columnWidth : nil)
                    .frame(minWidth: 44, minHeight: 36)
                    .background(Capsule().fill(.black.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settings.orientation == .landscape ? "Horizontal. Switch to vertical" : "Vertical. Switch to horizontal")
            chip(.exposure, text: exposureText, active: p.exposure.mode != .auto)
            chip(.whiteBalance, text: wbText, active: p.whiteBalance.mode != .auto)
            chip(.focus, text: focusText, active: p.focus.mode != .auto)
            Button(action: toggleLockAll) {
                Image(systemName: allLocked ? "lock.fill" : "lock.open")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(allLocked ? .yellow : .white)
                    .frame(width: vertical ? Self.columnWidth : 44, height: 36)
                    .background(Capsule().fill(.black.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(allLocked ? "Unlock all" : "Lock exposure, white balance and focus")
            Button {
                settings.active.aids.zebras.toggle()
            } label: {
                Text("ZEB")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(p.aids.zebras ? .yellow : .white.opacity(0.7))
                    .strikethrough(!p.aids.zebras)
                    .frame(width: vertical ? Self.columnWidth : 48, height: 36)
                    .background(Capsule().fill(.black.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(p.aids.zebras ? "Turn zebras off" : "Turn zebras on")
            if p.camera.position == .front {
                Button {
                    settings.active.ui.screenFlash.toggle()
                } label: {
                    Image(systemName: p.ui.screenFlash ? "bolt.fill" : "bolt.slash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(p.ui.screenFlash ? .yellow : .white.opacity(0.8))
                        .frame(width: vertical ? Self.columnWidth : 44, height: 36)
                        .background(Capsule().fill(.black.opacity(0.5)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(p.ui.screenFlash ? "Turn screen flash off" : "Turn screen flash on")
            }
    }

    private func chip(_ c: Control, text: String, active: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { expanded = expanded == c ? nil : c }
        } label: {
            Text(text)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(active ? .yellow : .white)
                .padding(.horizontal, 10)
                .frame(width: vertical ? Self.columnWidth : nil)
                .frame(minWidth: 44, minHeight: 36)
                .background(Capsule().fill(expanded == c ? Color.white.opacity(0.25) : Color.black.opacity(0.5)))
        }
        .buttonStyle(.plain)
    }

    private var exposureText: String {
        switch p.exposure.mode {
        case .auto: return p.exposure.bias == 0 ? "AE Auto" : String(format: "AE %+.1f", p.exposure.bias)
        case .lock: return "AE Locked"
        case .manual: return "ISO \(Int(p.exposure.iso)) \(p.exposure.shutter)"
        }
    }

    private var wbText: String {
        switch p.whiteBalance.mode {
        case .auto: return "WB Auto"
        case .lock: return "WB Locked"
        case .kelvin: return "WB \(Int(p.whiteBalance.kelvin))K"
        default: return "WB \(Int(p.whiteBalance.mode.presetKelvin ?? 0))K"
        }
    }

    private var focusText: String {
        switch p.focus.mode {
        case .auto: return "AF Auto"
        case .lock: return "AF Locked"
        case .manual: return String(format: "MF %.2f", p.focus.position)
        }
    }

    private func toggleLockAll() {
        if allLocked {
            let prev = beforeLock ?? (.auto, .auto, .auto)
            settings.active.exposure.mode = prev.0
            settings.active.whiteBalance.mode = prev.1
            settings.active.focus.mode = prev.2
            beforeLock = nil
        } else {
            beforeLock = (p.exposure.mode, p.whiteBalance.mode, p.focus.mode)
            settings.active.exposure.mode = .lock
            settings.active.whiteBalance.mode = .lock
            settings.active.focus.mode = .lock
        }
    }
}

/// The editor card for one control.
struct QuickControlEditor: View {
    @Environment(AppSettings.self) private var settings
    let camera: CameraController
    let control: QuickControls.Control
    let onClose: () -> Void

    var body: some View {
        @Bindable var settings = settings
        let p = settings.active
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.subheadline.weight(.bold))
                Spacer()
                Text(reading).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                        .frame(width: 44, height: 32)
                }
                .buttonStyle(.plain)
            }
            switch control {
            case .exposure:
                Picker("", selection: $settings.active.exposure.mode) {
                    Text("Auto").tag(ExposureMode.auto)
                    Text("Lock").tag(ExposureMode.lock)
                    Text("Manual").tag(ExposureMode.manual)
                }
                .pickerStyle(.segmented)
                if p.exposure.mode == .auto {
                    SliderRow(title: "Brightness", value: $settings.active.exposure.bias, range: -2...2, step: 0.1, format: "%+.1f EV")
                    Toggle("Meter on the face", isOn: $settings.active.exposure.faceMetering)
                } else if p.exposure.mode == .manual {
                    SliderRow(title: "ISO", value: isoBinding,
                              range: Double(camera.isoRange.lowerBound)...Double(camera.isoRange.upperBound), step: 1, format: "%.0f")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Shutter")
                            Spacer()
                            Text(p.exposure.shutter).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: shutterBinding, in: 0...1)
                    }
                }
            case .whiteBalance:
                Picker("", selection: $settings.active.whiteBalance.mode) {
                    Text("Auto").tag(WhiteBalanceMode.auto)
                    Text("Lock").tag(WhiteBalanceMode.lock)
                    Text("Kelvin").tag(WhiteBalanceMode.kelvin)
                }
                .pickerStyle(.segmented)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach([WhiteBalanceMode.daylight, .cloudy, .shade, .tungsten, .fluorescent], id: \.self) { m in
                            Button {
                                settings.active.whiteBalance.mode = m
                            } label: {
                                Text("\(m.label) \(Int(m.presetKelvin ?? 0))K")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .frame(minHeight: 36)
                                    .background(Capsule().fill(p.whiteBalance.mode == m ? Color.yellow : Color.white.opacity(0.15)))
                                    .foregroundStyle(p.whiteBalance.mode == m ? .black : .white)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if p.whiteBalance.mode == .kelvin {
                    SliderRow(title: "Temperature", value: $settings.active.whiteBalance.kelvin, range: 2500...8000, step: 50, format: "%.0f K")
                }
            case .focus:
                Picker("", selection: $settings.active.focus.mode) {
                    Text("Auto").tag(FocusMode.auto)
                    Text("Lock").tag(FocusMode.lock)
                    Text("Manual").tag(FocusMode.manual)
                }
                .pickerStyle(.segmented)
                if p.focus.mode == .auto {
                    Toggle("Follow the face", isOn: $settings.active.focus.faceTracking)
                    Text("Tap the picture to focus somewhere else.").font(.caption).foregroundStyle(.secondary)
                } else if p.focus.mode == .manual {
                    SliderRow(title: "Distance (near → far)", value: $settings.active.focus.position, range: 0...1, step: 0.01, format: "%.2f")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 380)
        .background(RoundedRectangle(cornerRadius: 18).fill(.ultraThinMaterial))
        .environment(\.colorScheme, .dark)
    }

    private var title: String {
        switch control {
        case .exposure: return "Exposure"
        case .whiteBalance: return "White balance"
        case .focus: return "Focus"
        }
    }

    private var reading: String {
        switch control {
        case .exposure: return "ISO \(Int(camera.isoReading)) · \(CameraController.shutterString(camera.shutterReading))"
        case .whiteBalance: return "\(Int(camera.kelvinReading.rounded())) K"
        case .focus: return String(format: "%.2f", camera.lensPositionReading)
        }
    }

    private var isoBinding: Binding<Double> {
        Binding(get: { settings.active.exposure.iso },
                set: { settings.active.exposure.iso = $0.rounded() })
    }

    /// 0…1 slider mapped on a log scale across the allowed shutter range (never longer than one frame).
    private var shutterBinding: Binding<Double> {
        let lo = log(max(camera.shutterRange.lowerBound, 1.0 / 20000))
        let hi = log(max(camera.shutterRange.upperBound, camera.shutterRange.lowerBound * 2))
        return Binding(
            get: {
                let s = settings.active.exposure.shutterSeconds ?? 1.0 / 60
                return min(max((log(s) - lo) / (hi - lo), 0), 1)
            },
            set: { t in
                let s = exp(lo + (hi - lo) * t)
                settings.active.exposure.shutter = "1/\(Int((1 / s).rounded()))"
            })
    }
}
