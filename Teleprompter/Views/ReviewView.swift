import SwiftUI
import AVKit

/// Watch a take, then save it to Photos, discard it, or keep it for later.
struct ReviewView: View {
    @Environment(AppSettings.self) private var settings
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
                HStack {
                    Text(info)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    ShareLink(items: shareItems) {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .font(.footnote.weight(.semibold))
                }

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
                                Label(isKept ? "Done" : "Keep", systemImage: "checkmark")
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
        .onAppear {
            NotificationCenter.default.post(name: .playbackWillStart, object: nil)
            player.automaticallyWaitsToMinimizeStalling = false
            // Give the audio a moment to switch to the speaker, then play.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { player.play() }
        }
        .onDisappear {
            player.pause()
            NotificationCenter.default.post(name: .playbackDidEnd, object: nil)
        }
        .confirmationDialog("Discard this take?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard take", role: .destructive) {
                player.pause()
                player.replaceCurrentItem(with: nil)
                TakeStore.discard(url)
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

    /// Already in Recordings (opened from the kept list).
    private var isKept: Bool {
        url.deletingLastPathComponent().standardizedFileURL == TakeStore.keptDir.standardizedFileURL
    }

    /// Video and its sidecar together.
    private var shareItems: [URL] {
        let side = TakeStore.sidecar(for: url)
        return FileManager.default.fileExists(atPath: side.path) ? [url, side] : [url]
    }

    private func save() {
        saving = true
        player.pause()
        player.replaceCurrentItem(with: nil)
        Task {
            do {
                try await TakeStore.keep(url, location: isKept ? .files : settings.active.files.saveLocation)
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

/// Takes waiting for review, and takes you kept in the Files app.
struct TakesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pending: [URL] = []
    @State private var kept: [URL] = []
    @State private var selected: TakeRef?

    var body: some View {
        NavigationStack {
            List {
                Section("Waiting for review") {
                    ForEach(pending, id: \.self) { url in row(url) }
                }
                Section("Kept in Files") {
                    ForEach(kept, id: \.self) { url in row(url) }
                }
            }
            .overlay {
                if pending.isEmpty && kept.isEmpty {
                    ContentUnavailableView("No takes", systemImage: "film",
                                           description: Text("Takes you record show up here."))
                }
            }
            .navigationTitle("Takes")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear(perform: reload)
            .fullScreenCover(item: $selected, onDismiss: reload) { ref in
                ReviewView(url: ref.url) { selected = nil }
            }
        }
    }

    private func row(_ url: URL) -> some View {
        Button { selected = TakeRef(url: url) } label: { TakeRow(url: url) }
            .swipeActions {
                Button(role: .destructive) {
                    TakeStore.discard(url)
                    reload()
                } label: { Label("Delete", systemImage: "trash") }
            }
    }

    private func reload() {
        pending = TakeStore.pending()
        kept = TakeStore.kept()
    }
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
