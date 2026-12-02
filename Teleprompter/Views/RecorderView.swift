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

    enum SheetKind: String, Identifiable {
        case scripts, settings, takes
        var id: String { rawValue }
    }

    private var preset: Preset { settings.active }
    private var script: Script? { scripts.script(id: settings.selectedScriptID) }
    private var scriptText: String { script?.body ?? "Tap Scripts to add a script." }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Camera + text use the whole screen, including behind the Dynamic Island.
            GeometryReader { geo in
                ZStack {
                    CameraPreview(camera: camera, fill: preset.camera.previewFill)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
                        }

                    AidsOverlay(camera: camera, aids: preset.aids, fill: preset.camera.previewFill,
                                landscapeUI: layoutKey.isLandscape)

                    PrompterOverlay(screen: geo.size, layoutKey: layoutKey, engine: engine,
                                    text: scriptText, editing: $editingLayout, showBar: chromeVisible)
                }
                .onAppear { layoutKey = LayoutKey.current(for: geo.size) }
                .onChange(of: geo.size) { _, size in layoutKey = LayoutKey.current(for: size) }
            }
            .ignoresSafeArea()

            if camera.access == .denied {
                permissionMessage
            }

            VStack(spacing: 6) {
                if !camera.problems.isEmpty && !camera.isRecording {
                    ProblemBanner(problems: camera.problems)
                }
                Spacer()
            }
            .padding(.top, layoutKey.isLandscape ? 8 : 60)
            .padding(.horizontal, 16)

            controlsPanel
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: panelAlignment)
                .padding(layoutKey.isLandscape ? 8 : 12)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            camera.start(with: settings.active)
            refreshTakeCount()
        }
        .onChange(of: settings.active) { _, newValue in camera.apply(newValue) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { camera.resume() }
        }
        .onChange(of: camera.isRecording) { _, recording in
            if !recording {
                scrollStartTask?.cancel()
                engine.log = nil
                if preset.prompter.linkToRecord { engine.pause() }
            }
        }
        .onChange(of: camera.finishedTake) { _, url in
            guard let url else { return }
            camera.finishedTake = nil
            refreshTakeCount()
            if preset.ui.autoReview { review = TakeRef(url: url) }
        }
        .onChange(of: settings.selectedScriptID) { _, _ in engine.pause() }
        .onCameraCaptureEvent(isEnabled: preset.ui.hardwareButtons && sheet == nil && review == nil) { event in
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
            startRecording()
        }
    }

    private func startRecording() {
        editingLayout = false
        let p = preset
        let take = settings.nextTakeNumber(for: p.name)
        let name = TakeStore.fileName(pattern: p.files.namePattern, preset: p.name,
                                      script: script?.displayTitle ?? "Script", take: take)
        camera.startRecording(takeName: name, scriptName: script?.displayTitle ?? "", scriptText: scriptText)
        if let side = camera.sidecar {
            engine.log = { event, values in side.prompter(event, values) }
            side.prompter("start", ["line": engine.currentLine])
        }
        if p.prompter.linkToRecord {
            let delay = p.prompter.startDelaySec
            scrollStartTask?.cancel()
            scrollStartTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled && camera.isRecording { engine.play() }
            }
        }
    }

    private func refreshTakeCount() {
        takeCount = TakeStore.pending().count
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
                         : AnyLayout(VStackLayout(alignment: .center, spacing: 10))
        let inner = side ? AnyLayout(VStackLayout(alignment: .center, spacing: 12))
                         : AnyLayout(HStackLayout(alignment: .center, spacing: 14))

        return outer {
            if layoutKey == .landscapeCameraRight {
                inner { mainGroup }
                if chromeVisible && showLenses { inner { lensGroup } }
            } else {
                if chromeVisible && showLenses { inner { lensGroup } }
                inner { mainGroup }
            }
        }
        .padding(.horizontal, chromeVisible ? 12 : 0)
        .padding(.vertical, chromeVisible ? 10 : 0)
        .background {
            if chromeVisible {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(.black.opacity(0.35))
            }
        }
        .overlay(alignment: .top) {
            statusLine
                .fixedSize()
                .alignmentGuide(.top) { d in d[.bottom] + 6 }
        }
    }

    /// Format, audio level and timer, shown just above (portrait) or on top of (landscape) the panel.
    private var statusLine: some View {
        HStack(spacing: 8) {
            if camera.isRecording {
                RecordingTimer(start: camera.recordingStart)
            } else if chromeVisible {
                Text(camera.formatSummary)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            AudioMeter(db: camera.audioPeakDB)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(.black.opacity(0.45)))
    }

    private var showLenses: Bool { camera.position == .back && camera.lenses.count > 1 }

    @ViewBuilder private var lensGroup: some View {
        ForEach(camera.lenses) { lens in
            let selected = lens.label == camera.lensLabel
            Button { settings.active.camera.lens = lens.label } label: {
                Text(lens.label)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(selected ? .yellow : .white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(.black.opacity(0.45)))
            }
            .disabled(camera.isRecording)
        }
    }

    /// Symmetric row: two buttons, record, two buttons.
    @ViewBuilder private var mainGroup: some View {
        if chromeVisible {
            CircleButton(system: "doc.text") { sheet = .scripts }
                .disabled(camera.isRecording)
            CircleButton(system: "film.stack", badge: takeCount) { sheet = .takes }
                .disabled(camera.isRecording)
        }
        RecordButton(isRecording: camera.isRecording) { toggleRecording() }
        if chromeVisible {
            CircleButton(system: "arrow.triangle.2.circlepath.camera") {
                settings.active.camera.position = preset.camera.position == .front ? .back : .front
            }
            .disabled(camera.isRecording)
            CircleButton(system: "gearshape") { sheet = .settings }
                .disabled(camera.isRecording)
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

struct ProblemBanner: View {
    let problems: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(problems, id: \.self) { p in
                Label(p, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
            }
        }
        .foregroundStyle(.black)
        .padding(10)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.yellow))
    }
}

struct AudioMeter: View {
    let db: Float
    var body: some View {
        // -60 dBFS … 0 dBFS
        let level = CGFloat(min(max((db + 60) / 60, 0), 1))
        VStack(spacing: 2) {
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(db > -3 ? Color.red : Color.green)
                    .frame(width: 44 * level)
            }
            .frame(width: 44, height: 6)
            Text(db <= -159 ? "–∞" : String(format: "%.0f dB", db))
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(db > -3 ? .red : .secondary)
        }
        .frame(width: 48)
    }
}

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
