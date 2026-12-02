import SwiftUI
import CoreMotion
import Observation

/// Reads the phone's tilt from the motion sensors, only while the level is shown.
@Observable
final class LevelMeter {
    /// Side-to-side tilt relative to the screen's "down", degrees (0 = straight).
    var roll: Double = 0
    /// Forward / back tilt, degrees (0 = phone standing upright).
    var pitch: Double = 0

    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored var layout: LayoutKey = .portrait

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let g = data?.gravity else { return }
            let angle = atan2(g.y, g.x) * 180 / .pi
            let down: Double
            switch self.layout {
            case .portrait: down = -90
            case .landscapeCameraLeft: down = 0      // top of phone to the left: right edge is down
            case .landscapeCameraRight: down = 180
            }
            var r = angle - down
            while r > 180 { r -= 360 }
            while r < -180 { r += 360 }
            self.roll = r
            self.pitch = asin(max(-1, min(1, g.z))) * 180 / .pi
        }
    }

    func stop() { motion.stopDeviceMotionUpdates() }
}

/// Tripod level: a horizon line that turns green when the phone is straight, plus roll and pitch.
struct LevelOverlay: View {
    let layout: LayoutKey
    @State private var meter = LevelMeter()
    @State private var wasLevel = false

    private var level: Bool { abs(meter.roll) < 0.5 }
    private var upright: Bool { abs(meter.pitch) < 1 }

    var body: some View {
        let color: Color = level ? .green : .white
        ZStack {
            // Fixed reference marks.
            HStack {
                Rectangle().fill(.white.opacity(0.6)).frame(width: 40, height: 2)
                Spacer()
                Rectangle().fill(.white.opacity(0.6)).frame(width: 40, height: 2)
            }
            .frame(width: 300)
            // Horizon that tilts with the phone.
            Rectangle()
                .fill(color)
                .frame(width: 200, height: 3)
                .rotationEffect(.degrees(-meter.roll))
                .shadow(radius: 2)
            VStack(spacing: 4) {
                Spacer().frame(height: 50)
                Text(String(format: "Tilt %+.1f°   Forward/back %+.1f°", meter.roll, meter.pitch))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.black.opacity(0.6)))
                HStack(spacing: 10) {
                    Label(level ? "Straight" : "Tilted", systemImage: level ? "checkmark.circle.fill" : "arrow.left.and.right")
                        .foregroundStyle(level ? .green : .yellow)
                    Label(upright ? "Upright" : "Leaning", systemImage: upright ? "checkmark.circle.fill" : "arrow.up.and.down")
                        .foregroundStyle(upright ? .green : .yellow)
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(.black.opacity(0.6)))
            }
        }
        .allowsHitTesting(false)
        .onAppear { meter.layout = layout; meter.start() }
        .onDisappear { meter.stop() }
        .onChange(of: layout) { _, l in meter.layout = l }
        .onChange(of: level) { _, now in
            if now && !wasLevel { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            wasLevel = now
        }
    }
}
