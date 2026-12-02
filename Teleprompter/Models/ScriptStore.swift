import Foundation
import Observation

struct Script: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var title: String
    var body: String
    var updatedAt = Date()

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let firstLine = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return firstLine.isEmpty ? "Untitled" : String(firstLine.prefix(40))
    }

    var wordCount: Int {
        body.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }
}

/// Saves scripts as a JSON file in the app's Documents folder.
@Observable
final class ScriptStore {
    private(set) var scripts: [Script] = []

    private let fileURL: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("scripts.json")
    }()

    init() {
        load()
        if scripts.isEmpty {
            scripts = [Script(title: "Welcome", body: Self.sampleText)]
            save()
        }
    }

    func script(id: UUID?) -> Script? {
        guard let id else { return scripts.first }
        return scripts.first { $0.id == id } ?? scripts.first
    }

    @discardableResult
    func add(title: String, body: String) -> Script {
        let s = Script(title: title, body: body)
        scripts.insert(s, at: 0)
        save()
        return s
    }

    func update(_ script: Script) {
        guard let i = scripts.firstIndex(where: { $0.id == script.id }) else { return }
        var s = script
        s.updatedAt = Date()
        scripts[i] = s
        save()
    }

    func delete(ids: Set<UUID>) {
        scripts.removeAll { ids.contains($0.id) }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([Script].self, from: data) else { return }
        scripts = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(scripts) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static let sampleText = """
    Welcome to your teleprompter.

    Tap Scripts to paste or write your own script. Tap the move button to drag this box anywhere, even right under the camera, in portrait or landscape. Each orientation remembers its own spot.

    Drag the text up or down at any time to scroll by hand, even while recording. Use plus and minus to change the speed.

    Open Settings to change the text size, font, line spacing, background, fade, and camera quality.

    Press record when you are ready. When you stop, you can watch the take, save it to Photos, or discard it.
    """
}
