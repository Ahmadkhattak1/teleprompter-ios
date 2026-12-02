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
    @State private var expandedControl: QuickControls.Control?
    @State private var focusPoint: CGPoint?
    @State private var dismissedProblems: [String] = []
    @State private var countdown: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var hideTask: Task<Void, Never>?
    @State private var savedBrightness: CGFloat?
    @State private var toast: String?
    @State private var askedDND = false
    @State private var showDNDPrompt = false

    enum SheetKind: String, Identifiable {
        case scripts, settings, takes
        var id: String { rawValue }
    }

    private var preset: Preset { settings.active }
    private var script: Script? { scripts.script(id: settings.selectedScriptID) }
    /// Horizontal = camera on your left, charging port on your right. Set by the preset's orientation.
    private var fixedLayout: LayoutKey {
        preset.format.orientation == .landscape ? .landscapeCameraLeft : .portrait
    }
    /// Mirrored front preview: a left-right flip of the portrait screen. (From the device tests: this
    /// stays a true mirror and upright when the phone is held horizontally too.)
    private var previewFlip: CGSize {
        guard preset.camera.mirrorPreview && preset.camera.position == .front else { return CGSize(width: 1, height: 1) }
        return CGSize(width: -1, height: 1)
    }

    private var screenFlashOn: Bool {
        preset.ui.screenFlash && preset.camera.position == .front && camera.access == .granted
    }
    private var scriptText: String { script?.body ?? "Tap Scripts to add a script." }

    private func updateVoice() {
        engine.updateVoice(db: Double(camera.audioAverageDB), config: preset.prompter)
    }

    private var mainContent: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // The app itself stays portrait. The camera picture never turns (it moves with the phone),
            // and everything on top of it turns upright to match how the phone is held, like the Camera app.
            GeometryReader { geo in
                let screen = geo.size
                let turned = layoutKey.isLandscape
                let content = turned ? CGSize(width: screen.height, height: screen.width) : screen
                ZStack {
                    CameraPreview(camera: camera, fill: preset.camera.previewFill)
                        .scaleEffect(x: previewFlip.width, y: previewFlip.height)
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { loc in
                            handlePreviewTap(loc, size: screen)
                        }
                        .overlay {
                            if let pt = focusPoint {
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.yellow, lineWidth: 1.5)
                                    .frame(width: 70, height: 70)
                                    .position(pt)
                                    .allowsHitTesting(false)
                            }
                        }

                    AidsOverlay(camera: camera, aids: preset.aids, fill: preset.camera.previewFill,
                                landscapeUI: false, flip: previewFlip)

                    if screenFlashOn {
                        Color.white
                            .opacity(preset.ui.screenFlashStrength)
                            .allowsHitTesting(false)
                    }

                    overlayContent(size: content)
                        .frame(width: content.width, height: content.height)
                        .coordinateSpace(name: PrompterOverlay.space)
                        .rotationEffect(.degrees(layoutKey.contentRotation))
                        .frame(width: screen.width, height: screen.height)
                }
            }
            .ignoresSafeArea()

            KeyCatcher(enabled: sheet == nil && review == nil) { handleKey($0) }
                .frame(width: 1, height: 1)
                .opacity(0.01)
        }
    }

    private var lifecycleContent: some View {
        mainContent
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            camera.start(with: settings.active)
            refreshTakeCount()
            layoutKey = fixedLayout
            updateBrightness()
        }
        .onChange(of: fixedLayout) { _, l in
            withAnimation(.easeInOut(duration: 0.3)) { layoutKey = l }
        }
        .onChange(of: screenFlashOn) { _, _ in updateBrightness() }
    }

    var body: some View {
        lifecycleContent
        .onChange(of: camera.audioTick) { _, _ in updateVoice() }
        .onChange(of: preset.prompter.voicePaced) { _, _ in updateVoice() }
        .onChange(of: settings.active) { _, newValue in camera.apply(newValue) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { camera.resume() }
        }
        .onChange(of: camera.isRecording) { _, recording in
            if recording {
                updateBrightness()
                scheduleAutoHide()
            } else {
                scrollStartTask?.cancel()
                hideTask?.cancel()
                engine.log = nil
                if preset.prompter.linkToRecord { engine.pause() }
                updateBrightness()
                withAnimation { chromeVisible = true }
            }
        }
        .onChange(of: chromeVisible) { _, visible in
            if visible && camera.isRecording { scheduleAutoHide() }
        }
        .alert("Turn on Do Not Disturb?", isPresented: $showDNDPrompt) {
            Button("Record") { beginCountdown() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A call or notification can interrupt a take. Swipe down from the top right and turn on a Focus first. This reminder shows once per launch; turn it off in Settings › Files.")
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

    /// Record button / volume buttons / Camera Control.
    private func toggleRecording() {
        if camera.isRecording {
            camera.stopRecording()
        } else if countdown != nil {
            cancelCountdown()
        } else {
            requestStart()
        }
    }

    private func requestStart() {
        if preset.files.dndPrompt && !askedDND {
            askedDND = true
            showDNDPrompt = true
            return
        }
        beginCountdown()
    }

    /// Countdown, then record. The text starts when the count reaches zero.
    private func beginCountdown() {
        let n = preset.prompter.countdownSec
        guard n > 0 else { startRecording(); return }
        expandedControl = nil
        editingLayout = false
        countdownTask?.cancel()
        countdownTask = Task { @MainActor in
            for i in stride(from: n, through: 1, by: -1) {
                withAnimation(.easeOut(duration: 0.2)) { countdown = i }
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            countdown = nil
            startRecording()
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdown = nil
    }

    /// Retake: mark the time, jump the text back to the start of the current line, keep recording.
    private func retake() {
        guard camera.isRecording else { return }
        camera.sidecar?.retake(line: engine.currentLine)
        engine.jumpToLineStart()
        showToast("Retake marked · line \(engine.currentLine + 1)")
    }

    private func showToast(_ text: String) {
        withAnimation { toast = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if toast == text { withAnimation { toast = nil } }
        }
    }

    /// Bluetooth page-turner / keyboard.
    private func handleKey(_ key: String) {
        let k = preset.prompter.keys
        if k.playPause.contains(key) { engine.toggle() }
        else if k.backLine.contains(key) { engine.backOneLine() }
        else if k.faster.contains(key) { settings.active.prompter.speed = min(((preset.prompter.speed + 0.1) * 10).rounded() / 10, 10) }
        else if k.slower.contains(key) { settings.active.prompter.speed = max(((preset.prompter.speed - 0.1) * 10).rounded() / 10, 0.1) }
        else if k.retake.contains(key) { retake() }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        let delay = preset.ui.autoHideSec
        guard delay > 0 else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled && camera.isRecording && expandedControl == nil {
                withAnimation(.easeInOut(duration: 0.4)) { chromeVisible = false }
            }
        }
    }

    /// Full brightness while recording (if set) and whenever the front screen flash is on.
    private func updateBrightness() {
        setBrightness(full: screenFlashOn || (camera.isRecording && preset.ui.maxBrightness))
    }

    private func setBrightness(full: Bool) {
        guard let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen else { return }
        if full {
            if savedBrightness == nil { savedBrightness = screen.brightness }
            screen.brightness = 1
        } else if let b = savedBrightness {
            screen.brightness = b
            savedBrightness = nil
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

    /// Tap near an edge shows / hides the controls; anywhere else focuses there.
    private func handlePreviewTap(_ loc: CGPoint, size: CGSize) {
        if expandedControl != nil {
            expandedControl = nil
            return
        }
        let edge: CGFloat = 36
        let nearEdge = loc.x < edge || loc.y < edge || loc.x > size.width - edge || loc.y > size.height - edge
        if nearEdge {
            withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
            return
        }
        // The picture may be flipped on screen (mirror); focus needs the camera layer's own point.
        let layerPoint = CGPoint(x: previewFlip.width < 0 ? size.width - loc.x : loc.x,
                                 y: previewFlip.height < 0 ? size.height - loc.y : loc.y)
        camera.focus(atLayerPoint: layerPoint)
        focusPoint = loc
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if focusPoint == loc { withAnimation { focusPoint = nil } }
        }
    }

    private func refreshTakeCount() {
        takeCount = TakeStore.pending().count
    }

    // MARK: - Everything drawn over the camera (turns with the phone)

    @ViewBuilder
    private func overlayContent(size: CGSize) -> some View {
        ZStack {
            if preset.aids.level {
                LevelOverlay(layout: layoutKey)
            }

            PrompterOverlay(screen: size, layoutKey: layoutKey, engine: engine,
                            text: scriptText, editing: $editingLayout, showBar: true,
                            avoid: panelArea)

            if camera.access == .denied {
                permissionMessage
            }

            if let n = countdown {
                Text("\(n)")
                    .font(.system(size: 120, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(radius: 10)
                    .transition(.scale.combined(with: .opacity))
                    .id(n)
                    .allowsHitTesting(false)
            }

            if let toast {
                Text(toast)
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(.black.opacity(0.75)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .allowsHitTesting(false)
            }

            if !camera.problems.isEmpty && !camera.isRecording && dismissedProblems != camera.problems {
                ProblemBanner(problems: camera.problems) { dismissedProblems = camera.problems }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .padding(.horizontal, 24)
            }

            if layoutKey.isLandscape, let c = expandedControl {
                QuickControlEditor(camera: camera, control: c) { expandedControl = nil }
                    .padding(.horizontal, 90)
            }

            controlsPanel
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: panelAlignment)
                .padding(layoutKey.isLandscape
                         ? EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
                         : EdgeInsets(top: 50, leading: 12, bottom: 30, trailing: 12))
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Layout of the controls

    /// Rough space the record panel takes, so the speed bar doesn't land on it.
    private var panelArea: EdgeInsets {
        let compact = camera.isRecording && !chromeVisible
        switch layoutKey {
        case .portrait: return EdgeInsets(top: 0, leading: 0, bottom: compact ? 120 : 230, trailing: 0)
        case .landscapeCameraLeft: return EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: compact ? 110 : 230)
        case .landscapeCameraRight: return EdgeInsets(top: 0, leading: compact ? 110 : 230, bottom: 0, trailing: 0)
        }
    }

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
        let outer = side ? AnyLayout(HStackLayout(alignment: .center, spacing: 16))
                         : AnyLayout(VStackLayout(alignment: .center, spacing: 10))
        let inner = side ? AnyLayout(VStackLayout(alignment: .center, spacing: 12))
                         : AnyLayout(HStackLayout(alignment: .center, spacing: 14))

        return outer {
            if !side, let c = expandedControl {
                QuickControlEditor(camera: camera, control: c) { expandedControl = nil }
            }
            if layoutKey == .landscapeCameraRight {
                inner { mainGroup }
                if chromeVisible && showLenses && !camera.isRecording { inner { lensGroup } }
                QuickControls(camera: camera, vertical: side, recording: camera.isRecording, expanded: $expandedControl)
            } else {
                QuickControls(camera: camera, vertical: side, recording: camera.isRecording, expanded: $expandedControl)
                if chromeVisible && showLenses && !camera.isRecording { inner { lensGroup } }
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
            if chromeVisible || camera.isRecording {
                Text("\(camera.storageMinutesLeft) min")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(camera.warnings.contains(.lowStorage) ? .red : .white.opacity(0.7))
            }
            ForEach(Array(camera.warnings).sorted { $0.rawValue < $1.rawValue }) { w in
                Text(Self.shortWarning(w))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(.black.opacity(0.45)))
    }

    static func shortWarning(_ w: CameraWarning) -> String {
        switch w {
        case .droppedFrames: return "DROPPED FRAMES"
        case .hot: return "HOT"
        case .lowStorage: return "LOW STORAGE"
        case .lowBattery: return "BATTERY"
        case .lowLight: return "LOW LIGHT"
        case .orientation: return "TURN PHONE"
        case .voiceIsolation: return "VOICE ISOLATION"
        }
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

    /// Symmetric row: two buttons, record, two buttons. While recording: Retake and Stop only.
    @ViewBuilder private var mainGroup: some View {
        if camera.isRecording {
            // Only what you can use mid-take.
            if chromeVisible {
                CircleButton(system: "doc.text") { sheet = .scripts }
                RetakeButton { retake() }
            }
            RecordButton(isRecording: true, holdToStop: preset.ui.holdToStop,
                         onHint: { showToast("Hold to stop") }) { camera.stopRecording() }
            if chromeVisible {
                CircleButton(system: "arrow.triangle.2.circlepath.camera") {
                    settings.active.camera.position = preset.camera.position == .front ? .back : .front
                }
            }
        } else {
            if chromeVisible {
                CircleButton(system: "doc.text") { sheet = .scripts }
                CircleButton(system: "film.stack", badge: takeCount) { sheet = .takes }
            }
            RecordButton(isRecording: false, holdToStop: false, onHint: {}) { toggleRecording() }
            if chromeVisible {
                CircleButton(system: "arrow.triangle.2.circlepath.camera") {
                    settings.active.camera.position = preset.camera.position == .front ? .back : .front
                }
                CircleButton(system: "gearshape") { sheet = .settings }
            }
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

/// Settings this camera can't do, with the nearest option. Tap to dismiss.
struct ProblemBanner: View {
    let problems: [String]
    let onDismiss: () -> Void
    var body: some View {
        Button(action: onDismiss) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(problems, id: \.self) { p in
                        Label(p, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.semibold))
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "xmark").font(.footnote.weight(.bold))
            }
            .foregroundStyle(.black)
            .padding(10)
            .frame(maxWidth: 420, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.yellow.opacity(0.92)))
        }
        .buttonStyle(.plain)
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

/// Record / stop. With hold-to-stop on, stopping needs a half-second press, so stray taps never stop a take.
struct RecordButton: View {
    let isRecording: Bool
    let holdToStop: Bool
    let onHint: () -> Void
    let action: () -> Void
    @State private var pressing = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(.white, lineWidth: 4).frame(width: 70, height: 70)
            if pressing {
                Circle().trim(from: 0, to: 1).stroke(.red, lineWidth: 4).frame(width: 70, height: 70)
            }
            RoundedRectangle(cornerRadius: isRecording ? 6 : 28)
                .fill(.red)
                .frame(width: isRecording ? 28 : 56, height: isRecording ? 28 : 56)
                .animation(.easeInOut(duration: 0.2), value: isRecording)
        }
        .frame(width: 72, height: 72)
        .contentShape(Circle())
        .onTapGesture {
            if isRecording && holdToStop { onHint() } else { action() }
        }
        .onLongPressGesture(minimumDuration: 0.5, pressing: { p in
            if isRecording && holdToStop { pressing = p }
        }, perform: {
            pressing = false
            if isRecording && holdToStop { action() }
        })
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
        .accessibilityAddTraits(.isButton)
    }
}

/// Marks a retake: logs the time and jumps the text back to the start of the line. Recording continues.
struct RetakeButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: "arrow.uturn.backward.circle.fill").font(.system(size: 22, weight: .semibold))
                Text("Retake").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(.white)
            .frame(width: 64, height: 56)
            .background(RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.5)))
        }
        .buttonStyle(.plain)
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
