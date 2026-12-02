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

    /// Voice-paced mode: true while you're talking (or within the hold time after).
    var hearingVoice = false
    /// 1 = scroll at full speed, 0 = hold still. Read by the text view each frame.
    @ObservationIgnored var voiceTarget: Double = 1
    @ObservationIgnored private var lastVoice: Date = .distantPast

    /// Feed the mic level a few times a second. When voice pacing is off, scrolling runs freely.
    func updateVoice(db: Double, config: PrompterConfig) {
        guard config.voicePaced else {
            voiceTarget = 1
            if hearingVoice { hearingVoice = false }
            return
        }
        let now = Date()
        if db >= config.voiceThresholdDb { lastVoice = now }
        let open = now.timeIntervalSince(lastVoice) < config.voiceHoldSec
        voiceTarget = open ? 1 : 0
        if hearingVoice != open { hearingVoice = open }
    }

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
