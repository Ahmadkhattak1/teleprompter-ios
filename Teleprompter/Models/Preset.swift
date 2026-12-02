import Foundation
import SwiftUI

// Every setting lives in a Preset. Field names are the JSON keys of schema "aykcam/1".
// Each struct has defaults for every field, so a partial JSON (or an older saved file)
// is merged onto the defaults instead of failing.

enum CameraPosition: String, Codable, CaseIterable { case front, back }

struct CameraConfig: Codable, Equatable {
    var position: CameraPosition = .front
    /// Physical lens label: "0.5x", "1x", "4x"… (front camera is always "1x").
    var lens: String = "1x"
    var mirrorPreview: Bool = true
    /// Fill the screen with the camera picture (no black bars), so the text can show right up to the edge.
    var previewFill: Bool = false
}

enum RecordOrientation: String, Codable, CaseIterable { case landscape, vertical }
enum Resolution: String, Codable, CaseIterable {
    case uhd4k = "4k", hd1080 = "1080p"
    /// Optional 4:3 mode that uses more of the sensor (more picture above and below in horizontal,
    /// more at the sides in vertical). Off unless chosen.
    case full43 = "4k43"
    var height: Int32 {
        switch self { case .uhd4k: return 2160; case .hd1080: return 1080; case .full43: return 3024 }
    }
    var width: Int32 {
        switch self { case .uhd4k: return 3840; case .hd1080: return 1920; case .full43: return 4032 }
    }
    var label: String {
        switch self { case .uhd4k: return "4K"; case .hd1080: return "1080p"; case .full43: return "4K 4:3 (more of the sensor)" }
    }
    var shortLabel: String {
        switch self { case .uhd4k: return "4K"; case .hd1080: return "1080p"; case .full43: return "4K 4:3" }
    }
    var is43: Bool { self == .full43 }
}
enum FrameRate: Int, Codable, CaseIterable { case fps24 = 24, fps25 = 25, fps30 = 30, fps60 = 60 }
enum Codec: String, Codable, CaseIterable {
    case hevc, h264
    var label: String { self == .hevc ? "HEVC" : "H.264" }
}
enum Colour: String, Codable, CaseIterable { case sdr, hdr }
enum Stabilization: String, Codable, CaseIterable { case off, standard, cinematic }
enum AntiBanding: String, Codable, CaseIterable { case auto, hz50 = "50", hz60 = "60", off }

enum Bitrate: Codable, Equatable, Hashable {
    case standard, high, max
    case custom(Double)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Double.self) { self = .custom(v); return }
        switch try c.decode(String.self) {
        case "standard": self = .standard
        case "high": self = .high
        case "max": self = .max
        default:
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "bitrateMbps must be a number or standard, high, max")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .standard: try c.encode("standard")
        case .high: try c.encode("high")
        case .max: try c.encode("max")
        case .custom(let v): try c.encode(v)
        }
    }

    /// Mbps for a format. Base table: 4K30 HEVC = 35 / 50 / 100.
    func mbps(_ f: FormatConfig) -> Double {
        let base: Double
        switch self {
        case .custom(let v): return v
        case .standard: base = 35
        case .high: base = 50
        case .max: base = 100
        }
        let pixels: Double
        switch f.resolution {
        case .uhd4k: pixels = 1.0
        case .hd1080: pixels = 0.3
        case .full43: pixels = 1.47
        }
        let fps = Double(f.fps.rawValue) / 30
        let codec = f.codec == .h264 ? 1.6 : 1.0
        return (base * pixels * fps * codec).rounded()
    }

    var label: String {
        switch self {
        case .standard: return "Standard"
        case .high: return "High"
        case .max: return "Max"
        case .custom: return "Custom"
        }
    }
}

struct FormatConfig: Codable, Equatable {
    var orientation: RecordOrientation = .landscape
    var resolution: Resolution = .uhd4k
    var fps: FrameRate = .fps30
    var codec: Codec = .hevc
    var bitrateMbps: Bitrate = .high
    var colour: Colour = .sdr
    var stabilization: Stabilization = .off
    var antiBanding: AntiBanding = .auto

    var mbps: Double { bitrateMbps.mbps(self) }
}

enum ExposureMode: String, Codable, CaseIterable { case auto, lock, manual }
struct ExposureConfig: Codable, Equatable {
    var mode: ExposureMode = .auto
    var faceMetering: Bool = true
    var bias: Double = 0
    var iso: Double = 200
    var shutter: String = "1/60"

    /// "1/50" -> 0.02 seconds.
    var shutterSeconds: Double? {
        let parts = shutter.split(separator: "/")
        if parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b > 0 { return a / b }
        return Double(shutter)
    }
}

enum WhiteBalanceMode: String, Codable, CaseIterable {
    case auto, lock, daylight, cloudy, shade, tungsten, fluorescent, kelvin
    var presetKelvin: Double? {
        switch self {
        case .daylight: return 5600
        case .cloudy: return 6500
        case .shade: return 7500
        case .tungsten: return 3200
        case .fluorescent: return 4000
        default: return nil
        }
    }
    var label: String { rawValue.capitalized }
}
struct WhiteBalanceConfig: Codable, Equatable {
    var mode: WhiteBalanceMode = .auto
    var kelvin: Double = 5600
}

enum FocusMode: String, Codable, CaseIterable { case auto, lock, manual }
struct FocusConfig: Codable, Equatable {
    var mode: FocusMode = .auto
    var faceTracking: Bool = true
    var position: Double = 0.5
}

