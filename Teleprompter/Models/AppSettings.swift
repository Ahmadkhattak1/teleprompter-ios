import Foundation
import UIKit
import Observation

/// Holds all presets and which one is active. Saved to disk on every change and
/// restored on launch. Only "Reset to defaults" puts things back.
@Observable
final class AppSettings {
    var presets: [Preset] { didSet { save() } }
    var activePresetName: String { didSet { save() } }
    var selectedScriptID: UUID? { didSet { save() } }
    /// Take numbers for the {NN} part of file names, per preset.
    var takeCounters: [String: Int] { didSet { save() } }

    private let storageKey = "settings.v2"

    /// Horizontal or vertical. Not part of any preset: it stays the same when you switch presets.
    var orientation: RecordOrientation {
        didSet { UserDefaults.standard.set(orientation.rawValue, forKey: "orientation") }
    }

    /// The active preset (with the current orientation). Writing to it saves it.
    var active: Preset {
        get {
            var p = presets.first { $0.name == activePresetName } ?? presets.first ?? Preset(name: "Default")
            p.format.orientation = orientation
            return p
        }
        set {
            if newValue.format.orientation != orientation { orientation = newValue.format.orientation }
            if let i = presets.firstIndex(where: { $0.name == activePresetName }) {
                presets[i] = newValue
            } else {
                presets.append(newValue)
                activePresetName = newValue.name
            }
        }
    }

    init() {
        var loadedPresets: [Preset] = []
        var loadedActive = ""
        var loadedScript: UUID?
        var loadedCounters: [String: Int] = [:]

        if let data = UserDefaults.standard.data(forKey: "settings.v2"),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            // Merge each saved preset onto the defaults so new settings added in an
            // app update get their defaults instead of wiping what was saved.
            if let list = root["presets"] as? [[String: Any]] {
                for dict in list {
                    let name = dict["name"] as? String ?? "Preset"
                    if let p = try? ConfigJSON.merged(base: Preset(name: name), patch: dict) {
                        loadedPresets.append(p)
                    }
                }
            }
            loadedActive = root["activePreset"] as? String ?? ""
            if let s = root["selectedScriptID"] as? String { loadedScript = UUID(uuidString: s) }
            loadedCounters = root["takeCounters"] as? [String: Int] ?? [:]
        }
        if loadedPresets.isEmpty { loadedPresets = Preset.builtIn }
        // One-time: zebras became off by default.
        if !UserDefaults.standard.bool(forKey: "migrated.zebrasOff") {
            for i in loadedPresets.indices { loadedPresets[i].aids.zebras = false }
            UserDefaults.standard.set(true, forKey: "migrated.zebrasOff")
        }
        // One-time: tap to stop and no countdown became the defaults.
        if !UserDefaults.standard.bool(forKey: "migrated.tapStopNoCountdown") {
            for i in loadedPresets.indices {
                loadedPresets[i].ui.holdToStop = false
                loadedPresets[i].prompter.countdownSec = 0
            }
            UserDefaults.standard.set(true, forKey: "migrated.tapStopNoCountdown")
        }
        // One-time: the preview shows exactly the recorded frame (fit) by default.
        if !UserDefaults.standard.bool(forKey: "migrated.previewFit") {
            for i in loadedPresets.indices { loadedPresets[i].camera.previewFill = false }
            UserDefaults.standard.set(true, forKey: "migrated.previewFit")
        }
        if !loadedPresets.contains(where: { $0.name == loadedActive }) { loadedActive = loadedPresets[0].name }

        presets = loadedPresets
        activePresetName = loadedActive
        if let raw = UserDefaults.standard.string(forKey: "orientation"), let o = RecordOrientation(rawValue: raw) {
            orientation = o
        } else {
            orientation = loadedPresets.first { $0.name == loadedActive }?.format.orientation ?? .landscape
        }
        selectedScriptID = loadedScript
        takeCounters = loadedCounters
    }

    func activate(_ name: String) {
        guard presets.contains(where: { $0.name == name }) else { return }
        activePresetName = name
    }

    /// Saves the current settings as a new preset (or overwrites one with that name) and switches to it.
    func saveActive(as name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var copy = active
        copy.name = trimmed
        if let i = presets.firstIndex(where: { $0.name == trimmed }) {
            presets[i] = copy
        } else {
            presets.append(copy)
        }
        activePresetName = trimmed
    }

    func deletePreset(_ name: String) {
        guard presets.count > 1 else { return }
        presets.removeAll { $0.name == name }
        if !presets.contains(where: { $0.name == activePresetName }) {
            activePresetName = presets[0].name
        }
    }

    func renameActive(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !presets.contains(where: { $0.name == trimmed }) else { return }
        var p = active
        let old = p.name
        p.name = trimmed
        if let i = presets.firstIndex(where: { $0.name == old }) { presets[i] = p }
        activePresetName = trimmed
    }

    /// Puts the active preset back to factory values (keeps its name).
    func resetActiveToDefaults() {
        let name = activePresetName
        active = Preset.builtIn.first { $0.name == name } ?? Preset(name: name)
    }

    /// Everything back to factory presets.
    func resetAll() {
        presets = Preset.builtIn
        activePresetName = presets[0].name
    }

    func nextTakeNumber(for preset: String) -> Int {
        let n = (takeCounters[preset] ?? 0) + 1
        takeCounters[preset] = n
        return n
    }

    // MARK: Prompter box per screen layout

    func box(for key: LayoutKey) -> NormRect {
        let p = active.prompter
        if p.position == "custom", let v = p.boxes[key.rawValue], v.count == 4 {
            return NormRect(x: v[0], y: v[1], w: v[2], h: v[3])
        }
        return key.defaultRect
    }

    func setBox(_ r: NormRect, for key: LayoutKey) {
        var p = active.prompter
        if p.position != "custom" {
            // Keep the default spots for the other layouts when switching to custom.
            for k in LayoutKey.allCases where p.boxes[k.rawValue] == nil {
                let d = k.defaultRect
                p.boxes[k.rawValue] = [d.x, d.y, d.w, d.h]
            }
        }
        p.position = "custom"
        p.boxes[key.rawValue] = [r.x, r.y, r.w, r.h]
        active.prompter = p
    }

    func resetBox(for key: LayoutKey) {
        var p = active.prompter
        let d = key.defaultRect
        p.boxes[key.rawValue] = [d.x, d.y, d.w, d.h]
        active.prompter = p
    }

    private func save() {
        guard let presetsData = try? JSONEncoder().encode(presets),
              let presetsJSON = try? JSONSerialization.jsonObject(with: presetsData) else { return }
        var root: [String: Any] = [
            "schema": ConfigJSON.schema,
            "presets": presetsJSON,
            "activePreset": activePresetName,
            "takeCounters": takeCounters,
        ]
        if let id = selectedScriptID { root["selectedScriptID"] = id.uuidString }
        if let data = try? JSONSerialization.data(withJSONObject: root) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

/// Where the text box sits, as fractions of the screen so it survives rotation.
struct NormRect: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    init(_ rect: CGRect, in size: CGSize) {
        let sw = max(size.width, 1), sh = max(size.height, 1)
        self.init(x: rect.minX / sw, y: rect.minY / sh, w: rect.width / sw, h: rect.height / sh)
    }

    func rect(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: y * size.height, width: w * size.width, height: h * size.height)
    }
}
