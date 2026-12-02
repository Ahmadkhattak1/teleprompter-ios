import Foundation

/// Settings as JSON (schema "aykcam/1"): merge, validate, check and export.
enum ConfigJSON {
    static let schema = "aykcam/1"

    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let m): return m }
        }
    }

    // MARK: Encoding

    static func dictionary(_ preset: Preset) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(preset),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    static func prettyData(_ obj: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Full export: every preset and which one is active.
    static func export(presets: [Preset], active: String) -> String {
        let root: [String: Any] = [
            "schema": schema,
            "presets": presets.map(dictionary),
            "activePreset": active,
        ]
        return String(data: prettyData(root), encoding: .utf8) ?? "{}"
    }

    /// One preset in the "settings" form, used in the sidecar.
    static func settingsObject(_ preset: Preset) -> [String: Any] {
        var d = dictionary(preset)
        d.removeValue(forKey: "name")
        return ["schema": schema, "preset": preset.name, "settings": d]
    }

    // MARK: Merging

    static func deepMerge(_ base: [String: Any], _ patch: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in patch {
            if let b = base[k] as? [String: Any], let p = v as? [String: Any], k != "boxes" {
                out[k] = deepMerge(b, p)
            } else {
                out[k] = v
            }
        }
        return out
    }

    /// Applies only the keys present in `patch` on top of `base`.
    static func merged(base: Preset, patch: [String: Any]) throws -> Preset {
        let combined = deepMerge(dictionary(base), patch)
        let data = try JSONSerialization.data(withJSONObject: combined)
        do {
            return try JSONDecoder().decode(Preset.self, from: data)
        } catch let DecodingError.typeMismatch(_, ctx) {
            throw Failure.message("Wrong type at \(path(ctx.codingPath)).")
        } catch let DecodingError.dataCorrupted(ctx) {
            throw Failure.message("Bad value at \(path(ctx.codingPath)): \(ctx.debugDescription)")
        } catch let DecodingError.valueNotFound(_, ctx) {
            throw Failure.message("Missing value at \(path(ctx.codingPath)).")
        } catch let DecodingError.keyNotFound(key, ctx) {
            throw Failure.message("Missing key \(path(ctx.codingPath + [key])).")
        }
    }

    private static func path(_ keys: [CodingKey]) -> String {
        keys.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
    }

    /// Keys in `patch` that don't exist in the template.
    static func unknownKeys(_ patch: [String: Any], template: [String: Any], prefix: String = "") -> [String] {
        var result: [String] = []
        for (k, v) in patch {
            let full = prefix.isEmpty ? k : "\(prefix).\(k)"
            guard let t = template[k] else { result.append(full); continue }
            if full == "prompter.boxes" {
                if let boxes = v as? [String: Any] {
                    for bk in boxes.keys where LayoutKey(rawValue: bk) == nil { result.append("\(full).\(bk)") }
                }
                continue
            }
            if let sub = v as? [String: Any], let tsub = t as? [String: Any] {
                result += unknownKeys(sub, template: tsub, prefix: full)
            }
        }
        return result
    }

    // MARK: Validation

    /// Out-of-range values. Empty = valid.
    static func validate(_ p: Preset) -> [String] {
        var e: [String] = []
        func range(_ name: String, _ v: Double, _ lo: Double, _ hi: Double) {
            if v < lo || v > hi { e.append("\(p.name): \(name) must be \(fmt(lo))–\(fmt(hi)) (got \(fmt(v))).") }
        }
        if p.name.trimmingCharacters(in: .whitespaces).isEmpty { e.append("A preset needs a name.") }
        if case .custom(let v) = p.format.bitrateMbps { range("format.bitrateMbps", v, 1, 400) }
        range("exposure.bias", p.exposure.bias, -2, 2)
        range("exposure.iso", p.exposure.iso, 20, 12800)
        if p.exposure.shutterSeconds == nil { e.append("\(p.name): exposure.shutter must look like \"1/50\".") }
        else { range("exposure.shutter (seconds)", p.exposure.shutterSeconds!, 1.0 / 20000, 1) }
        range("whiteBalance.kelvin", p.whiteBalance.kelvin, 2500, 8000)
        range("focus.position", p.focus.position, 0, 1)
        if ![44100, 48000].contains(p.audio.sampleRate) { e.append("\(p.name): audio.sampleRate must be 48000 or 44100.") }
        if ![16, 24].contains(p.audio.bitDepth) { e.append("\(p.name): audio.bitDepth must be 16 or 24.") }
        range("audio.aacKbps", Double(p.audio.aacKbps), 64, 320)
        range("audio.gainDb", p.audio.gainDb, -20, 20)
        range("prompter.fontSize", p.prompter.fontSize, 12, 150)
        range("prompter.wordsPerLine", Double(p.prompter.wordsPerLine), 0, 30)
        range("prompter.speed", p.prompter.speed, 0.1, 10)
        range("prompter.countdownSec", Double(p.prompter.countdownSec), 0, 10)
        range("prompter.backgroundOpacity", p.prompter.backgroundOpacity, 0, 1)
        range("prompter.lineSpacing", p.prompter.lineSpacing, 0, 80)
        range("prompter.fadeTop", p.prompter.fadeTop, 0, 0.5)
        range("prompter.fadeBottom", p.prompter.fadeBottom, 0, 0.5)
        range("prompter.startLine", p.prompter.startLine, 0, 0.8)
        range("prompter.startDelaySec", p.prompter.startDelaySec, 0, 10)
        if UIColorHex.isValid(p.prompter.textColour) == false { e.append("\(p.name): prompter.textColour must be like \"#FFFFFF\".") }
        if UIColorHex.isValid(p.prompter.backgroundColour) == false { e.append("\(p.name): prompter.backgroundColour must be like \"#000000\".") }
        if !["nearLens", "custom"].contains(p.prompter.position) { e.append("\(p.name): prompter.position must be nearLens or custom.") }
        if !["system", "rounded", "serif", "mono"].contains(p.prompter.font) { e.append("\(p.name): prompter.font must be system, rounded, serif or mono.") }
        if !["regular", "medium", "semibold", "bold", "heavy"].contains(p.prompter.weight) { e.append("\(p.name): prompter.weight is not valid.") }
        if !["left", "center", "right", "justified"].contains(p.prompter.alignment) { e.append("\(p.name): prompter.alignment must be left, center, right or justified.") }
        for (k, v) in p.prompter.boxes where v.count != 4 { e.append("\(p.name): prompter.boxes.\(k) needs 4 numbers.") }
        range("aids.zebraThreshold", p.aids.zebraThreshold, 90, 100)
        range("aids.ghostOpacity", p.aids.ghostOpacity, 0, 1)
        range("ui.autoHideSec", p.ui.autoHideSec, 0, 60)
        if p.files.namePattern.trimmingCharacters(in: .whitespaces).isEmpty { e.append("\(p.name): files.namePattern can't be empty.") }
        return e
    }

    private static func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%g", v)
    }

    // MARK: Check & apply

    struct CheckResult {
        var changes: [String] = []
        var errors: [String] = []
        var warnings: [String] = []
        var presets: [Preset] = []
        var activePreset: String = ""
        var canApply: Bool { errors.isEmpty && !presets.isEmpty }
    }

    static func check(_ text: String, presets current: [Preset], active: String) -> CheckResult {
        var r = CheckResult()
        guard let data = text.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data),
              let root = any as? [String: Any] else {
            r.errors.append("This isn't valid JSON (it must be one { … } object).")
            return r
        }
        let allowedTop: Set<String> = ["schema", "settings", "presets", "activePreset"]
        for k in root.keys where !allowedTop.contains(k) { r.errors.append("Unknown key \"\(k)\".") }
        guard let s = root["schema"] as? String else {
            r.errors.append("Missing \"schema\": \"\(schema)\".")
            return r
        }
        guard s == schema else {
            r.errors.append("Unknown schema \"\(s)\". This app reads \"\(schema)\".")
            return r
        }

        let template = dictionary(Preset(name: "template"))
        var presets = current
        var activeName = active

        if let list = root["presets"] {
            guard let arr = list as? [[String: Any]] else {
                r.errors.append("\"presets\" must be a list of objects.")
                return r
            }
            for (i, dict) in arr.enumerated() {
                guard let name = dict["name"] as? String, !name.isEmpty else {
                    r.errors.append("presets[\(i)] needs a \"name\".")
                    continue
                }
                for k in unknownKeys(dict, template: template) { r.errors.append("\(name): unknown key \"\(k)\".") }
                do {
                    let p = try merged(base: Preset(name: name), patch: dict)
                    if let j = presets.firstIndex(where: { $0.name == name }) { presets[j] = p } else { presets.append(p) }
                } catch {
                    r.errors.append("\(name): \(error.localizedDescription)")
                }
            }
        }

        if let a = root["activePreset"] {
            guard let name = a as? String else {
                r.errors.append("\"activePreset\" must be a preset name.")
                return r
            }
            if !presets.contains(where: { $0.name == name }) {
                // Forgiving: a missing preset is created (built-in defaults if it's a built-in name),
                // and "settings" below fills it in.
                let base = Preset.builtIn.first(where: { $0.name == name }) ?? Preset(name: name)
                presets.append(base)
            }
            activeName = name
        }

        if let st = root["settings"] {
            guard let patch = st as? [String: Any] else {
                r.errors.append("\"settings\" must be an object.")
                return r
            }
            for k in unknownKeys(patch, template: template) where k != "name" { r.errors.append("settings: unknown key \"\(k)\".") }
            // "settings" with a new "name" saves the result as a new preset (based on the active one).
            if let newName = patch["name"] as? String, !newName.isEmpty, newName != activeName {
                if !presets.contains(where: { $0.name == newName }) {
                    var copy = presets.first(where: { $0.name == activeName }) ?? Preset(name: newName)
                    copy.name = newName
                    presets.append(copy)
                }
                activeName = newName
            }
            if let j = presets.firstIndex(where: { $0.name == activeName }) {
                do {
                    var p = try merged(base: presets[j], patch: patch)
                    p.name = presets[j].name
                    presets[j] = p
                } catch {
                    r.errors.append("settings: \(error.localizedDescription)")
                }
            } else {
                do {
                    let p = try merged(base: Preset(name: activeName), patch: patch)
                    var q = p; q.name = activeName
                    presets.append(q)
                } catch {
                    r.errors.append("settings: \(error.localizedDescription)")
                }
            }
        }

        if root["settings"] == nil && root["presets"] == nil && root["activePreset"] == nil {
            r.errors.append("Nothing to apply: add \"settings\", \"presets\" or \"activePreset\".")
        }

        for p in presets { r.errors += validate(p) }
        guard r.errors.isEmpty else { return r }

        // Changes, old -> new.
        for p in presets {
            if let old = current.first(where: { $0.name == p.name }) {
                let a = flatten(dictionary(old)), b = flatten(dictionary(p))
                for key in Set(a.keys).union(b.keys).sorted() where a[key] != b[key] {
                    r.changes.append("\(p.name) › \(key): \(a[key] ?? "–") → \(b[key] ?? "–")")
                }
            } else {
                r.changes.append("New preset \"\(p.name)\"")
            }
        }
        if activeName != active { r.changes.append("Active preset: \(active) → \(activeName)") }
        if r.changes.isEmpty { r.changes.append("No changes: these settings are already in place.") }

        // Hardware warnings for every changed or new preset.
        for p in presets where current.first(where: { $0.name == p.name }) != p {
            r.warnings += CameraCapabilities.query(position: p.camera.position).problems(for: p).map { "\(p.name): \($0)" }
        }
        r.presets = presets
        r.activePreset = activeName
        return r
    }

    static func flatten(_ dict: [String: Any], prefix: String = "") -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in dict {
            let key = prefix.isEmpty ? k : "\(prefix).\(k)"
            if key == "name" { continue }
            if let sub = v as? [String: Any], key != "prompter.boxes" {
                out.merge(flatten(sub, prefix: key)) { $1 }
            } else if let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .sortedKeys]),
                      let s = String(data: d, encoding: .utf8) {
                out[key] = s
            } else {
                out[key] = "\(v)"
            }
        }
        return out
    }
}

enum UIColorHex {
    static func isValid(_ s: String) -> Bool {
        var t = s
        if t.hasPrefix("#") { t.removeFirst() }
        return t.count == 6 && UInt32(t, radix: 16) != nil
    }
}
