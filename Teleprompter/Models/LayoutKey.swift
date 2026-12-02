import UIKit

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