enum AudioFormat: String, Codable, CaseIterable { case pcm, aac }
enum GainMode: String, Codable, CaseIterable { case manual, auto }
struct AudioConfig: Codable, Equatable {
    /// "builtin", or the name of a wired / USB input as the phone lists it.
    var input: String = "builtin"
    var sampleRate: Int = 48000
    var bitDepth: Int = 24
    var format: AudioFormat = .pcm
    var aacKbps: Int = 256
    var processing: Bool = false
    var gain: GainMode = .manual
    /// -20…+20, 0 = the phone's middle input gain. (iOS has no true dB gain control.)
    var gainDb: Double = 0
}

struct KeyMap: Codable, Equatable {
    var playPause: [String] = ["space", "right", "pageDown", "return"]
    var backLine: [String] = ["left", "pageUp"]
    var faster: [String] = ["up"]
    var slower: [String] = ["down"]
    var retake: [String] = ["r"]
}

struct PrompterConfig: Codable, Equatable {
    var fontSize: Double = 36
    /// 0 = fill the box width; otherwise wrap after this many words.
    var wordsPerLine: Int = 0
    var textColour: String = "#FFFFFF"
    var backgroundColour: String = "#000000"
    var backgroundOpacity: Double = 0.55
    /// 1.0 = 30 points per second.
    var speed: Double = 1.0
    /// "nearLens" = default spot by the camera; "custom" = where you dragged it.
    var position: String = "nearLens"
    /// Custom boxes per screen layout: [x, y, width, height] as fractions of the screen.
    var boxes: [String: [Double]] = [:]
    var mirror: Bool = false
    var countdownSec: Int = 0
    var font: String = "system"          // system, rounded, serif, mono
    var weight: String = "semibold"      // regular, medium, semibold, bold, heavy
    var lineSpacing: Double = 10
    var alignment: String = "left"       // left, center, right, justified
    var cornerRadius: Double = 14
    var sidePadding: Double = 14
    /// 0 = no fade at the top.
    var fadeTop: Double = 0
    var fadeBottom: Double = 0.22
    /// Reading line: where the current line sits in the box, from the top (0…0.8).
    var startLine: Double = 0.12
    /// Start scrolling when recording starts (after the countdown), stop when it stops.
    var linkToRecord: Bool = true
    var startDelaySec: Double = 0
    var keys: KeyMap = KeyMap()
    /// Scroll only while you're speaking; pause when you go quiet. Works in any language, on device.
    var voicePaced: Bool = false
    /// Mic level (dBFS) that counts as speaking.
    var voiceThresholdDb: Double = -40
    /// How long a silence must last before scrolling stops (covers gaps between words).
    var voiceHoldSec: Double = 0.8

    static let basePointsPerSecond = 30.0
    var pointsPerSecond: Double { speed * Self.basePointsPerSecond }
}

enum GuideMode: String, Codable, CaseIterable { case off, centre, thirds, both }
struct AidsConfig: Codable, Equatable {
    /// Off by default (Ahmad found them distracting on fast moves); one tap on the ZEB chip.
    var zebras: Bool = false
    var zebraThreshold: Double = 95
    var guide: GuideMode = .centre
    var ghostOpacity: Double = 0
    /// Tripod level overlay (shown on demand).
    var level: Bool = false
}

struct UIConfig: Codable, Equatable {
    var holdToStop: Bool = false
    var autoHideSec: Double = 3
    var maxBrightness: Bool = true
    var autoReview: Bool = true
    /// Volume buttons / Camera Control start and stop recording.
    var hardwareButtons: Bool = true
    /// Front camera only: the screen turns bright and partly white to light your face.
    var screenFlash: Bool = false
    /// How white the screen goes (0.3 = light tint, 0.9 = almost solid white).
    var screenFlashStrength: Double = 0.6
}

enum SaveLocation: String, Codable, CaseIterable { case photos, files }
struct FilesConfig: Codable, Equatable {
    var namePattern: String = "{preset}_take{NN}_{yyyyMMdd-HHmmss}"
    var sidecar: Bool = true
    var dndPrompt: Bool = true
    /// photos: "Save" moves the video into Photos (sidecar stays in Files).
    /// files: video and sidecar both stay in the app's Files folder.
    var saveLocation: SaveLocation = .photos
}

struct Preset: Codable, Equatable, Identifiable {
    var name: String
    var camera = CameraConfig()
    var format = FormatConfig()
    var exposure = ExposureConfig()
    var whiteBalance = WhiteBalanceConfig()
    var focus = FocusConfig()
    var audio = AudioConfig()
    var prompter = PrompterConfig()
    var aids = AidsConfig()
    var ui = UIConfig()
    var files = FilesConfig()

    var id: String { name }

    init(name: String) { self.name = name }

    static var builtIn: [Preset] {
        var reel = Preset(name: "Reel 9:16")
        reel.format.orientation = .vertical
        var outdoor = Preset(name: "Outdoor")
        outdoor.whiteBalance.mode = .daylight
        outdoor.aids.zebraThreshold = 90
        return [Preset(name: "Long-form 16:9"), reel, outdoor]
    }
}

// MARK: - Helpers used by views

extension PrompterConfig {
    var textUIColor: UIColor { UIColor(hex: textColour) ?? .white }
    var backgroundUIColor: UIColor { UIColor(hex: backgroundColour) ?? .black }

    var fontDesign: UIFontDescriptor.SystemDesign {
        switch font {
        case "rounded": return .rounded
        case "serif": return .serif
        case "mono": return .monospaced
        default: return .default
        }
    }

    var uiWeight: UIFont.Weight {
        switch weight {
        case "regular": return .regular
        case "medium": return .medium
        case "bold": return .bold
        case "heavy": return .heavy
        default: return .semibold
        }
    }

    var textAlignment: NSTextAlignment {
        switch alignment {
        case "center": return .center
        case "right": return .right
        case "justified": return .justified
        default: return .left
        }
    }
}

extension UIColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}
