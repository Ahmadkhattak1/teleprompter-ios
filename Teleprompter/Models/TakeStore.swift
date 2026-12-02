import Foundation
import Photos

/// Files:
/// - Documents/Takes: new takes waiting for review (video + sidecar .json).
/// - Documents/Recordings: takes you kept. Both folders show in the Files app
///   under On My iPhone > AYK Teleprompter.
enum TakeStore {
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var pendingDir: URL { folder("Takes") }
    static var keptDir: URL { folder("Recordings") }

    private static func folder(_ name: String) -> URL {
        let dir = documents.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// Builds a file name from the pattern. Tokens: {preset}, {script}, {NN} / {NNN} (take number),
    /// and any date pattern such as {yyyyMMdd-HHmmss}.
    static func fileName(pattern: String, preset: String, script: String, take: Int, date: Date = Date()) -> String {
        var out = ""
        var i = pattern.startIndex
        while i < pattern.endIndex {
            if pattern[i] == "{", let close = pattern[i...].firstIndex(of: "}") {
                let token = String(pattern[pattern.index(after: i)..<close])
                switch token {
                case "preset": out += preset
                case "script": out += script
                case _ where !token.isEmpty && token.allSatisfy({ $0 == "N" }):
                    out += String(format: "%0\(token.count)d", take)
                default:
                    let f = DateFormatter()
                    f.locale = Locale(identifier: "en_US_POSIX")
                    f.dateFormat = token
                    out += f.string(from: date)
                }
                i = pattern.index(after: close)
            } else {
                out.append(pattern[i])
                i = pattern.index(after: i)
            }
        }
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = out.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Take" : cleaned
    }

    static func newTakeURL(name: String) -> URL {
        var url = pendingDir.appendingPathComponent(name).appendingPathExtension("mov")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path)
                || FileManager.default.fileExists(atPath: keptDir.appendingPathComponent(url.lastPathComponent).path) {
            url = pendingDir.appendingPathComponent("\(name) (\(n))").appendingPathExtension("mov")
            n += 1
        }
        return url
    }

    static func pending() -> [URL] { videos(in: pendingDir) }
    static func kept() -> [URL] { videos(in: keptDir) }

    private static func videos(in dir: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "mov" }
            .sorted { creationDate($0) > creationDate($1) }
    }

    static func sidecar(for video: URL) -> URL {
        video.deletingPathExtension().appendingPathExtension("json")
    }

    static func creationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    static func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Free space for new recordings, in bytes.
    static var freeBytes: Int64 {
        let values = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Deletes a take and its sidecar.
    static func discard(_ video: URL) {
        try? FileManager.default.removeItem(at: video)
        try? FileManager.default.removeItem(at: sidecar(for: video))
    }

    /// Moves a reviewed take to Recordings (files) or into Photos (sidecar still goes to Recordings).
    /// Returns where the sidecar ended up.
    @discardableResult
    static func keep(_ video: URL, location: SaveLocation) async throws -> URL? {
        let fm = FileManager.default
        let side = sidecar(for: video)
        var keptSide: URL?
        if fm.fileExists(atPath: side.path) {
            let dest = keptDir.appendingPathComponent(side.lastPathComponent)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: side, to: dest)
            keptSide = dest
        }
        switch location {
        case .files:
            if video.deletingLastPathComponent().standardizedFileURL != keptDir.standardizedFileURL {
                let dest = keptDir.appendingPathComponent(video.lastPathComponent)
                try? fm.removeItem(at: dest)
                try fm.moveItem(at: video, to: dest)
            }
        case .photos:
            try await saveToPhotos(video)
        }
        return keptSide
    }

    enum SaveError: LocalizedError {
        case notAllowed
        var errorDescription: String? {
            "Photos access is off. Allow it in Settings > Privacy & Security > Photos > AYK Teleprompter."
        }
    }

    /// Moves the file into the Photos library (no extra copy, so it's fast even for big 4K files).
    static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.notAllowed }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            options.originalFilename = url.lastPathComponent
            request.addResource(with: .video, fileURL: url, options: options)
        }
        try? FileManager.default.removeItem(at: url)
    }
}
