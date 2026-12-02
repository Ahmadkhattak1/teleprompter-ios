import SwiftUI
import UniformTypeIdentifiers

/// List of scripts: tap to use, swipe to delete or edit, + to add, paste, or import.
struct ScriptLibraryView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ScriptStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var editing: Script?
    @State private var importing = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.scripts) { script in
                    Button {
                        settings.selectedScriptID = script.id
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(script.displayTitle).font(.headline).foregroundStyle(.primary)
                                Text("\(script.wordCount) words · about \(minutes(script)) min")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if script.id == store.script(id: settings.selectedScriptID)?.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.yellow)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.delete(ids: [script.id])
                        } label: { Label("Delete", systemImage: "trash") }
                        Button { editing = script } label: { Label("Edit", systemImage: "pencil") }
                            .tint(.blue)
                    }
                    .contextMenu {
                        Button { editing = script } label: { Label("Edit", systemImage: "pencil") }
                        Button(role: .destructive) { store.delete(ids: [script.id]) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
            .overlay {
                if store.scripts.isEmpty {
                    ContentUnavailableView("No scripts", systemImage: "doc.text",
                                           description: Text("Tap + to write, paste, or import one."))
                }
            }
            .navigationTitle("Scripts")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { editing = Script(title: "", body: "") } label: {
                            Label("New script", systemImage: "square.and.pencil")
                        }
                        Button { pasteNew() } label: {
                            Label("Paste as new script", systemImage: "doc.on.clipboard")
                        }
                        Button { importing = true } label: {
                            Label("Import text file", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $editing) { script in
                ScriptEditorView(script: script) { saved in
                    if store.scripts.contains(where: { $0.id == saved.id }) {
                        store.update(saved)
                    } else {
                        let new = store.add(title: saved.title, body: saved.body)
                        settings.selectedScriptID = new.id
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text, .rtf]) { result in
                importFile(result)
            }
            .alert("Couldn't import", isPresented: Binding(
                get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(importError ?? "") }
        }
    }

    private func minutes(_ script: Script) -> Int {
        max(1, Int((Double(script.wordCount) / 150).rounded()))
    }

    private func pasteNew() {
        let text = UIPasteboard.general.string ?? ""
        guard !text.isEmpty else {
            importError = "The clipboard has no text."
            return
        }
        editing = Script(title: "", body: text)
    }

    private func importFile(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            importError = error.localizedDescription
        case .success(let url):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            var text: String?
            if url.pathExtension.lowercased() == "rtf",
               let attr = try? NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                  documentAttributes: nil) {
                text = attr.string
            } else {
                text = try? String(contentsOf: url, encoding: .utf8)
            }
            guard let text, !text.isEmpty else {
                importError = "That file has no readable text."
                return
            }
            let new = store.add(title: url.deletingPathExtension().lastPathComponent, body: text)
            settings.selectedScriptID = new.id
        }
    }
}

struct ScriptEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Script
    let onSave: (Script) -> Void

    init(script: Script, onSave: @escaping (Script) -> Void) {
        _draft = State(initialValue: script)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField("Title", text: $draft.title)
                    .font(.title3.weight(.semibold))
                    .padding()
                Divider()
                TextEditor(text: $draft.body)
                    .font(.body)
                    .padding(.horizontal, 12)
            }
            .navigationTitle(draft.title.isEmpty ? "Script" : draft.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        if let text = UIPasteboard.general.string { draft.body += (draft.body.isEmpty ? "" : "\n\n") + text }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                }
            }
        }
    }
}
