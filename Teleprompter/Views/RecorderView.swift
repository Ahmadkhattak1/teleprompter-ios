import SwiftUI
import AVKit

/// The main screen: camera, teleprompter box, and controls.
struct RecorderView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScriptStore.self) private var scripts
    @Environment(\.scenePhase) private var scenePhase

    @State private var camera = CameraController()
    @State private var engine = PrompterEngine()
    @State private var layoutKey: LayoutKey = .portrait
    @State private var editingLayout = false
    @State private var chromeVisible = true
    @State private var sheet: SheetKind?
    @State private var review: TakeRef?
    @State private var takeCount = 0
    @State private var scrollStartTask: Task<Void, Never>?
    @State private var pinchBase: CGFloat?

    enum SheetKind: String, Identifiable {
        case scripts, settings, takes
        var id: String { rawValue }
    }

    private var scriptText: String {
        scripts.script(id: settings.selectedScriptID)?.body ?? "Tap Scripts to add a script."
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Camera + text use the whole screen, including behind the Dynamic Island.
            GeometryReader { geo in
                ZStack {
                    CameraPreview(camera: camera, fill: settings.capture.previewFill)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
                        }
                        .simultaneousGesture(pinchGesture)

                    PrompterOverlay(screen: geo.size, layoutKey: layoutKey, engine: engine,
                                    text: scriptText, editing: editingLayout)
                }
                .onAppear { layoutKey = LayoutKey.current(for: geo.size) }
                .onChange(of: geo.size) { _, size in layoutKey = LayoutKey.current(for: size) }
            }
            .ignoresSafeArea()

            if camera.access == .denied {
                permissionMessage
            }

            controlsPanel
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: panelAlignment)
                .padding(layoutKey.isLandscape ? 8 : 12)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            camera.start(side: settings.cameraSide, capture: settings.capture)
            refreshTakeCount()
        }
        .onChange(of: settings.capture) { _, newValue in camera.apply(newValue) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { camera.resume() }
        }
        .onChange(of: camera.isRecording) { _, recording in
            if !recording {
                scrollStartTask?.cancel()
                if settings.style.linkScrollToRecord { engine.pause() }
            }
        }
        .onChange(of: camera.finishedTake) { _, url in
            guard let url else { return }
            camera.finishedTake = nil
            refreshTakeCount()
            if settings.capture.autoReview { review = TakeRef(url: url) }
        }
        .onChange(of: settings.selectedScriptID) { _, _ in engine.pause() }
        .onCameraCaptureEvent(isEnabled: settings.capture.hardwareButtonsRecord && sheet == nil && review == nil) { event in
            // Volume buttons and Camera Control start / stop recording.
            if event.phase == .ended { toggleRecording() }
        }
        .sheet(item: $sheet, onDismiss: refreshTakeCount) { kind in
            switch kind {
            case .scripts:
                ScriptLibraryView()
            case .settings:
                SettingsView(camera: camera)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            case .takes:
                TakesView()
            }
        }
        .fullScreenCover(item: $review, onDismiss: refreshTakeCount) { ref in
            ReviewView(url: ref.url) { review = nil }
        }
        .alert("Camera problem", isPresented: Binding(
            get: { camera.errorMessage != nil },
            set: { if !$0 { camera.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(camera.errorMessage ?? "")
        }
    }

    // MARK: - Actions

    private func toggleRecording() {
        if camera.isRecording {
            camera.stopRecording()
        } else {
            editingLayout = false
            camera.startRecording()
            if settings.style.linkScrollToRecord {
                let delay = settings.style.scrollStartDelay
                scrollStartTask?.cancel()
                scrollStartTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(delay))
                    if !Task.isCancelled && camera.isRecording { engine.play() }
                }
            }
        }
    }

    private func refreshTakeCount() {
        takeCount = TakeStore.all().count
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchBase == nil { pinchBase = camera.zoomFactor }
                camera.setZoom((pinchBase ?? 1) * value.magnification)
            }
            .onEnded { _ in pinchBase = nil }
    }

    // MARK: - Layout of the controls

    /// Portrait: bottom. Landscape: the side away from the camera, so the text can hug the lens.
    private var panelAlignment: Alignment {
        switch layoutKey {
        case .portrait: return .bottom
        case .landscapeCameraLeft: return .trailing
        case .landscapeCameraRight: return .leading
        }
    }

    private var controlsPanel: some View {
        let side = layoutKey.isLandscape
        let outer = side ? AnyLayout(HStackLayout(alignment: .center, spacing: 10))
                         : AnyLayout(VStackLayout(spacing: 12))
        let inner = side ? AnyLayout(VStackLayout(spacing: 10))
                         : AnyLayout(HStackLayout(spacing: 10))

        return outer {
            if layoutKey == .landscapeCameraRight {
                inner { mainGroup }
                if chromeVisible { inner { prompterGroup(vertical: side) } }
                if chromeVisible && showLenses { inner { lensGroup } }
            } else {
                if chromeVisible && showLenses { inner { lensGroup } }
                if chromeVisible { inner { prompterGroup(vertical: side) } }
                inner { mainGroup }
            }
        }
        .padding(chromeVisible ? 10 : 0)
        .background {
            if chromeVisible {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .opacity(0.85)
            }
        }
    }

    private var showLenses: Bool { camera.side == .back && camera.lenses.count > 1 }

    @ViewBuilder private var lensGroup: some View {
        ForEach(camera.lenses) { lens in
            let selected = lens.id == camera.currentLensID
            Button { camera.select(lens) } label: {
                Text(selected ? "\(lens.label)×" : lens.label)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(selected ? .yellow : .white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(.black.opacity(0.45)))
            }
            .disabled(camera.isRecording)
        }
    }

    @ViewBuilder private func prompterGroup(vertical: Bool) -> some View {
        CircleButton(system: editingLayout ? "checkmark" : "arrow.up.and.down.and.arrow.left.and.right",
                     tint: editingLayout ? .yellow : .white) {
            editingLayout.toggle()
        }
        if editingLayout {
            CircleButton(system: "arrow.uturn.backward") { settings.resetLayout(for: layoutKey) }
        } else {
            CircleButton(system: "backward.end.fill") { engine.rewind() }
        }
        if vertical {
            speedButton(+5)
            speedLabel
            speedButton(-5)
        } else {
            speedButton(-5)
            speedLabel
            speedButton(+5)
        }
        CircleButton(system: engine.isPlaying ? "pause.fill" : "play.fill",
                     tint: engine.isPlaying ? .yellow : .white) {
            engine.toggle()
        }
    }

    private var speedLabel: some View {
        VStack(spacing: 0) {
            Text("\(Int(settings.style.speed))")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text("speed")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(width: 44)
    }

    private func speedButton(_ delta: Double) -> some View {
        CircleButton(system: delta > 0 ? "plus" : "minus") {
            settings.style.speed = min(max(settings.style.speed + delta, 5), 300)
        }
    }

    @ViewBuilder private var mainGroup: some View {
        if camera.isRecording {
            RecordingTimer(start: camera.recordingStart)
        } else if chromeVisible {
            Text(camera.formatSummary)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
        if chromeVisible {
            CircleButton(system: "doc.text") { sheet = .scripts }
                .disabled(camera.isRecording)
            CircleButton(system: "film.stack", badge: takeCount) { sheet = .takes }
                .disabled(camera.isRecording)
        }
        RecordButton(isRecording: camera.isRecording) { toggleRecording() }
        if chromeVisible {
            CircleButton(system: "arrow.triangle.2.circlepath.camera") {
                camera.switchSide()
                settings.cameraSide = camera.side
            }
            .disabled(camera.isRecording)
            CircleButton(system: "slider.horizontal.3") { sheet = .settings }
        }
    }

    private var permissionMessage: some View {
        VStack(spacing: 12) {
            Image(systemName: "video.slash").font(.largeTitle)
            Text("Camera access is off").font(.headline)
            Text("Allow camera and microphone access to record.")
                .font(.subheadline).foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}

struct TakeRef: Identifiable {
    let url: URL
    var id: URL { url }
}

// MARK: - Small controls

struct CircleButton: View {
    let system: String
    var tint: Color = .white
    var badge: Int = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(Circle().fill(.black.opacity(0.45)))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(Capsule().fill(.red))
                            .offset(x: 4, y: -4)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(.white, lineWidth: 4).frame(width: 70, height: 70)
                RoundedRectangle(cornerRadius: isRecording ? 6 : 28)
                    .fill(.red)
                    .frame(width: isRecording ? 28 : 56, height: isRecording ? 28 : 56)
                    .animation(.easeInOut(duration: 0.2), value: isRecording)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
    }
}

struct RecordingTimer: View {
    let start: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let seconds = Int(context.date.timeIntervalSince(start ?? context.date))
            HStack(spacing: 5) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text(String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(.black.opacity(0.6)))
            .fixedSize()
        }
    }
}
