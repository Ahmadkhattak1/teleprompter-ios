import AVFoundation
import VideoToolbox
import UIKit

/// Everything needed to start one take.
struct RecordingPlan {
    let url: URL
    let width: Int
    let height: Int
    let fps: Int
    let codec: Codec
    let mbps: Double
    let colour: Colour
    let audio: AudioConfig
}

/// Writes one continuous file per take with AVAssetWriter: exact bitrate, constant frame rate,
/// Rec.709 (or HLG) colour tags, PCM or AAC audio. Only used on the capture data queue.
final class MovieRecorder {
    enum State { case idle, waitingForFirstFrame, recording, finishing }

    private(set) var state: State = .idle
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var plan: RecordingPlan?

    private(set) var firstPTS: CMTime = .invalid
    private var lastVideoPTS: CMTime = .invalid
    private var frameDuration = CMTime(value: 1, timescale: 30)
    private(set) var framesWritten = 0
    /// Pixel size of the file being written (width, height).
    var writtenSize: (Int, Int) { (plan?.width ?? 0, plan?.height ?? 0) }
    /// Frames skipped while waiting for the right size; after a few, the file adopts the size it gets.
    private var mismatchedFrames = 0
    private var audioFormat: CMFormatDescription?
    /// Set when the file had to take the camera's frame size instead of the planned one.
    var onSizeAdopted: ((Int, Int) -> Void)?

    /// Called (on the data queue) when a frame is lost: (time on the video clock, reason).
    var onDroppedFrame: ((Double, String) -> Void)?

    func start(_ plan: RecordingPlan, audioFormat: CMFormatDescription?) throws {
        guard state == .idle else { return }
        self.audioFormat = audioFormat
        mismatchedFrames = 0
        try? FileManager.default.removeItem(at: plan.url)
        let w = try AVAssetWriter(outputURL: plan.url, fileType: .mov)
        w.shouldOptimizeForNetworkUse = false
        // Keep the file readable even if the app is killed mid-take.
        w.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

        let profile: String
        if plan.codec == .hevc {
            profile = (plan.colour == .hdr ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String
        } else {
            profile = AVVideoProfileLevelH264HighAutoLevel
        }
        let colourProps: [String: Any] = plan.colour == .hdr
            ? [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
               AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
               AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
            : [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
               AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
               AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: plan.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoColorPropertiesKey: colourProps,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(plan.mbps * 1_000_000),
                AVVideoExpectedSourceFrameRateKey: plan.fps,
                AVVideoMaxKeyFrameIntervalKey: plan.fps,
                AVVideoProfileLevelKey: profile,
                AVVideoAllowFrameReorderingKey: true,
            ] as [String: Any],
        ]
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vIn.expectsMediaDataInRealTime = true
        guard w.canAdd(vIn) else { throw RecorderError.setup("The video settings were refused.") }
        w.add(vIn)

        var aIn: AVAssetWriterInput?
        if let fmt = audioFormat, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee {
            let channels = Int(min(max(asbd.mChannelsPerFrame, 1), 2))
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
            let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
            var settings: [String: Any] = [
                AVSampleRateKey: plan.audio.sampleRate,
                AVNumberOfChannelsKey: channels,
                AVChannelLayoutKey: layoutData,
            ]
            if plan.audio.format == .pcm {
                settings[AVFormatIDKey] = kAudioFormatLinearPCM
                settings[AVLinearPCMBitDepthKey] = plan.audio.bitDepth
                settings[AVLinearPCMIsFloatKey] = false
                settings[AVLinearPCMIsBigEndianKey] = false
                settings[AVLinearPCMIsNonInterleaved] = false
            } else {
                settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
                settings[AVEncoderBitRateKey] = plan.audio.aacKbps * 1000
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: fmt)
            input.expectsMediaDataInRealTime = true
            if w.canAdd(input) {
                w.add(input)
                aIn = input
            }
        }

        guard w.startWriting() else {
            throw RecorderError.setup(w.error?.localizedDescription ?? "Couldn't start the file.")
        }
        writer = w
        videoInput = vIn
        audioInput = aIn
        self.plan = plan
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(plan.fps))
        firstPTS = .invalid
        lastVideoPTS = .invalid
        framesWritten = 0
        state = .waitingForFirstFrame
    }

