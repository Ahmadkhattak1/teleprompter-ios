import AVFoundation
import UIKit
import Observation

/// One button in the lens picker, e.g. "0.5", "1", "2", "4".
struct Lens: Identifiable, Equatable {
    let deviceID: String
    let zoom: CGFloat        // videoZoomFactor applied on that physical camera
    let label: String
    var id: String { "\(deviceID)@\(zoom)" }
}

/// Owns the capture session: picks the camera and format, records movies.
/// All session work happens on `sessionQueue`; UI state is only changed on the main thread.
@Observable
final class CameraController: NSObject {
    enum Access { case unknown, granted, denied }

    // UI state (main thread only)
    var access: Access = .unknown
    var side: CameraSide = .front
    var lenses: [Lens] = []
    var currentLensID: String?
    var zoomFactor: CGFloat = 1
    var isRecording = false
    var recordingStart: Date?
    var formatSummary = ""
    var errorMessage: String?
    /// Set when a take finishes; the view picks it up and shows the review screen.
    var finishedTake: URL?

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "teleprompter.camera.session")
    private let movieOutput = AVCaptureMovieFileOutput()
    @ObservationIgnored private var videoInput: AVCaptureDeviceInput?
    @ObservationIgnored private var audioInput: AVCaptureDeviceInput?
    @ObservationIgnored private var capture = CaptureSettings()
    @ObservationIgnored private var started = false

    // Preview / rotation (main thread)
    @ObservationIgnored private weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var rotationObservation: NSKeyValueObservation?
    @ObservationIgnored private var currentDevice: AVCaptureDevice?

    // MARK: - Lifecycle

    func start(side: CameraSide, capture: CaptureSettings) {
        guard !started else { resume(); return }
        started = true
        self.side = side
        Task {
            let videoOK = await Self.requestAccess(.video)
            _ = await Self.requestAccess(.audio)   // video still works without the mic
            await MainActor.run { self.access = videoOK ? .granted : .denied }
            guard videoOK else { return }
            self.sessionQueue.async {
                self.capture = capture
                self.configure(side: side, lensID: nil, zoom: nil)
                self.session.startRunning()
            }
        }
    }

    func resume() {
        sessionQueue.async {
            if self.started, !self.session.isRunning { self.session.startRunning() }
        }
    }

    private static func requestAccess(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }

    // MARK: - Public controls

    func switchSide() {
        guard !isRecording else { return }
        let newSide: CameraSide = side == .front ? .back : .front
        side = newSide
        sessionQueue.async { self.configure(side: newSide, lensID: nil, zoom: nil) }
    }

    func select(_ lens: Lens) {
        guard !isRecording || lens.deviceID == currentDevice?.uniqueID else { return }
        let s = side
        sessionQueue.async { self.configure(side: s, lensID: lens.deviceID, zoom: lens.zoom) }
    }

    func setZoom(_ factor: CGFloat) {
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            let z = min(max(factor, device.minAvailableVideoZoomFactor),
                        min(device.activeFormat.videoMaxZoomFactor, 15))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = z
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.zoomFactor = z }
            } catch {}
        }
    }

    func apply(_ newCapture: CaptureSettings) {
        guard !isRecording else { return }
        let s = side
        let lensID = currentDevice?.uniqueID
        let z = zoomFactor
        sessionQueue.async {
            let old = self.capture
            self.capture = newCapture
            guard self.started else { return }
            let needsReconfigure = old.resolution != newCapture.resolution
                || old.frameRate != newCapture.frameRate
                || old.hdr != newCapture.hdr
            if needsReconfigure {
                self.configure(side: s, lensID: lensID, zoom: z)
            } else {
                self.session.beginConfiguration()
                self.configureConnections()
                self.session.commitConfiguration()
                self.updatePreviewMirroring()
            }
        }
    }

    // MARK: - Recording

    func toggleRecording() {
        isRecording ? stopRecording() : startRecording()
    }

    func startRecording() {
        guard access == .granted, !isRecording else { return }
        isRecording = true
        recordingStart = Date()
        // Record "horizon level": a landscape phone gives a landscape video, portrait gives portrait.
        let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
        let url = TakeStore.newTakeURL()
        sessionQueue.async {
            guard !self.movieOutput.isRecording else { return }
            if let conn = self.movieOutput.connection(with: .video), conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        sessionQueue.async {
            if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
        }
    }

    // MARK: - Preview hookup (main thread)

    func attachPreview(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        updateRotationCoordinator()
        updatePreviewMirroring()
    }

    private func updateRotationCoordinator() {
        rotationObservation = nil
        rotationCoordinator = nil
        guard let device = currentDevice, let layer = previewLayer else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        rotationCoordinator = coordinator
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
                                                  options: [.initial, .new]) { [weak self] c, _ in
            let angle = c.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async {
                guard let conn = self?.previewLayer?.connection,
                      conn.isVideoRotationAngleSupported(angle) else { return }
                conn.videoRotationAngle = angle
            }
        }
    }

    private func updatePreviewMirroring() {
        let mirror = capture.mirrorFrontPreview
        DispatchQueue.main.async {
            guard let conn = self.previewLayer?.connection, conn.isVideoMirroringSupported else { return }
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = (self.side == .front) && mirror
        }
    }

    // MARK: - Session configuration (session queue)

    private func configure(side: CameraSide, lensID: String?, zoom: CGFloat?) {
        let available = Self.lensOptions(for: side)
        let devices = Self.physicalDevices(for: side)
        guard let device = devices.first(where: { $0.uniqueID == lensID })
                ?? devices.first(where: { $0.deviceType == .builtInWideAngleCamera })
                ?? devices.first else {
            DispatchQueue.main.async { self.errorMessage = "No camera found." }
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        session.automaticallyConfiguresCaptureDeviceForWideColor = false

        if audioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
            session.addInput(input)
            audioInput = input
        }

        if videoInput?.device != device {
            let old = videoInput
            if let old { session.removeInput(old) }
            if let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
                videoInput = input
            } else if let old, session.canAddInput(old) {
                session.addInput(old)
            }
        }

        if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }

        let summary = applyFormat(to: device, zoom: zoom ?? 1)
        configureConnections()
        session.commitConfiguration()

        let lensID = available.first(where: { $0.deviceID == device.uniqueID && $0.zoom == (zoom ?? 1) })?.id
            ?? available.first(where: { $0.deviceID == device.uniqueID })?.id
        DispatchQueue.main.async {
            self.side = side
            self.lenses = available
            self.currentLensID = lensID
            self.zoomFactor = zoom ?? 1
            self.formatSummary = summary
            self.currentDevice = device
            self.updateRotationCoordinator()
            self.updatePreviewMirroring()
        }
    }

    /// Picks the best format for the chosen resolution / frame rate and applies it.
    private func applyFormat(to device: AVCaptureDevice, zoom: CGFloat) -> String {
        let wantFPS = capture.frameRate.rawValue
        guard let best = Self.bestFormat(for: device, height: capture.resolution.height,
                                         fps: wantFPS, hdr: capture.hdr) else {
            return "Auto"
        }
        let format = best.0
        let fps = best.1
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            let wantsHDR = capture.hdr && format.supportedColorSpaces.contains(.HLG_BT2020)
            if wantsHDR {
                device.activeColorSpace = .HLG_BT2020
            } else if format.supportedColorSpaces.contains(.sRGB) {
                device.activeColorSpace = .sRGB
            }
            device.videoZoomFactor = min(max(zoom, device.minAvailableVideoZoomFactor), format.videoMaxZoomFactor)
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            device.unlockForConfiguration()
        } catch {
            return "Auto"
        }
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let res = dims.height >= 2160 ? "4K" : "\(dims.height)p"
        let hdr = (capture.hdr && device.activeColorSpace == .HLG_BT2020) ? " · HDR" : ""
        let codec = (capture.codec == .hevc || capture.hdr) ? "HEVC" : "H.264"
        return "\(res) · \(fps) · \(codec)\(hdr)"
    }

    static func bestFormat(for device: AVCaptureDevice, height: Int32, fps: Int, hdr: Bool)
        -> (AVCaptureDevice.Format, Int)? {
        let eightBit = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let tenBit = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

        func supports(_ f: AVCaptureDevice.Format, _ rate: Int) -> Bool {
            f.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(rate) + 0.01 && $0.maxFrameRate >= Double(rate) - 0.01
            }
        }
        func maxRate(_ f: AVCaptureDevice.Format) -> Double {
            f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        }

        let usable = device.formats.filter {
            let sub = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return sub == eightBit || sub == tenBit
        }
        let sixteenNine = usable.filter {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return Int(d.width) * 9 == Int(d.height) * 16
        }
        let pool = sixteenNine.isEmpty ? usable : sixteenNine

        // Lower score is better.
        func score(_ f: AVCaptureDevice.Format) -> Int {
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            var s = 0
            if hdr {
                if !(sub == tenBit && f.supportedColorSpaces.contains(.HLG_BT2020)) { s += 100 }
            } else if sub != eightBit {
                s += 100
            }
            if f.isVideoBinned { s += 10 }
            s += Int(maxRate(f)) / 30   // prefer formats not built for very high frame rates
            return s
        }

        func pick(height h: Int32?, rate: Int) -> AVCaptureDevice.Format? {
            pool.filter { f in
                let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                return (h == nil || d.height == h!) && supports(f, rate)
            }
            .min { score($0) < score($1) }
        }

        if let f = pick(height: height, rate: fps) { return (f, fps) }
        if let f = pick(height: height, rate: 30) { return (f, 30) }
        if let f = pick(height: 1080, rate: fps) { return (f, fps) }
        // Last resort: the largest format that does 30 fps.
        let largest = pool.filter { supports($0, 30) }.max {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).height
                < CMVideoFormatDescriptionGetDimensions($1.formatDescription).height
        }
        if let f = largest { return (f, 30) }
        return nil
    }

    private func configureConnections() {
        guard let conn = movieOutput.connection(with: .video) else { return }
        if conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = (videoInput?.device.position == .front) && capture.mirrorFrontRecording
        }
        if conn.isVideoStabilizationSupported {
            conn.preferredVideoStabilizationMode = capture.stabilization.mode
        }
        let codec: AVVideoCodecType = (capture.codec == .hevc || capture.hdr) ? .hevc : .h264
        if movieOutput.availableVideoCodecTypes.contains(codec) {
            movieOutput.setOutputSettings([AVVideoCodecKey: codec], for: conn)
        }
    }

    // MARK: - Devices

    static func physicalDevices(for side: CameraSide) -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = side == .back
            ? [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera]
            : [.builtInWideAngleCamera, .builtInTrueDepthCamera]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video,
                                                position: side == .back ? .back : .front).devices
    }

    /// Lens buttons: every physical rear camera, plus a 2x crop from the main 48MP camera.
    static func lensOptions(for side: CameraSide) -> [Lens] {
        let devices = physicalDevices(for: side)
        guard side == .back else {
            return devices.prefix(1).map { Lens(deviceID: $0.uniqueID, zoom: 1, label: "1") }
        }
        let wide = devices.first { $0.deviceType == .builtInWideAngleCamera }
        let wideFOV = Double(wide?.activeFormat.videoFieldOfView ?? 70)
        var result: [(Double, Lens)] = []
        for d in devices {
            switch d.deviceType {
            case .builtInUltraWideCamera:
                result.append((0.5, Lens(deviceID: d.uniqueID, zoom: 1, label: "0.5")))
            case .builtInWideAngleCamera:
                result.append((1, Lens(deviceID: d.uniqueID, zoom: 1, label: "1")))
                result.append((2, Lens(deviceID: d.uniqueID, zoom: 2, label: "2")))
            case .builtInTelephotoCamera:
                let teleFOV = Double(d.activeFormat.videoFieldOfView)
                let ratio = tan(wideFOV * .pi / 360) / tan(max(teleFOV, 1) * .pi / 360)
                let rounded = (ratio * 2).rounded() / 2
                let label = rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
                result.append((rounded, Lens(deviceID: d.uniqueID, zoom: 1, label: label)))
            default:
                break
            }
        }
        return result.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

// MARK: - Recording delegate

extension CameraController: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { self.recordingStart = Date() }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        var success = true
        if let error = error as NSError? {
            success = (error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) ?? false
        }
        let exists = FileManager.default.fileExists(atPath: outputFileURL.path)
        DispatchQueue.main.async {
            self.isRecording = false
            self.recordingStart = nil
            if success || exists {
                self.finishedTake = outputFileURL
            } else {
                self.errorMessage = error?.localizedDescription ?? "Recording failed."
            }
        }
    }
}
