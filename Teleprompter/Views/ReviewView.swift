import SwiftUI
import AVKit

/// Watch a take, then save it to Photos, discard it, or keep it for later.
struct ReviewView: View {
    let url: URL
    let onFinish: () -> Void

    @State private var player: AVPlayer
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var errorText: String?
    @State private var info = ""

    init(url: URL, onFinish: @escaping () -> Void) {
        self.url = url
        self.onFinish = onFinish
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VStack(spacing: 0) {
            VideoPlayer(player: player)
                .background(.black)

            VStack(spacing: 12) {
                Text(info)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    Button(role: .destructive) {
                        confirmDiscard = true
                    } label: {
                        Label("Discard", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)

                    Button {
                        player.pause()
                        onFinish()
                    } label: {
                        Label("Later", systemImage: "clock")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        save()
                    } label: {
                        Group {
                            if saving {
                                ProgressView()
                            } else {
                                Label("Save", systemImage: "square.and.arrow.down")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                }
                .controlSize(.large)
                .disabled(saving)
            }
            .padding()
            .background(.black)
        }
        .background(Color.black.ignoresSafeArea())
        .task { await loadInfo() }
        .onDisappear { player.pause() }
        .confirmationDialog("Discard this take?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard take", role: .destructive) {
                player.pause()
                player.replaceCurrentItem(with: nil)
                TakeStore.delete(url)
                onFinish()
            }
        } message: {
            Text("It will be deleted and can't be recovered.")
        }
        .alert("Couldn't save", isPresented: Binding(
            get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
    }

    private func save() {
        saving = true
        player.pause()
        player.replaceCurrentItem(with: nil)
        Task {
            do {
                try await TakeStore.saveToPhotos(url)
                saving = false
                onFinish()
            } catch {
                saving = false
                errorText = error.localizedDescription
                player.replaceCurrentItem(with: AVPlayerItem(url: url))
            }
        }
    }

    private func loadInfo() async {
        let asset = AVURLAsset(url: url)
        var parts: [String] = []
        if let duration = try? await asset.load(.duration) {
            let s = Int(duration.seconds.isFinite ? duration.seconds : 0)
            parts.append(String(format: "%d:%02d", s / 60, s % 60))
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let props = try? await track.load(.naturalSize, .preferredTransform) {
            let r = CGRect(origin: .zero, size: props.0).applying(props.1)
            parts.append("\(Int(abs(r.width)))×\(Int(abs(r.height)))")
            if let fps = try? await track.load(.nominalFrameRate) {
                parts.append("\(Int(fps.rounded())) fps")
            }
        }
        let bytes = TakeStore.fileSize(url)
        parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        info = parts.joined(separator: "  ·  ")
    }
}

/// Takes you haven't saved or discarded yet.
struct TakesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var takes: [URL] = []
    @State private var selected: TakeRef?

    var body: some View {
        NavigationStack {
            List {
                ForEach(takes, id: \.self) { url in
                    Button { selected = TakeRef(url: url) } label: {
                        TakeRow(url: url)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            TakeStore.delete(url)
                            reload()
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
            .overlay {
                if takes.isEmpty {
                    ContentUnavailableView("No unsaved takes", systemImage: "film",
                                           description: Text("Takes you keep for later show up here."))
                }
            }
            .navigationTitle("Unsaved takes")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear(perform: reload)
            .fullScreenCover(item: $selected, onDismiss: reload) { ref in
                ReviewView(url: ref.url) { selected = nil }
            }
        }
    }

    private func reload() { takes = TakeStore.all() }
}

struct TakeRow: View {
    let url: URL
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Rectangle().fill(.gray.opacity(0.3))
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(TakeStore.creationDate(url), style: .date).font(.subheadline.weight(.semibold))
                Text(TakeStore.creationDate(url), style: .time).font(.caption).foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: TakeStore.fileSize(url), countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
        .task {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 200, height: 200)
            if let result = try? await generator.image(at: .zero) {
                thumbnail = UIImage(cgImage: result.image)
            }
        }
    }
}
