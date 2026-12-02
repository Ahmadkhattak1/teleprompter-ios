import SwiftUI
import AVFoundation
import Observation

// MARK: - Small value types

/// A color that can be saved to disk.
struct RGBA: Codable, Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    static let white = RGBA(r: 1, g: 1, b: 1)
    static let black = RGBA(r: 0, g: 0, b: 0)
    static let yellow = RGBA(r: 1, g: 0.86, b: 0.2)

    var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }
    var color: Color { Color(uiColor) }

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(_ color: Color) {
        var rr: CGFloat = 0, gg: CGFloat = 0, bb: CGFloat = 0, aa: CGFloat = 0
        UIColor(color).getRed(&rr, green: &gg, blue: &bb, alpha: &aa)
        self.init(r: Double(rr), g: Double(gg), b: Double(bb), a: Double(aa))
    }
}

enum FontChoice: String, Codable, CaseIterable, Identifiable {
    case system, rounded, serif, mono
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "Default (SF Pro)"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .mono: return "Monospaced"
        }
    }
    var design: UIFontDescriptor.SystemDesign {
        switch self {
        case .system: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .mono: return .monospaced
        }
    }
}

enum WeightChoice: String, Codable, CaseIterable, Identifiable {
    case regular, medium, semibold, bold, heavy
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var uiWeight: UIFont.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        }
    }
}

enum TextAlign: String, Codable, CaseIterable, Identifiable {
    case leading, center
    var id: String { rawValue }
    var label: String { self == .leading ? "Left" : "Center" }
    var nsAlignment: NSTextAlignment { self == .leading ? .natural : .center }
}

/// Everything about how the script looks and scrolls.
struct PrompterStyle: Codable, Equatable {
    var fontSize: Double = 34
    var font: FontChoice = .system
    var weight: WeightChoice = .semibold
    var lineSpacing: Double = 10
    var alignment: TextAlign = .leading
    var textColor: RGBA = .white
    var backgroundColor: RGBA = .black
    var backgroundOpacity: Double = 0.55
    var cornerRadius: Double = 14
    var horizontalPadding: Double = 14
    /// Fraction of the box height used for the fade at the top / bottom.
    var fadeTop: Double = 0.18
    var fadeBottom: Double = 0.22
    /// Where the first line starts, as a fraction of the box height (0 = top).
    var readingPosition: Double = 0.2
    var mirrorText: Bool = false

    /// Scroll speed in points per second.
    var speed: Double = 30
    /// If true, pressing record also starts the scroll, and stopping stops it.
    var linkScrollToRecord: Bool = true
    /// Seconds to wait after recording starts before the text moves (linked mode).
    var scrollStartDelay: Double = 1
}

enum VideoResolution: String, Codable, CaseIterable, Identifiable {
    case uhd4k = "4K"
    case hd1080 = "1080p"
    var id: String { rawValue }
    var height: Int32 { self == .uhd4k ? 2160 : 1080 }
}

enum FrameRate: Int, Codable, CaseIterable, Identifiable {
    case fps24 = 24, fps25 = 25, fps30 = 30, fps60 = 60
    var id: Int { rawValue }
}

enum VideoCodec: String, Codable, CaseIterable, Identifiable {
    case hevc, h264
    var id: String { rawValue }
    var label: String { self == .hevc ? "HEVC (smaller files)" : "H.264 (most compatible)" }
}

enum StabilizationChoice: String, Codable, CaseIterable, Identifiable {
    case off, standard, cinematic
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var mode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .standard: return .standard
        case .cinematic: return .cinematic
        }
    }
}

enum CameraSide: String, Codable { case front, back }

struct CaptureSettings: Codable, Equatable {
    var resolution: VideoResolution = .uhd4k
    var frameRate: FrameRate = .fps30
    var codec: VideoCodec = .hevc
    var hdr: Bool = false
    var stabilization: StabilizationChoice = .standard
    /// Front camera: flip the recorded file like a mirror.
    var mirrorFrontRecording: Bool = false
    /// Front camera: show the live preview like a mirror.
    var mirrorFrontPreview: Bool = true
    /// Fill the screen with the preview (crops edges) instead of showing the full frame.
    var previewFill: Bool = false
    /// Volume buttons / Camera Control start and stop recording.
    var hardwareButtonsRecord: Bool = true
    /// Open the review screen automatically after each take.
    var autoReview: Bool = true
}

/// Where the text box sits. Stored as fractions of the screen so it survives rotation.
struct NormRect: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    func rect(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: y * size.height, width: w * size.width, height: h * size.height)
    }

    init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    init(_ rect: CGRect, in size: CGSize) {
        let sw = max(size.width, 1), sh = max(size.height, 1)
        self.init(x: rect.minX / sw, y: rect.minY / sh, w: rect.width / sw, h: rect.height / sh)
    }
}

/// The three screen layouts. Landscape is split by which side the front camera is on,
/// so the text can sit right next to the lens either way you turn the phone.
enum LayoutKey: String, Codable {
    case portrait
    case landscapeCameraLeft
    case landscapeCameraRight

    var isLandscape: Bool { self != .portrait }

    var defaultRect: NormRect {
        switch self {
        case .portrait: return NormRect(x: 0.03, y: 0.04, w: 0.94, h: 0.34)
        case .landscapeCameraLeft: return NormRect(x: 0.0, y: 0.15, w: 0.52, h: 0.7)
        case .landscapeCameraRight: return NormRect(x: 0.48, y: 0.15, w: 0.52, h: 0.7)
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

// MARK: - App settings (saved automatically)

@Observable
final class AppSettings {
    var style: PrompterStyle { didSet { save() } }
    var capture: CaptureSettings { didSet { save() } }
    var layouts: [String: NormRect] { didSet { save() } }
    var cameraSide: CameraSide { didSet { save() } }
    var selectedScriptID: UUID? { didSet { save() } }

    private struct Stored: Codable {
        var style: PrompterStyle
        var capture: CaptureSettings
        var layouts: [String: NormRect]
        var cameraSide: CameraSide
        var selectedScriptID: UUID?
    }

    private let key = "settings.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: "settings.v1"),
           let s = try? JSONDecoder().decode(Stored.self, from: data) {
            style = s.style
            capture = s.capture
            layouts = s.layouts
            cameraSide = s.cameraSide
            selectedScriptID = s.selectedScriptID
        } else {
            style = PrompterStyle()
            capture = CaptureSettings()
            layouts = [:]
            cameraSide = .front
            selectedScriptID = nil
        }
    }

    func layout(for key: LayoutKey) -> NormRect {
        layouts[key.rawValue] ?? key.defaultRect
    }

    func setLayout(_ rect: NormRect, for key: LayoutKey) {
        layouts[key.rawValue] = rect
    }

    func resetLayout(for key: LayoutKey) {
        layouts[key.rawValue] = nil
    }

    private func save() {
        let s = Stored(style: style, capture: capture, layouts: layouts,
                       cameraSide: cameraSide, selectedScriptID: selectedScriptID)
        if let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
