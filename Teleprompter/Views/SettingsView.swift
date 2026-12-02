import SwiftUI

/// Text, scrolling and camera settings. Opens as a half sheet so you can watch the
/// text change live behind it.
struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    let camera: CameraController

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section("Text") {
                    SliderRow(title: "Size", value: $settings.style.fontSize, range: 14...120, step: 1, format: "%.0f")
                    Picker("Font", selection: $settings.style.font) {
                        ForEach(FontChoice.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Weight", selection: $settings.style.weight) {
                        ForEach(WeightChoice.allCases) { Text($0.label).tag($0) }
                    }
                    SliderRow(title: "Line spacing", value: $settings.style.lineSpacing, range: 0...60, step: 1, format: "%.0f")
                    Picker("Alignment", selection: $settings.style.alignment) {
                        ForEach(TextAlign.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    ColorPicker("Text color", selection: Binding(
                        get: { settings.style.textColor.color },
                        set: { settings.style.textColor = RGBA($0) }), supportsOpacity: false)
                    SliderRow(title: "Side padding", value: $settings.style.horizontalPadding, range: 0...60, step: 1, format: "%.0f")
                    Toggle("Mirror text (for a glass prompter rig)", isOn: $settings.style.mirrorText)
                }

                Section("Background") {
                    SliderRow(title: "Opacity", value: $settings.style.backgroundOpacity, range: 0...1, step: 0.05, format: "%.0f%%", scale: 100)
                    ColorPicker("Color", selection: Binding(
                        get: { settings.style.backgroundColor.color },
                        set: { settings.style.backgroundColor = RGBA($0) }), supportsOpacity: false)
                    SliderRow(title: "Corner radius", value: $settings.style.cornerRadius, range: 0...40, step: 1, format: "%.0f")
                }

                Section {
                    SliderRow(title: "Fade top", value: $settings.style.fadeTop, range: 0...0.5, step: 0.01, format: "%.0f%%", scale: 100)
                    SliderRow(title: "Fade bottom", value: $settings.style.fadeBottom, range: 0...0.5, step: 0.01, format: "%.0f%%", scale: 100)
                    SliderRow(title: "Start line", value: $settings.style.readingPosition, range: 0...0.8, step: 0.01, format: "%.0f%%", scale: 100)
                } header: {
                    Text("Fade and start line")
                } footer: {
                    Text("Start line is where the first line sits inside the box, from the top.")
                }

                Section {
                    SliderRow(title: "Speed", value: $settings.style.speed, range: 5...300, step: 1, format: "%.0f")
                    Toggle("Start scrolling with recording", isOn: $settings.style.linkScrollToRecord)
                    if settings.style.linkScrollToRecord {
                        SliderRow(title: "Delay after record", value: $settings.style.scrollStartDelay, range: 0...10, step: 0.5, format: "%.1f s")
                    }
                } header: {
                    Text("Scrolling")
                } footer: {
                    Text("When off, recording and scrolling are separate: use the play button to start the text whenever you like. You can always drag the text by hand, even while recording.")
                }

                Section {
                    Picker("Resolution", selection: $settings.capture.resolution) {
                        ForEach(VideoResolution.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Frame rate", selection: $settings.capture.frameRate) {
                        ForEach(FrameRate.allCases) { Text("\($0.rawValue) fps").tag($0) }
                    }
                    Picker("Format", selection: $settings.capture.codec) {
                        ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("HDR (Dolby Vision / HLG)", isOn: $settings.capture.hdr)
                    Picker("Stabilization", selection: $settings.capture.stabilization) {
                        ForEach(StabilizationChoice.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Recording as", value: camera.formatSummary)
                } header: {
                    Text("Video quality")
                } footer: {
                    Text(camera.isRecording ? "Stop recording to change video settings." :
                         "If a lens can't do the chosen setting, the closest one it supports is used.")
                }
                .disabled(camera.isRecording)

                Section("Front camera") {
                    Toggle("Mirror the recorded video", isOn: $settings.capture.mirrorFrontRecording)
                    Toggle("Mirror the live preview", isOn: $settings.capture.mirrorFrontPreview)
                }
                .disabled(camera.isRecording)

                Section("Other") {
                    Toggle("Fill screen with preview", isOn: $settings.capture.previewFill)
                    Toggle("Volume buttons start/stop recording", isOn: $settings.capture.hardwareButtonsRecord)
                    Toggle("Review each take after recording", isOn: $settings.capture.autoReview)
                    Button("Reset text settings", role: .destructive) {
                        let speed = settings.style.speed
                        settings.style = PrompterStyle()
                        settings.style.speed = speed
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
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
