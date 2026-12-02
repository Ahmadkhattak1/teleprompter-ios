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
    /// Screen areas the bar must stay out of (the record panel).
    var avoid: EdgeInsets = EdgeInsets()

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

            // Controls sit next to the box (below, above, or at a side), always fully on screen.
            if showBar {
                let place = barPlacement(for: f)
                controlBar(vertical: place.vertical)
                    .fixedSize()
                    .position(place.center)
            }
        }
        .onChange(of: layoutKey) { _, _ in
            liveFrame = nil
            dragStartFrame = nil
        }
    }

    // MARK: Bar next to the box

    static let barHeight: CGFloat = 64
    static let button: CGFloat = 52
    static let labelWidth: CGFloat = 70
    static let spacing: CGFloat = 8
    /// The (possibly rotated) screen the box lives in; drags are measured in it so they follow your finger.
    static let space = "prompterSpace"

    /// Bar size laid out in a row (or a column when vertical).
    private func barSize(vertical: Bool) -> CGSize {
        let items: [CGFloat] = editing ? [Self.button, Self.button]
                                       : [Self.button, Self.labelWidth, Self.button, Self.button]
        let along = items.reduce(0, +) + Self.spacing * CGFloat(items.count - 1) + 12
        let across = (editing ? Self.button : max(Self.button, Self.labelWidth)) + 12
        return vertical ? CGSize(width: across, height: along) : CGSize(width: along, height: Self.barHeight)
    }

    /// Below the box if it fits, else above, else beside it, else just inside its bottom edge.
    /// Stays clear of the record panel's area and of the screen edges.
    private func barPlacement(for f: CGRect) -> (center: CGPoint, vertical: Bool) {
        let margin: CGFloat = 8, gap: CGFloat = 6
        let area = CGRect(origin: .zero, size: screen).inset(by: UIEdgeInsets(top: avoid.top, left: avoid.leading, bottom: avoid.bottom, right: avoid.trailing))
            .insetBy(dx: margin, dy: margin)
        let row = barSize(vertical: false), col = barSize(vertical: true)
        func clampX(_ x: CGFloat, _ w: CGFloat) -> CGFloat { min(max(x, area.minX + w / 2), max(area.minX + w / 2, area.maxX - w / 2)) }
        func clampY(_ y: CGFloat, _ h: CGFloat) -> CGFloat { min(max(y, area.minY + h / 2), max(area.minY + h / 2, area.maxY - h / 2)) }

        if f.maxY + gap + row.height <= area.maxY {
            return (CGPoint(x: clampX(f.midX, row.width), y: f.maxY + gap + row.height / 2), false)
        }
        if f.minY - gap - row.height >= area.minY {
            return (CGPoint(x: clampX(f.midX, row.width), y: f.minY - gap - row.height / 2), false)
        }
        if f.maxX + gap + col.width <= area.maxX {
            return (CGPoint(x: f.maxX + gap + col.width / 2, y: clampY(f.midY, col.height)), true)
        }
        if f.minX - gap - col.width >= area.minX {
            return (CGPoint(x: f.minX - gap - col.width / 2, y: clampY(f.midY, col.height)), true)
        }
        // No room outside: sit on the box's bottom edge, still on screen.
        return (CGPoint(x: clampX(f.midX, row.width), y: clampY(f.maxY - row.height / 2 - gap, row.height)), false)
    }

    private func controlBar(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: Self.spacing)) : AnyLayout(HStackLayout(spacing: Self.spacing))
        return layout {
            if editing {
                BarButton(system: "arrow.uturn.backward") { settings.resetBox(for: layoutKey) }
            } else {
                BarButton(system: "minus") { changeSpeed(-0.1) }
                VStack(spacing: 0) {
                    if settings.active.prompter.voicePaced {
                        Image(systemName: engine.hearingVoice ? "waveform" : "mic")
                            .font(.system(size: 12, weight: .bold))
                    }
                    Text(String(format: "%.1f×", settings.active.prompter.speed))
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(engine.isPlaying && (!settings.active.prompter.voicePaced || engine.hearingVoice) ? .yellow : .white)
                .frame(width: Self.labelWidth, height: Self.button)
                .background(Capsule().fill(.black.opacity(0.5)))
                .contentShape(Rectangle())
                .onTapGesture { engine.toggle() }
                BarButton(system: "plus") { changeSpeed(0.1) }
            }
            BarButton(system: editing ? "checkmark" : "arrow.up.and.down.and.arrow.left.and.right",
                      tint: editing ? .yellow : .white) { editing.toggle() }
        }
        .padding(6)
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

/// Big, forgiving button for the speed bar: 52 pt circle and a hit area larger than the circle,
/// so an imprecise tap still counts. Repeats while held.
struct BarButton: View {
    let system: String
    var tint: Color = .white
    let action: () -> Void
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        Image(systemName: system)
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: PrompterOverlay.button, height: PrompterOverlay.button)
            .background(Circle().fill(.black.opacity(0.5)))
            .contentShape(Rectangle().inset(by: -8))
            .onTapGesture { action() }
            .onLongPressGesture(minimumDuration: 0.35, pressing: { down in
                repeatTask?.cancel()
                guard down else { return }
                repeatTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(0.35))
                    while !Task.isCancelled {
                        action()
                        try? await Task.sleep(for: .seconds(0.12))
                    }
                }
            }, perform: {})
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}
