import Foundation
import Observation

/// Play / pause / jump state for the scrolling text, plus the prompter log for the sidecar.
@Observable
final class PrompterEngine {
    var isPlaying = false
    /// Script line (0-based, stable: one line of the script = one line number) at the reading position.
    var currentLine = 0

    // Bumped to ask the text view to act.
    var rewindToken = 0
    var backLineToken = 0
    var lineStartToken = 0

    /// Receives prompter events for the sidecar: (event, values).
    @ObservationIgnored var log: ((String, [String: Any]) -> Void)?

    func play() {
        guard !isPlaying else { return }
        isPlaying = true
        log?("resume", ["line": currentLine])
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        log?("pause", ["line": currentLine])
    }

    func toggle() { isPlaying ? pause() : play() }

    /// Back to the first line.
    func rewind() { rewindToken += 1 }

    /// Back one script line.
    func backOneLine() { backLineToken += 1 }

    /// Back to the start of the current line (used by Retake).
    func jumpToLineStart() { lineStartToken += 1 }

    func reachedEnd() {
        guard isPlaying else { return }
        isPlaying = false
        log?("end", ["line": currentLine])
    }

    // Called by the text view.
    func lineReached(_ index: Int, text: String) {
        guard index != currentLine else { return }
        currentLine = index
        log?("line", ["line": index, "text": text])
    }

    func jumped(from: Int, to: Int) {
        log?("jump", ["fromLine": from, "toLine": to])
    }
}
