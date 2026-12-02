import UIKit
import CoreMotion
import Observation

/// The three screen layouts. Landscape is split by which side the front camera is on,
/// so the text can sit right next to the lens whichever way the phone is turned.
enum LayoutKey: String, Codable, CaseIterable {
    case portrait
    case landscapeCameraLeft
    case landscapeCameraRight

    var isLandscape: Bool { self != .portrait }

    /// How much to turn the on-screen controls so they read upright (degrees, clockwise).
    var contentRotation: Double {
        switch self {
        case .portrait: return 0
        case .landscapeCameraLeft: return 90
        case .landscapeCameraRight: return -90
        }
    }

    /// Default spot: a narrow column right by the lens.
    var defaultRect: NormRect {
        switch self {
        case .portrait: return NormRect(x: 0.15, y: 0.0, w: 0.7, h: 0.36)
        case .landscapeCameraLeft: return NormRect(x: 0.0, y: 0.12, w: 0.36, h: 0.76)
        case .landscapeCameraRight: return NormRect(x: 0.64, y: 0.12, w: 0.36, h: 0.76)
        }
    }
}

/// Works out how the phone is physically held from the motion sensors, so the layout turns
/// with the phone even when Portrait Orientation Lock is on (like the Camera app).
@Observable
final class OrientationTracker {
    var layout: LayoutKey = .portrait

    @ObservationIgnored private let motion = CMMotionManager()

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 10
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let g = data?.gravity else { return }
            // Lying flat: keep the current layout.
            if abs(g.z) > 0.85 { return }
            let angle = atan2(g.y, g.x) * 180 / .pi   // -90 = upright portrait
            var next = self.layout
            // Wide bands with a dead zone between them, so it doesn't flip back and forth.
            if angle > -135 && angle < -45 { next = .portrait }
            // Gravity points along +x when the phone's right edge is down (top turned to the left).
            else if angle > -35 && angle < 25 { next = .landscapeCameraLeft }     // top of phone to the left
            else if angle > 155 || angle < -145 { next = .landscapeCameraRight }  // top of phone to the right
            if next != self.layout { self.layout = next }
        }
    }

    func stop() { motion.stopDeviceMotionUpdates() }
}
