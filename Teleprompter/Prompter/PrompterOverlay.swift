import SwiftUI

/// The text box on top of the camera. In "move" mode you can drag it anywhere
/// (no edges: under the camera, right to the screen edge, even partly off screen) and resize it.
/// Each screen layout keeps its own position. A small bar under the box holds speed, rewind and move.
struct PrompterOverlay: View {
    @Environment(AppSettings.self) private var settings
    let screen: CGSize
    let layoutKey: LayoutKey
    let engine: PrompterEngine
    let text: String
    @Binding var editing: Bool
    var showBar: Bool = true

    /// Frame while a drag is in progress (saved when the finger lifts).
    @State private var liveFrame: CGRect?
    @State private var dragStartFrame: CGRect?

    private var savedFrame: CGRect { settings.box(for: layoutKey).rect(in: screen) }
    private var frame: CGRect { liveFrame ?? savedFrame }

    var body: some View {
        let f = frame
        ZStack {
            PrompterTextView(text: text, config: settings.active.prompter, engine: engine,
                             rewindToken: engine.rewindToken, backLineToken: engine.backLineToken,
                             lineStartToken: engine.lineStartToken, interactive: !editing,
                             isPlaying: engine.isPlaying)
                .frame(width: max(f.width, 1), height: max(f.height, 1))
                .overlay {
                    if editing { editChrome }
                }
                .position(x: f.midX, y: f.midY)
                .gesture(moveGesture, including: editing ? .all : .subviews)

            // Controls sit fully below the box so they never cover the text.
            if showBar {
                controlBar
                    .fixedSize()
                    .position(x: f.midX, y: f.maxY + 10 + Self.barHeight / 2)
            }
        }
        .onChange(of: layoutKey) { _, _ in
            liveFrame = nil
            dragStartFrame = nil
        }
    }

    // MARK: Bar under the box

    static let barHeight: CGFloat = 52
    /// The (possibly rotated) screen the box lives in; drags are measured in it so they follow your finger.
    static let space = "prompterSpace"

    private var controlBar: some View {
        HStack(spacing: 12) {
            if editing {
                CircleButton(system: "arrow.uturn.backward") { settings.resetBox(for: layoutKey) }
            } else {
                CircleButton(system: "minus") { changeSpeed(-0.1) }
                HStack(spacing: 4) {
                    if settings.active.prompter.voicePaced {
                        Image(systemName: engine.hearingVoice ? "waveform" : "mic")
                            .font(.system(size: 13, weight: .bold))
                    }
                    Text(String(format: "%.1f×", settings.active.prompter.speed))
                }
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(engine.isPlaying && (!settings.active.prompter.voicePaced || engine.hearingVoice) ? .yellow : .white)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 52, minHeight: 44)
                    .background(Capsule().fill(.black.opacity(0.45)))
                CircleButton(system: "plus") { changeSpeed(0.1) }
            }
            CircleButton(system: editing ? "checkmark" : "arrow.up.and.down.and.arrow.left.and.right",
                         tint: editing ? .yellow : .white) { editing.toggle() }
        }
        .frame(height: Self.barHeight)
    }

    private func changeSpeed(_ delta: Double) {
        let v = ((settings.active.prompter.speed + delta) * 10).rounded() / 10
        settings.active.prompter.speed = min(max(v, 0.1), 10)
    }

    // MARK: Move / resize

    private var editChrome: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: settings.active.prompter.cornerRadius)
                .strokeBorder(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .allowsHitTesting(false)
            Image(systemName: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.yellow)
                .shadow(radius: 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            Image(systemName: "arrow.down.right.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.black, .yellow)
                .padding(4)
                .contentShape(Rectangle().inset(by: -14))
                .highPriorityGesture(resizeGesture)
        }
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(PrompterOverlay.space))
            .onChanged { value in
                let start = dragStartFrame ?? frame
                if dragStartFrame == nil { dragStartFrame = start }
                liveFrame = start.offsetBy(dx: value.translation.width, dy: value.translation.height)
            }
            .onEnded { _ in commit() }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(PrompterOverlay.space))
            .onChanged { value in
                let start = dragStartFrame ?? frame
                if dragStartFrame == nil { dragStartFrame = start }
                var r = start
                r.size.width = max(120, start.width + value.translation.width)
                r.size.height = max(70, start.height + value.translation.height)
                liveFrame = r
            }
            .onEnded { _ in commit() }
    }

    private func commit() {
        if let f = liveFrame {
            settings.setBox(NormRect(f, in: screen), for: layoutKey)
        }
        liveFrame = nil
        dragStartFrame = nil
    }
}
