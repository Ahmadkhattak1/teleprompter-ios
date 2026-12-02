import SwiftUI

/// The text box on top of the camera. In "move" mode you can drag it anywhere
/// (no edges, it can sit under the camera or even partly off screen) and resize it.
/// Each orientation keeps its own position.
struct PrompterOverlay: View {
    @Environment(AppSettings.self) private var settings
    let screen: CGSize
    let layoutKey: LayoutKey
    let engine: PrompterEngine
    let text: String
    let editing: Bool

    /// Frame while a drag is in progress (saved when the finger lifts).
    @State private var liveFrame: CGRect?
    @State private var dragStartFrame: CGRect?

    private var savedFrame: CGRect { settings.layout(for: layoutKey).rect(in: screen) }
    private var frame: CGRect { liveFrame ?? savedFrame }

    var body: some View {
        let f = frame
        PrompterTextView(text: text, style: settings.style, engine: engine,
                         rewindToken: engine.rewindToken, interactive: !editing)
            .frame(width: max(f.width, 1), height: max(f.height, 1))
            .overlay {
                if editing { editChrome }
            }
            .position(x: f.midX, y: f.midY)
            .gesture(moveGesture, including: editing ? .all : .subviews)
            .onChange(of: layoutKey) { _, _ in
                liveFrame = nil
                dragStartFrame = nil
            }
    }

    private var editChrome: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: settings.style.cornerRadius)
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
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStartFrame ?? frame
                if dragStartFrame == nil { dragStartFrame = start }
                liveFrame = start.offsetBy(dx: value.translation.width, dy: value.translation.height)
            }
            .onEnded { _ in commit() }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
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
            settings.setLayout(NormRect(f, in: screen), for: layoutKey)
        }
        liveFrame = nil
        dragStartFrame = nil
    }
}
