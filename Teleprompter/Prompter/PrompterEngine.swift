import Foundation
import Observation

/// Play / pause / rewind state for the scrolling text.
@Observable
final class PrompterEngine {
    var isPlaying = false
    /// Bumped to ask the text view to jump back to the start.
    var rewindToken = 0

    func play() { isPlaying = true }
    func pause() { isPlaying = false }
    func toggle() { isPlaying.toggle() }
    func rewind() { rewindToken += 1 }
    func reachedEnd() { isPlaying = false }
}
