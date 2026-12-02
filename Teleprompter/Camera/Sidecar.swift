import Foundation
import CryptoKit
import UIKit

/// Collects everything that happens during a take and writes <video>.json next to it.
/// All times are seconds on the video's own clock (first frame = 0). Thread-safe.
final class Sidecar {
    private let lock = NSLock()
    private var controlChanges: [[String: Any]] = []
    private var prompterLog: [[String: Any]] = []
    private var retakes: [[String: Any]] = []
    private var warnings: [[String: Any]] = []

    let preset: Preset
    let startedAt = Date()
    let scriptName: String
    let scriptHash: String
    let lens: String
    let cameraPosition: String

    /// Returns the current time on the video clock.
    var clock: () -> Double = { 0 }

    init(preset: Preset, scriptName: String, scriptText: String, lens: String, position: String) {
        self.preset = preset
        self.scriptName = scriptName
        self.scriptHash = SHA256.hash(data: Data(scriptText.utf8)).map { String(format: "%02x", $0) }.joined()
        self.lens = lens
        self.cameraPosition = position
    }

    private func add(_ entry: [String: Any], to keyPath: ReferenceWritableKeyPath<Sidecar, [[String: Any]]>, time: Double?) {
        var e = entry
        e["t"] = Self.round3(time ?? clock())
        lock.lock()
        self[keyPath: keyPath].append(e)
        lock.unlock()
    }

    func control(_ what: String, _ values: [String: Any], time: Double? = nil) {
        var e = values
        e["control"] = what
        add(e, to: \.controlChanges, time: time)
    }

    func prompter(_ event: String, _ values: [String: Any], time: Double? = nil) {
        var e = values
        e["event"] = event
        add(e, to: \.prompterLog, time: time)
    }

    func retake(line: Int, time: Double? = nil) {
        add(["line": line], to: \.retakes, time: time)
    }

    func warning(_ kind: String, _ detail: String, time: Double? = nil) {
        add(["kind": kind, "detail": detail], to: \.warnings, time: time)
    }

    /// Writes the sidecar next to the video. Returns its URL.
    @discardableResult
    func write(videoURL: URL, duration: Double, frames: Int, codec: String, width: Int, height: Int,
               fps: Int, requestedMbps: Double, audio: AudioConfig, mic: String) -> URL? {
        let size = (try? FileManager.default.attributesOfItem(atPath: videoURL.path)[.size] as? NSNumber)?.doubleValue ?? 0
        let achieved = duration > 0 ? size * 8 / duration / 1_000_000 : 0
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        lock.lock()
        let root: [String: Any] = [
            "schema": "aykcam-sidecar/1",
            "video": videoURL.lastPathComponent,
            "preset": preset.name,
            "settings": ConfigJSON.settingsObject(preset),
            "recording": [
                "startWallClock": iso.string(from: startedAt),
                "durationSec": Self.round3(duration),
                "frames": frames,
                "device": Self.deviceModel,
                "systemVersion": UIDevice.current.systemVersion,
                "camera": cameraPosition,
                "lens": lens,
                "codec": codec,
                "width": width,
                "height": height,
                "fps": fps,
                "requestedBitrateMbps": requestedMbps,
                "achievedBitrateMbps": Self.round3(achieved),
                "fileBytes": Int(size),
                "audio": [
                    "input": mic,
                    "format": audio.format.rawValue,
                    "sampleRate": audio.sampleRate,
                    "bitDepth": audio.bitDepth,
                    "aacKbps": audio.aacKbps,
                    "processing": audio.processing,
                    "gain": audio.gain.rawValue,
                ] as [String: Any],
            ] as [String: Any],
            "script": ["fileName": scriptName, "sha256": scriptHash],
            "controlChanges": controlChanges,
            "prompterLog": prompterLog,
            "retakes": retakes,
            "warnings": warnings,
        ]
        lock.unlock()

        let url = videoURL.deletingPathExtension().appendingPathExtension("json")
        do {
            try ConfigJSON.prettyData(root).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    static func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

    static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