    func appendVideo(_ sample: CMSampleBuffer) {
        guard let writer, let videoInput, let plan else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        switch state {
        case .waitingForFirstFrame:
            // Only start on a frame of the exact size (rotation may take a frame to apply).
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { return }
            let fw = CVPixelBufferGetWidth(pb), fh = CVPixelBufferGetHeight(pb)
            if fw != plan.width || fh != plan.height {
                // Never end up with an empty take: after ~half a second, record what the camera sends.
                mismatchedFrames += 1
                if mismatchedFrames == 1 { NSLog("AYK rec: first frame %dx%d, planned %dx%d", fw, fh, plan.width, plan.height) }
                guard mismatchedFrames >= 15 else { return }
                let adopted = RecordingPlan(url: plan.url, width: fw, height: fh, fps: plan.fps, codec: plan.codec,
                                            mbps: plan.mbps, colour: plan.colour, audio: plan.audio)
                writer.cancelWriting()
                reset()
                do { try start(adopted, audioFormat: audioFormat) } catch { return }
                onSizeAdopted?(fw, fh)
                appendVideo(sample)
                return
            }
            writer.startSession(atSourceTime: pts)
            firstPTS = pts
            state = .recording
        case .recording:
            break
        default:
            return
        }
        if lastVideoPTS.isValid {
            let gap = CMTimeGetSeconds(CMTimeSubtract(pts, lastVideoPTS))
            if gap > 1.5 * CMTimeGetSeconds(frameDuration) {
                let missing = Int((gap / CMTimeGetSeconds(frameDuration)).rounded()) - 1
                onDroppedFrame?(videoTime(of: lastVideoPTS), "gap of \(missing) frame(s)")
            }
        }
        if videoInput.isReadyForMoreMediaData {
            if videoInput.append(sample) {
                framesWritten += 1
                lastVideoPTS = pts
            }
        } else {
            onDroppedFrame?(videoTime(of: pts), "encoder busy")
        }
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard state == .recording, let audioInput, audioInput.isReadyForMoreMediaData else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard firstPTS.isValid, CMTimeCompare(pts, firstPTS) >= 0 else { return }
        audioInput.append(sample)
    }

    func videoTime(of pts: CMTime) -> Double {
        guard firstPTS.isValid else { return 0 }
        return max(0, CMTimeGetSeconds(CMTimeSubtract(pts, firstPTS)))
    }

    var duration: Double {
        guard firstPTS.isValid, lastVideoPTS.isValid else { return 0 }
        return CMTimeGetSeconds(CMTimeSubtract(lastVideoPTS, firstPTS)) + CMTimeGetSeconds(frameDuration)
    }

    /// Finishes the file. `completion` gets the URL (or an error) on `queue`.
    func finish(on queue: DispatchQueue, completion: @escaping (Result<URL, Error>) -> Void) {
        guard let writer, let plan else { completion(.failure(RecorderError.setup("Not recording."))); return }
        if state == .waitingForFirstFrame {
            writer.cancelWriting()
            reset()
            completion(.failure(RecorderError.setup("No frames were recorded.")))
            return
        }
        state = .finishing
        if lastVideoPTS.isValid {
            writer.endSession(atSourceTime: CMTimeAdd(lastVideoPTS, frameDuration))
        }
        videoInput?.markAsFinished()
        audioInput?.markAsFinished()
        let url = plan.url
        writer.finishWriting {
            let error = writer.status == .failed ? writer.error : nil
            queue.async {
                self.reset()
                if let error { completion(.failure(error)) } else { completion(.success(url)) }
            }
        }
    }

    private func reset() {
        writer = nil
        videoInput = nil
        audioInput = nil
        plan = nil
        state = .idle
    }

    enum RecorderError: LocalizedError {
        case setup(String)
        var errorDescription: String? {
            switch self { case .setup(let m): return m }
        }
    }
}
