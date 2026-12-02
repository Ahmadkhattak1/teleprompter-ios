import UIKit

/// The three screen layouts. Landscape is split by which side the front camera is on,
/// so the text can sit right next to the lens whichever way the phone is turned.
enum LayoutKey: String, Codable, CaseIterable {
    case portrait
    case landscapeCameraLeft
    case landscapeCameraRight

    var isLandscape: Bool { self != .portrait }

    /// Default spot: a narrow column right by the lens.
    var defaultRect: NormRect {
        switch self {
        case .portrait: return NormRect(x: 0.15, y: 0.0, w: 0.7, h: 0.36)
        case .landscapeCameraLeft: return NormRect(x: 0.0, y: 0.12, w: 0.36, h: 0.76)
        case .landscapeCameraRight: return NormRect(x: 0.64, y: 0.12, w: 0.36, h: 0.76)
        }
    }

    static func current(for size: CGSize) -> LayoutKey {
        guard size.width > size.height else { return .portrait }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        switch scene?.interfaceOrientation {
        case .landscapeRight: return .landscapeCameraLeft   // home indicator right, camera left
        case .landscapeLeft: return .landscapeCameraRight   // home indicator left, camera right
        default:
            return UIDevice.current.orientation == .landscapeRight ? .landscapeCameraRight : .landscapeCameraLeft
        }
    }
}
