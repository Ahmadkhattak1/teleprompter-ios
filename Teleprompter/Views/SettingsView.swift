import SwiftUI

/// All settings of the active preset. Opens as a half sheet so you can watch the text change live.
/// Only options the selected camera supports are listed.
struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScriptStore.self) private var scripts
    @Environment(\.dismiss) private var dismiss
    let camera: CameraController

    @State private var newPresetName = ""
    @State private var askingName = false
    @State private var confirmReset = false

    private var caps: CameraCapabilities { CameraCapabilities.query(position: settings.active.camera.position) }

    var body: some View {
        NavigationStack {
            Form {
                presetSection

                if !camera.problems.isEmpty {
                    Section {
                        ForEach(camera.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
                    }
                }

                Section("Teleprompter") {
                    category("Text and box", "textformat.size", .orange) { textPage }
                    category("Scrolling", "arrow.down.circle", .blue) { scrollingPage }
                }
                Section("Recording") {
                    category("Camera and video", "camera", .gray) { cameraPage }
                    category("Audio", "mic", .red) { audioPage }
                    category("Recording screen", "rectangle.on.rectangle", .purple) { screenPage }
                    category("Helpers (level, zebras, guides)", "level", .green) { aidsPage }
                }
                Section("Saving") {
                    category("Files and saving", "folder", .teal) { filesPage }
                    category("Advanced", "gearshape.2", .gray) { advancedPage }
                }
            }
            .disabled(camera.isRecording)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Save preset as", isPresented: $askingName) {
                TextField("Name", text: $newPresetName)
                Button("Save") { settings.saveActive(as: newPresetName) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Reset \"\(settings.active.name)\" to its defaults?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset", role: .destructive) { settings.resetActiveToDefaults() }
            }
        }
    }

    private func category<Destination: View>(_ title: String, _ icon: String, _ tint: Color,
                                             @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .disabled(camera.isRecording)
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7).fill(tint))
            }
        }
    }

    // MARK: - Text and box (with a live preview)

    private var textPage: some View {
        @Bindable var settings = settings
        let p = settings.active
        return VStack(spacing: 0) {
            TextStylePreview(text: previewText, config: p.prompter)
                .frame(height: 200)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Form {
                Section("Text") {
                    SliderRow(title: "Size", value: $settings.active.prompter.fontSize, range: 14...120, step: 1, format: "%.0f")
                    Picker("Alignment", selection: $settings.active.prompter.alignment) {
                        Image(systemName: "text.alignleft").tag("left")
                        Image(systemName: "text.aligncenter").tag("center")
                        Image(systemName: "text.alignright").tag("right")
                        Image(systemName: "text.justify").tag("justified")
                    }
                    .pickerStyle(.segmented)
                    Picker("Font", selection: $settings.active.prompter.font) {
                        Text("Default (SF Pro)").tag("system")
                        Text("Rounded").tag("rounded")
                        Text("Serif").tag("serif")
                        Text("Monospaced").tag("mono")
                    }
                    Picker("Weight", selection: $settings.active.prompter.weight) {
                        ForEach(["regular", "medium", "semibold", "bold", "heavy"], id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    SliderRow(title: "Line spacing", value: $settings.active.prompter.lineSpacing, range: 0...60, step: 1, format: "%.0f")
                    Stepper("Words per line: \(p.prompter.wordsPerLine == 0 ? "fit box" : "\(p.prompter.wordsPerLine)")",
                            value: $settings.active.prompter.wordsPerLine, in: 0...20)
                    ColorPicker("Text colour", selection: hexBinding(\.textColour), supportsOpacity: false)
                    SliderRow(title: "Side padding", value: $settings.active.prompter.sidePadding, range: 0...60, step: 1, format: "%.0f")
                    Toggle("Mirror text (beam-splitter rig)", isOn: $settings.active.prompter.mirror)
                }
                Section("Box background") {
                    SliderRow(title: "Opacity", value: $settings.active.prompter.backgroundOpacity, range: 0...1, step: 0.05, format: "%.0f%%", scale: 100)
                    ColorPicker("Colour", selection: hexBinding(\.backgroundColour), supportsOpacity: false)
                    SliderRow(title: "Corner radius", value: $settings.active.prompter.cornerRadius, range: 0...40, step: 1, format: "%.0f")
                }
                Section {
                    Toggle("Fade at the top", isOn: Binding(
                        get: { settings.active.prompter.fadeTop > 0 },
                        set: { settings.active.prompter.fadeTop = $0 ? 0.18 : 0 }))
                    if p.prompter.fadeTop > 0 {
                        SliderRow(title: "Top fade", value: $settings.active.prompter.fadeTop, range: 0.01...0.5, step: 0.01, format: "%.0f%%", scale: 100)
                    }
                    Toggle("Fade at the bottom", isOn: Binding(
                        get: { settings.active.prompter.fadeBottom > 0 },
                        set: { settings.active.prompter.fadeBottom = $0 ? 0.22 : 0 }))
                    if p.prompter.fadeBottom > 0 {
                        SliderRow(title: "Bottom fade", value: $settings.active.prompter.fadeBottom, range: 0.01...0.5, step: 0.01, format: "%.0f%%", scale: 100)
                    }
                    SliderRow(title: "Reading line", value: $settings.active.prompter.startLine, range: 0...0.8, step: 0.01, format: "%.0f%%", scale: 100)
                } header: {
                    Text("Fade and reading line")
                } footer: {
                    Text("The preview above shows your script with these settings. To move or resize the box, close Settings and tap the move button under the text.")
                }
            }
        }
    }

    private var previewText: String {
        let body = scripts.script(id: settings.selectedScriptID)?.body ?? ""
        return body.isEmpty ? "This is how your script will look while you read it. Change the size, font, spacing and alignment below and watch this text update." : body
    }

    // MARK: - Scrolling

    private var scrollingPage: some View {
        @Bindable var settings = settings
        let p = settings.active
        return Form {
            Section {
                SliderRow(title: "Speed", value: $settings.active.prompter.speed, range: 0.1...5, step: 0.1, format: "%.1f×")
                Toggle("Start scrolling with recording", isOn: $settings.active.prompter.linkToRecord)
                if p.prompter.linkToRecord {
                    SliderRow(title: "Extra delay", value: $settings.active.prompter.startDelaySec, range: 0...10, step: 0.5, format: "%.1f s")
                }
                Stepper("Countdown: \(p.prompter.countdownSec == 0 ? "off" : "\(p.prompter.countdownSec) s")",
                        value: $settings.active.prompter.countdownSec, in: 0...10)
            } footer: {
                Text("Tap the text to start or pause. Drag it any time, even while recording. When \"Start scrolling with recording\" is off, recording and scrolling are separate.")
            }
            Section {
                Toggle("Scroll only while I speak", isOn: $settings.active.prompter.voicePaced)
                if p.prompter.voicePaced {
                    SliderRow(title: "Voice level", value: $settings.active.prompter.voiceThresholdDb, range: -60...(-15), step: 1, format: "%.0f dB")
                    HStack {
                        Text("Mic now")
                        Spacer()
                        Text(String(format: "%.0f dB", camera.audioAverageDB))
                            .monospacedDigit()
                            .foregroundStyle(Double(camera.audioAverageDB) >= p.prompter.voiceThresholdDb ? .green : .secondary)
                    }
                    SliderRow(title: "Wait before stopping", value: $settings.active.prompter.voiceHoldSec, range: 0.3...2, step: 0.1, format: "%.1f s")
                }
            } header: {
                Text("Voice pacing")
            } footer: {
                Text("Listens to the mic level on the phone (any language): the text moves while you talk and waits when you stop. Set Voice level just above \"Mic now\" while you're quiet.")
            }
        }
    }

    // MARK: - Camera and video

    private var cameraPage: some View {
        @Bindable var settings = settings
        let p = settings.active
        return Form {
            Section {
                Picker("Camera", selection: $settings.active.camera.position) {
                    Text("Front").tag(CameraPosition.front)
                    Text("Back").tag(CameraPosition.back)
                }
                .pickerStyle(.segmented)
                if p.camera.position == .back {
                    Picker("Lens", selection: $settings.active.camera.lens) {
                        ForEach(caps.lenses) { Text($0.label).tag($0.label) }
                    }
                }
                if p.camera.position == .front {
                    Toggle("Mirror the preview", isOn: $settings.active.camera.mirrorPreview)
                }
                Toggle("Fill the screen with the picture", isOn: $settings.active.camera.previewFill)
            } header: {
                Text("Camera")
            } footer: {
                Text("Recordings are never mirrored. Lenses never switch on their own and there is no digital zoom.")
            }

            Section {
                Picker("Orientation", selection: $settings.active.format.orientation) {
                    Text("Horizontal 16:9").tag(RecordOrientation.landscape)
                    Text("Vertical 9:16").tag(RecordOrientation.vertical)
                }
                Picker("Resolution", selection: $settings.active.format.resolution) {
                    ForEach(options(caps.supportedResolutions(lens: p.camera.lens, colour: p.format.colour), current: p.format.resolution), id: \.self) {
                        Text($0.label).tag($0)
                    }
                }
                Picker("Frame rate", selection: $settings.active.format.fps) {
                    ForEach(options(caps.supportedFrameRates(lens: p.camera.lens, resolution: p.format.resolution, colour: p.format.colour), current: p.format.fps), id: \.self) {
                        Text("\($0.rawValue) fps").tag($0)
                    }
                }
                LabeledContent("Recording as", value: camera.formatSummary)
            } header: {
                Text("Video")
            } footer: {
                Text("Horizontal means the camera is on your left and the charging port on your right. The text and buttons turn to match. Orientation isn't part of a preset; switch it here or with the 16:9 / 9:16 button on the camera screen. \"4K 4:3\" records more of the sensor (more picture above and below when horizontal) at 30 fps; use it when you want room to reframe later.")
            }

            Section {
                Picker("Codec", selection: $settings.active.format.codec) {
                    ForEach(Codec.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Bitrate", selection: bitrateKind) {
                    Text("Standard").tag("standard")
                    Text("High").tag("high")
                    Text("Max").tag("max")
                    Text("Custom").tag("custom")
                }
                if case .custom(let v) = p.format.bitrateMbps {
                    SliderRow(title: "Custom bitrate", value: Binding(
                        get: { v }, set: { settings.active.format.bitrateMbps = .custom($0.rounded()) }),
                              range: 5...300, step: 1, format: "%.0f Mbps")
                }
                LabeledContent("File size", value: sizeText(p))
                Picker("Colour", selection: $settings.active.format.colour) {
                    Text("SDR (Rec.709)").tag(Colour.sdr)
                    if caps.supportsHDR(lens: p.camera.lens) || p.format.colour == .hdr { Text("HDR (HLG)").tag(Colour.hdr) }
                }
                Picker("Stabilization", selection: $settings.active.format.stabilization) {
                    ForEach(options(caps.supportedStabilization(lens: p.camera.lens, format: p.format), current: p.format.stabilization), id: \.self) {
                        Text($0.rawValue.capitalized).tag($0)
                    }
                }
                Picker("Anti-banding", selection: $settings.active.format.antiBanding) {
                    Text("Auto").tag(AntiBanding.auto)
                    if p.format.antiBanding != .auto { Text(p.format.antiBanding.rawValue).tag(p.format.antiBanding) }
                }
            } header: {
                Text("Quality")
            } footer: {
                Text("Frame rate is always constant. In low light the ISO rises instead of dropping frames, and you'll see a warning. iPhone handles anti-banding automatically.")
            }
        }
    }

    // MARK: - Audio

    private var audioPage: some View {
        @Bindable var settings = settings
        let p = settings.active
        return Form {
            Section {
                Picker("Input", selection: $settings.active.audio.input) {
                    ForEach(micOptions(p)) { Text($0.name).tag($0.id) }
                }
                LabeledContent("Active", value: camera.micName)
                Picker("Gain", selection: $settings.active.audio.gain) {
                    Text("Manual").tag(GainMode.manual)
                    Text("Auto").tag(GainMode.auto)
                }
                .pickerStyle(.segmented)
                if p.audio.gain == .manual {
                    SliderRow(title: "Input gain", value: $settings.active.audio.gainDb, range: -20...20, step: 1, format: "%+.0f")
                }
                HStack {
                    Text("Level")
                    Spacer()
                    AudioMeter(db: camera.audioPeakDB).scaleEffect(1.4)
                }
                Toggle("Processing (noise suppression, auto gain)", isOn: $settings.active.audio.processing)
                ForEach(camera.audioProblems, id: \.self) {
                    Label($0, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
                }
                if camera.warnings.contains(.voiceIsolation) {
                    Button("Voice Isolation is on. Turn it off…") { camera.showMicModes() }
                        .foregroundStyle(.yellow)
                }
            } header: {
                Text("Microphone")
            } footer: {
                Text("Bluetooth mics are left out on purpose (delay and lower quality). Talk and watch the level: keep peaks below −3 dB.")
            }
            Section("File format") {
                Picker("Sample rate", selection: $settings.active.audio.sampleRate) {
                    Text("48 kHz").tag(48000)
                    Text("44.1 kHz").tag(44100)
                }
                Picker("Format", selection: $settings.active.audio.format) {
                    Text("PCM (uncompressed)").tag(AudioFormat.pcm)
                    Text("AAC").tag(AudioFormat.aac)
                }
                if p.audio.format == .pcm {
                    Picker("Bit depth", selection: $settings.active.audio.bitDepth) {
                        Text("24-bit").tag(24)
                        Text("16-bit").tag(16)
                    }
                } else {
                    Picker("AAC bitrate", selection: $settings.active.audio.aacKbps) {
                        ForEach([128, 192, 256, 320], id: \.self) { Text("\($0) kbps").tag($0) }
                    }
                }
            }
        }
    }

    // MARK: - Recording screen

    private var screenPage: some View {
        @Bindable var settings = settings
        let p = settings.active
        return Form {
            Section("Buttons") {
                Toggle("Hold to stop (½ second)", isOn: $settings.active.ui.holdToStop)
                Toggle("Volume buttons start / stop", isOn: $settings.active.ui.hardwareButtons)
                SliderRow(title: "Hide controls after", value: $settings.active.ui.autoHideSec, range: 0...10, step: 1, format: "%.0f s")
                Toggle("Review each take", isOn: $settings.active.ui.autoReview)
            }
            Section {
                Toggle("Full brightness while recording", isOn: $settings.active.ui.maxBrightness)
                Toggle("Front screen flash", isOn: $settings.active.ui.screenFlash)
                if p.ui.screenFlash {
                    SliderRow(title: "Flash strength", value: $settings.active.ui.screenFlashStrength, range: 0.3...0.9, step: 0.05, format: "%.0f%%", scale: 100)
                }
            } header: {
                Text("Screen")
            } footer: {
                Text("Screen flash lights your face from the screen in low light (front camera only). You can also switch it with the ⚡ button.")
            }
        }
    }

    // MARK: - Helpers on the preview

    private var aidsPage: some View {
        @Bindable var settings = settings
        let p = settings.active
        return Form {
            Section {
                Toggle("Tripod level", isOn: $settings.active.aids.level)
                Toggle("Zebras", isOn: $settings.active.aids.zebras)
                if p.aids.zebras {
                    SliderRow(title: "Zebra level", value: $settings.active.aids.zebraThreshold, range: 90...100, step: 1, format: "%.0f%%")
                }
                Picker("Framing guide", selection: $settings.active.aids.guide) {
                    Text("Off").tag(GuideMode.off)
                    Text("Centre").tag(GuideMode.centre)
                    Text("Thirds").tag(GuideMode.thirds)
                    Text("Both").tag(GuideMode.both)
                }
            } footer: {
                Text("These are drawn on the screen only and never recorded.")
            }
        }
    }

    // MARK: - Files

    private var filesPage: some View {
        @Bindable var settings = settings
        let p = settings.active
        return Form {
            Section {
                Picker("Save kept takes to", selection: $settings.active.files.saveLocation) {
                    Text("Photos").tag(SaveLocation.photos)
                    Text("Files app only").tag(SaveLocation.files)
                }
                TextField("Name pattern", text: $settings.active.files.namePattern)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                LabeledContent("Example", value: TakeStore.fileName(pattern: p.files.namePattern, preset: p.name,
                                                                     script: "Script", take: (settings.takeCounters[p.name] ?? 0) + 1) + ".mov")
                Toggle("Write sidecar .json", isOn: $settings.active.files.sidecar)
                Toggle("Remind me about Do Not Disturb", isOn: $settings.active.files.dndPrompt)
            } footer: {
                Text("Tokens: {preset} {script} {NN} and date parts like {yyyyMMdd-HHmmss}. Takes and sidecars are in the Files app under On My iPhone › AYK Teleprompter.")
            }
        }
    }

    private var advancedPage: some View {
        Form {
            Section {
                NavigationLink("Settings as JSON") { JSONSettingsView() }
                Button("Reset this preset to defaults", role: .destructive) { confirmReset = true }
            }
        }
    }

    private var presetSection: some View {
        Section("Preset") {
            Picker("Active preset", selection: Binding(
                get: { settings.activePresetName }, set: { settings.activate($0) })) {
                ForEach(settings.presets) { Text($0.name).tag($0.name) }
            }
            Button("Save current settings as…") {
                newPresetName = ""
                askingName = true
            }
            if settings.presets.count > 1 {
                Button("Delete \"\(settings.activePresetName)\"", role: .destructive) {
                    settings.deletePreset(settings.activePresetName)
                }
            }
        }
    }

    // MARK: Helpers

    /// Supported options, plus the current one so a saved-but-unsupported value stays visible.
    private func options<T: Hashable>(_ supported: [T], current: T) -> [T] {
        supported.contains(current) ? supported : supported + [current]
    }

    private var bitrateKind: Binding<String> {
        Binding(
            get: {
                switch settings.active.format.bitrateMbps {
                case .standard: return "standard"
                case .high: return "high"
                case .max: return "max"
                case .custom: return "custom"
                }
            },
            set: { kind in
                switch kind {
                case "standard": settings.active.format.bitrateMbps = .standard
                case "high": settings.active.format.bitrateMbps = .high
                case "max": settings.active.format.bitrateMbps = .max
                default: settings.active.format.bitrateMbps = .custom(settings.active.format.mbps)
                }
            })
    }

    private func sizeText(_ p: Preset) -> String {
        let perMin = CameraController.bytesPerMinute(p)
        let mb = perMin / 1_000_000
        let minutes = perMin > 0 ? Int(Double(TakeStore.freeBytes) / perMin) : 0
        return "\(Int(p.format.mbps)) Mbps · \(Int(mb)) MB/min · \(minutes) min left"
    }

    private func micOptions(_ p: Preset) -> [MicOption] {
        var list = camera.mics
        if !list.contains(where: { $0.id == "builtin" }) { list.insert(MicOption(id: "builtin", name: "iPhone microphone"), at: 0) }
        if !list.contains(where: { $0.id == p.audio.input }) { list.append(MicOption(id: p.audio.input, name: "\(p.audio.input) (not connected)")) }
        return list
    }

    private func hexBinding(_ key: WritableKeyPath<PrompterConfig, String>) -> Binding<Color> {
        Binding(
            get: { Color(UIColor(hex: settings.active.prompter[keyPath: key]) ?? .white) },
            set: { settings.active.prompter[keyPath: key] = UIColor($0).hexString })
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String
    var scale: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value * scale))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}

/// Your script drawn with the current text settings, over a dark stand-in for the camera.
struct TextStylePreview: View {
    let text: String
    let config: PrompterConfig
    @State private var engine = PrompterEngine()

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.28), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
            PrompterTextView(text: text, config: config, engine: engine,
                             rewindToken: 0, backLineToken: 0, lineStartToken: 0,
                             interactive: false, isPlaying: false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .topTrailing) {
            Text("Preview")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(.black.opacity(0.5)))
                .padding(6)
        }
        .allowsHitTesting(false)
    }
}
