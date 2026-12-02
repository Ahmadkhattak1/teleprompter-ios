import SwiftUI
import UniformTypeIdentifiers

/// Settings → Advanced → Settings as JSON.
/// Paste, Check (lists every change, error and warning), then Apply. Nothing is read from the
/// clipboard unless you tap Paste, and nothing changes unless you tap Apply.
struct JSONSettingsView: View {
    @Environment(AppSettings.self) private var settings

    @State private var text = ""
    @State private var result: ConfigJSON.CheckResult?
    @State private var confirmWarnings = false
    @State private var importing = false
    @State private var applied = false
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 180)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: text) { _, _ in result = nil; applied = false }
                HStack {
                    Button("Paste") { text = UIPasteboard.general.string ?? "" }
                    Spacer()
                    Button("Clear", role: .destructive) { text = "" }
                        .disabled(text.isEmpty)
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Paste settings")
            } footer: {
                Text("Schema \"\(ConfigJSON.schema)\". \"settings\" changes the active preset (add a \"name\" to save it as a new preset instead). \"presets\" creates or replaces presets; missing keys get defaults. \"activePreset\" switches, and creates the preset if it doesn't exist.")
            }

            Section {
                Button("Check") {
                    result = ConfigJSON.check(text, presets: settings.presets, active: settings.activePresetName)
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let r = result {
                    ForEach(r.errors, id: \.self) { Label($0, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
                    ForEach(r.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
                    if r.errors.isEmpty {
                        ForEach(r.changes, id: \.self) { Text($0).font(.footnote.monospaced()) }
                    }
                    Button(applied ? "Applied" : "Apply") {
                        if r.warnings.isEmpty { apply(r) } else { confirmWarnings = true }
                    }
                    .disabled(!r.canApply || applied)
                    .fontWeight(.semibold)
                }
            } footer: {
                if let r = result, !r.errors.isEmpty {
                    Text("Fix the errors to apply. Nothing has changed.")
                }
            }

            Section("Current settings") {
                Button(copied ? "Copied" : "Copy current settings") {
                    UIPasteboard.general.string = ConfigJSON.export(presets: settings.presets, active: settings.activePresetName)
                    copied = true
                }
                ShareLink(item: exportFile()) {
                    Label("Export .json", systemImage: "square.and.arrow.up")
                }
                Button {
                    importing = true
                } label: {
                    Label("Import .json", systemImage: "square.and.arrow.down")
                }
            }
        }
        .navigationTitle("Settings as JSON")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Some values aren't supported by this camera", isPresented: $confirmWarnings, titleVisibility: .visible) {
            Button("Apply anyway") { if let r = result { apply(r) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The nearest supported option is used while recording, and a banner shows it.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { res in
            if case .success(let url) = res {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                if let s = try? String(contentsOf: url, encoding: .utf8) {
                    text = s
                    result = ConfigJSON.check(s, presets: settings.presets, active: settings.activePresetName)
                }
            }
        }
    }

    private func apply(_ r: ConfigJSON.CheckResult) {
        guard r.canApply else { return }
        settings.presets = r.presets
        settings.activate(r.activePreset)
        applied = true
    }

    private func exportFile() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("AYK Teleprompter settings.json")
        let json = ConfigJSON.export(presets: settings.presets, active: settings.activePresetName)
        try? json.data(using: .utf8)?.write(to: url, options: .atomic)
        return url
    }
}
