import AVFoundation
import UIKit
import Observation
import CoreMotion

struct MicOption: Identifiable, Hashable {
    let id: String     // "builtin" or the port name
    let name: String
}

enum CameraWarning: String, CaseIterable, Identifiable {
    case droppedFrames, hot, lowStorage, lowBattery, lowLight, orientation, voiceIsolation
    var id: String { rawValue }
}

/// Owns the capture session. Session work runs on `sessionQueue`, frames and the file writer on
/// `dataQueue`, and UI state is only changed on the main thread.
@Observable
final class CameraController: NSObject {
    enum Access { case unknown, granted, denied }

    // MARK: UI state (main thread)
    var access: Access = .unknown
    var position: CameraPosition = .front
    var lensLabel = "1x"
    var lenses: [LensInfo] = []
    var isRecording = false
    var recordingStart: Date?
    var formatSummary = ""
    /// Settings this camera can't do, each naming the nearest option. Shown as a banner.
    var problems: [String] = []
    var errorMessage: String?
    var finishedTake: URL?

    var audioPeakDB: Float = -160
    /// Average mic level (dBFS) over the last moment; used for voice-paced scrolling.
    var audioAverageDB: Float = -160
    /// Counts mic readings (5 a second), so listeners update even when the level doesn't change.
    var audioTick = 0
    var micName = ""
    var mics: [MicOption] = []

    var isoReading: Float = 0
    var shutterReading: Double = 0
    var kelvinReading: Double = 0
    var lensPositionReading: Float = 0
    var isoRange: ClosedRange<Float> = 25...3200
    var shutterRange: ClosedRange<Double> = (1.0 / 8000)...(1.0 / 30)

    var warnings: Set<CameraWarning> = []
    var droppedFrames = 0
    var storageMinutesLeft: Int = 0
    var zebraImage: CGImage?
    /// Extra clockwise turn (degrees) to line the zebra mask up with the preview
    /// (the frames turn to the recording angle while recording, the preview doesn't).
    var zebraTurn: Double = 0
    var hdrActive = false
    /// Size of the frames the recording will have, e.g. 3840×2160.
    var frameSize = CGSize(width: 3840, height: 2160)

    // MARK: Capture objects
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "ayk.camera.session")
    private let dataQueue = DispatchQueue(label: "ayk.camera.data", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    @ObservationIgnored private var videoInput: AVCaptureDeviceInput?
    @ObservationIgnored private var audioInput: AVCaptureDeviceInput?
    @ObservationIgnored private var started = false
    /// Preset as applied, main-thread copy.
    @ObservationIgnored private var appliedPreset: Preset?
    /// Preset as applied, session-queue copy.
    @ObservationIgnored private var sessionPreset: Preset?
    @ObservationIgnored private var activeFormatFPS = 30
    @ObservationIgnored private var activeDims = (w: Int32(3840), h: Int32(2160))

    // Data queue only
    @ObservationIgnored private let recorder = MovieRecorder()
    @ObservationIgnored private var dataSidecar: Sidecar?
    @ObservationIgnored private var lastAudioFormat: CMFormatDescription?
    @ObservationIgnored private var zebraOn = false
    @ObservationIgnored private var zebraThreshold: Double = 95
    @ObservationIgnored private var zebraCounter = 0
    @ObservationIgnored private var originPublished = false

    // Shared, lock protected
    @ObservationIgnored private let clockLock = NSLock()
    @ObservationIgnored private var videoClockOrigin: Double?

    // Main thread
    @ObservationIgnored private(set) var sidecar: Sidecar?
    @ObservationIgnored private weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private var playbackObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var rotationObservation: NSKeyValueObservation?
    @ObservationIgnored private var currentDevice: AVCaptureDevice?
    @ObservationIgnored private var monitorTimer: Timer?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?

    // MARK: - Lifecycle

    func start(with preset: Preset) {
        guard !started else { resume(); return }
        started = true
        appliedPreset = preset
        UIDevice.current.isBatteryMonitoringEnabled = true
        Task {
            let videoOK = await Self.requestAccess(.video)
            _ = await Self.requestAccess(.audio)
            await MainActor.run {
                self.access = videoOK ? .granted : .denied
                if videoOK {
                    if self.motion.isDeviceMotionAvailable, !self.motion.isDeviceMotionActive {
                        self.motion.deviceMotionUpdateInterval = 0.2
                        self.motion.startDeviceMotionUpdates()
                    }
                    self.startMonitoring()
                }
            }
            guard videoOK else { return }
            self.sessionQueue.async {
                self.configureAudioSession(preset.audio)
                self.configureSession(preset)
                self.session.startRunning()
            }
        }
        playbackObservers = [
            NotificationCenter.default.addObserver(forName: AVCaptureSession.didStartRunningNotification, object: session, queue: .main) { [weak self] _ in
                self?.applyPreviewAngle()
                self?.updatePreviewMirroring()
            },
            NotificationCenter.default.addObserver(forName: .playbackWillStart, object: nil, queue: .main) { [weak self] _ in
                self?.pauseForPlayback()
            },
            NotificationCenter.default.addObserver(forName: .playbackDidEnd, object: nil, queue: .main) { [weak self] _ in
                self?.resumeAfterPlayback()
            },
        ]
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshMics()
        }
    }

    func resume() {
        guard !reviewing else { return }
        sessionQueue.async {
            if self.started, !self.session.isRunning { self.session.startRunning() }
        }
    }

    @ObservationIgnored private var reviewing = false

    /// Playing a take: stop the camera (cooler, and frees the audio) and play through the main speaker.
    func pauseForPlayback() {
        guard !isRecording, !reviewing else { return }
        reviewing = true
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
            let s = AVAudioSession.sharedInstance()
            try? s.setCategory(.playback, mode: .moviePlayback)
            try? s.setActive(true)
        }
    }

    /// Back to the camera after playback.
    func resumeAfterPlayback() {
        guard reviewing else { return }
        reviewing = false
        let audio = appliedPreset?.audio ?? AudioConfig()
        sessionQueue.async {
            self.configureAudioSession(audio)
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

    // MARK: - Applying settings

    /// Call whenever the active preset changes. Format, camera and audio settings are
    /// ignored while recording (the UI locks them); image controls apply live and are logged.
    func apply(_ p: Preset) {
        guard started else { appliedPreset = p; return }
        let old = appliedPreset
        appliedPreset = p

        let cameraChanged = old?.camera.position != p.camera.position || old?.camera.lens != p.camera.lens
            || old?.format != p.format
        let audioChanged = old?.audio != p.audio
        let imageChanged = old?.exposure != p.exposure || old?.whiteBalance != p.whiteBalance || old?.focus != p.focus

        if old?.camera.mirrorPreview != p.camera.mirrorPreview || old?.format.orientation != p.format.orientation {
            updatePreviewMirroring()
            applyPreviewAngle()
        }
        dataQueue.async {
            self.zebraOn = p.aids.zebras
            self.zebraThreshold = p.aids.zebraThreshold
        }
        if !p.aids.zebras { zebraImage = nil }
        if old?.aids.zebras != p.aids.zebras { updateFrameDelivery() }

        if isRecording {
            // Switching camera or lens mid-take: the file keeps going (a short gap is logged).
            if old?.camera.position != p.camera.position || old?.camera.lens != p.camera.lens {
                sidecar?.control("camera", ["position": p.camera.position.rawValue, "lens": p.camera.lens])
                let angle = recordingAngle(for: p.format.orientation)
                sessionQueue.async {
                    self.configureSession(p)
                    if let conn = self.videoOutput.connection(with: .video) {
                        conn.isEnabled = true
                        if conn.isVideoRotationAngleSupported(angle) { conn.videoRotationAngle = angle }
                    }
                }
                return
            }
            if imageChanged {
                logImageControls(p, old: old)
                sessionQueue.async {
                    self.sessionPreset = p
                    self.applyImageControls(p, ramp: true)
                }
            }
            return
        }
        sessionQueue.async {
            if audioChanged { self.configureAudioSession(p.audio) }
            if cameraChanged {
                self.configureSession(p)
            } else {
                self.sessionPreset = p
                if imageChanged { self.applyImageControls(p, ramp: true) }
            }
        }
    }

    // MARK: - Session configuration (session queue)

    private func configureSession(_ p: Preset) {
        sessionPreset = p
        let caps = CameraCapabilities.query(position: p.camera.position)
        var problems = caps.problems(for: p)
        guard let device = caps.device(forLens: p.camera.lens) else {
            DispatchQueue.main.async { self.problems = problems; self.errorMessage = "No camera found." }
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        session.automaticallyConfiguresApplicationAudioSession = false
        session.automaticallyConfiguresCaptureDeviceForWideColor = false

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
        if audioInput == nil { addAudioInput() }

        if !session.outputs.contains(videoOutput), session.canAddOutput(videoOutput) {
            videoOutput.alwaysDiscardsLateVideoFrames = false
            videoOutput.setSampleBufferDelegate(self, queue: dataQueue)
            session.addOutput(videoOutput)
        }
        if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
            audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
            session.addOutput(audioOutput)
        }

        var summary = "No format"
        var hdr = false
        if let n = CameraCapabilities.nearest(for: device, p.format) {
            let format = n.3
            let fps = n.1.rawValue
            do {
                try device.lockForConfiguration()
                device.activeFormat = format
                // Constant frame rate: min = max frame duration.
                let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
                if n.2 == .hdr, format.supportedColorSpaces.contains(.HLG_BT2020) {
                    device.activeColorSpace = .HLG_BT2020
                    hdr = true
                } else if format.supportedColorSpaces.contains(.sRGB) {
                    device.activeColorSpace = .sRGB
                }
                device.videoZoomFactor = 1   // no digital zoom
                device.unlockForConfiguration()
            } catch {
                problems.append("Couldn't set the camera format.")
            }
            activeFormatFPS = fps
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            activeDims = (d.width, d.height)
            let pixel = hdr ? CameraCapabilities.tenBit : CameraCapabilities.eightBit
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixel]

            var actual = p.format
            actual.resolution = n.0
            actual.fps = n.1
            actual.colour = hdr ? .hdr : .sdr
            let orient = n.0.is43 ? (p.format.orientation == .landscape ? "4:3" : "3:4")
                                  : (p.format.orientation == .landscape ? "16:9" : "9:16")
            summary = "\(n.0.shortLabel) · \(fps)p · \(orient) · \(hdr ? "HDR" : "SDR") · \(Int(actual.mbps)) Mbps"
        }

        if let conn = videoOutput.connection(with: .video) {
            if conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = false   // recordings are never mirrored
            }
            if conn.isVideoStabilizationSupported {
                let want: AVCaptureVideoStabilizationMode
                switch p.format.stabilization {
                case .off: want = .off
                case .standard: want = .standard
                case .cinematic: want = .cinematic
                }
                conn.preferredVideoStabilizationMode = device.activeFormat.isVideoStabilizationModeSupported(want) ? want : .off
            }
        }
        session.commitConfiguration()
        Self.logDynamicAspect(device)
        videoOutput.connection(with: .video)?.isEnabled = p.aids.zebras || recorder.state != .idle

        applyImageControls(p, ramp: false)

        let lensLabel = caps.lenses.first { $0.deviceID == device.uniqueID }?.label ?? "1x"
        let isoRange = device.activeFormat.minISO...max(device.activeFormat.maxISO, device.activeFormat.minISO + 1)
        let maxShutter = min(CMTimeGetSeconds(device.activeFormat.maxExposureDuration), 1.0 / Double(activeFormatFPS))
        let minShutter = CMTimeGetSeconds(device.activeFormat.minExposureDuration)
        let dims = activeDims
        DispatchQueue.main.async {
            self.position = p.camera.position
            self.lenses = caps.lenses
            self.lensLabel = lensLabel
            self.formatSummary = summary
            self.hdrActive = hdr
            self.problems = problems
            self.isoRange = isoRange
            self.shutterRange = minShutter...max(maxShutter, minShutter)
            self.frameSize = p.format.orientation == .landscape
                ? CGSize(width: Int(dims.w), height: Int(dims.h))
                : CGSize(width: Int(dims.h), height: Int(dims.w))
            self.currentDevice = device
            self.updateRotationCoordinator()
            self.applyPreviewAngle()
            self.updatePreviewMirroring()
        }
    }

    private func addAudioInput() {
        if let old = audioInput { session.removeInput(old); audioInput = nil }
        if let mic = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
            session.addInput(input)
            audioInput = input
        }
    }

    // MARK: - Audio (session queue)

    /// Mic issues, shown in Settings › Audio (not on the recording screen).
    var audioProblems: [String] = []

    private func configureAudioSession(_ a: AudioConfig) {
        let s = AVAudioSession.sharedInstance()
        // Measurement mode turns off the system's noise suppression and auto gain.
        let mode: AVAudioSession.Mode = (a.processing || a.gain == .auto) ? .videoRecording : .measurement
        do {
            try s.setCategory(.playAndRecord, mode: mode, options: [.defaultToSpeaker])
            try s.setPreferredSampleRate(Double(a.sampleRate))
            try s.setActive(true)
        } catch {
            DispatchQueue.main.async { self.errorMessage = "Audio setup failed: \(error.localizedDescription)" }
        }
        var issues: [String] = []
        let inputs = Self.usableInputs(s)
        let chosen: AVAudioSessionPortDescription?
        if a.input == "builtin" {
            chosen = inputs.first { $0.portType == .builtInMic }
        } else if let match = inputs.first(where: { $0.portName == a.input }) {
            chosen = match
        } else {
            chosen = inputs.first { $0.portType == .builtInMic }
            issues.append("Mic \"\(a.input)\" isn't connected. Using the iPhone microphone.")
        }
        if let chosen { try? s.setPreferredInput(chosen) }
        if a.gain == .manual {
            if s.isInputGainSettable {
                try? s.setInputGain(Float(min(max((a.gainDb + 20) / 40, 0), 1)))
            } else {
                issues.append("This mic doesn't allow manual gain.")
            }
        }
        DispatchQueue.main.async { self.audioProblems = issues }
        // Re-add the mic so capture follows the new route.
        session.beginConfiguration()
        addAudioInput()
        session.commitConfiguration()
        DispatchQueue.main.async { self.refreshMics() }
    }

    private static func usableInputs(_ s: AVAudioSession) -> [AVAudioSessionPortDescription] {
        // Bluetooth adds delay and lowers quality, so it's left out on purpose.
        (s.availableInputs ?? []).filter { ![.bluetoothHFP, .bluetoothLE, .bluetoothA2DP].contains($0.portType) }
    }

    private func refreshMics() {
        let s = AVAudioSession.sharedInstance()
        mics = Self.usableInputs(s).map { port in
            port.portType == .builtInMic ? MicOption(id: "builtin", name: "iPhone microphone") : MicOption(id: port.portName, name: port.portName)
        }
        if let current = s.currentRoute.inputs.first {
            micName = current.portType == .builtInMic ? "iPhone microphone" : current.portName
        } else {
            micName = "No microphone"
        }
    }

    /// Opens the system menu where Voice Isolation can be turned off.
    func showMicModes() {
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
    }

    // MARK: - Image controls (session queue)

    private func applyImageControls(_ p: Preset, ramp: Bool) {
        guard let device = videoInput?.device else { return }
        let frame = 1.0 / Double(activeFormatFPS)
        do { try device.lockForConfiguration() } catch { return }

        // Face-driven metering is built into iOS.
        device.automaticallyAdjustsFaceDrivenAutoExposureEnabled = false
        device.isFaceDrivenAutoExposureEnabled = p.exposure.faceMetering
        device.automaticallyAdjustsFaceDrivenAutoFocusEnabled = false
        device.isFaceDrivenAutoFocusEnabled = p.focus.faceTracking

        // Exposure
        switch p.exposure.mode {
        case .auto:
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        case .lock:
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
        case .manual:
            break
        }
        // White balance
        switch p.whiteBalance.mode {
        case .auto:
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        case .lock:
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
        default:
            break
        }
        // Focus
        switch p.focus.mode {
        case .auto:
            if device.isFocusModeSupported(.continuousAutoFocus) {
                if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                device.focusMode = .continuousAutoFocus
            }
        case .lock:
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
        case .manual:
            break
        }
        device.unlockForConfiguration()

        // Values that can ramp smoothly (~0.3 s) so changes during a take never jump.
        let minBias = device.minExposureTargetBias, maxBias = device.maxExposureTargetBias
        let targetBias = Float(min(max(p.exposure.bias, Double(minBias)), Double(maxBias)))
        if p.exposure.mode == .auto {
            rampValues(from: [device.exposureTargetBias], to: [targetBias], ramp: ramp) { d, v in
                d.setExposureTargetBias(v[0], completionHandler: nil)
            }
        }
        if p.exposure.mode == .manual, device.isExposureModeSupported(.custom) {
            let fmt = device.activeFormat
            let iso = Float(min(max(p.exposure.iso, Double(fmt.minISO)), Double(fmt.maxISO)))
            let maxDur = min(CMTimeGetSeconds(fmt.maxExposureDuration), frame)   // never longer than a frame
            let shutter = min(max(p.exposure.shutterSeconds ?? frame / 2, CMTimeGetSeconds(fmt.minExposureDuration)), maxDur)
            let fromISO = device.iso
            let fromDur = Float(CMTimeGetSeconds(device.exposureDuration))
            rampValues(from: [fromISO, fromDur], to: [iso, Float(shutter)], ramp: ramp) { d, v in
                d.setExposureModeCustom(duration: CMTime(seconds: Double(v[1]), preferredTimescale: 1_000_000),
                                        iso: v[0], completionHandler: nil)
            }
        }
        if let kelvin = p.whiteBalance.mode.presetKelvin ?? (p.whiteBalance.mode == .kelvin ? p.whiteBalance.kelvin : nil),
           device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
            let fromK = Self.currentKelvin(device)
            rampValues(from: [fromK], to: [Float(kelvin)], ramp: ramp) { d, v in
                d.setWhiteBalanceModeLocked(with: Self.gains(kelvin: v[0], device: d), completionHandler: nil)
            }
        }
        if p.focus.mode == .manual, device.isLockingFocusWithCustomLensPositionSupported {
            rampValues(from: [device.lensPosition], to: [Float(p.focus.position)], ramp: ramp) { d, v in
                d.setFocusModeLocked(lensPosition: min(max(v[0], 0), 1), completionHandler: nil)
            }
        }
    }

    private func rampValues(from: [Float], to: [Float], ramp: Bool, apply: @escaping (AVCaptureDevice, [Float]) -> Void) {
        let steps = ramp ? 9 : 1
        for i in 1...steps {
            let t = Float(i) / Float(steps)
            let values = zip(from, to).map { $0 + ($1 - $0) * t }
            sessionQueue.asyncAfter(deadline: .now() + 0.3 * Double(i - 1) / Double(max(steps - 1, 1))) {
                guard let d = self.videoInput?.device, (try? d.lockForConfiguration()) != nil else { return }
                apply(d, values)
                d.unlockForConfiguration()
            }
        }
    }

    /// The device's current white balance in kelvin. The gains it reports can briefly fall outside
    /// 1...maxWhiteBalanceGain (e.g. while the app is interrupted by a screenshot), and
    /// temperatureAndTintValues(for:) throws an Objective-C exception for those, so clamp first.
    private static func currentKelvin(_ device: AVCaptureDevice) -> Float {
        var g = device.deviceWhiteBalanceGains
        let maxG = device.maxWhiteBalanceGain
        g.redGain = min(max(g.redGain, 1), maxG)
        g.greenGain = min(max(g.greenGain, 1), maxG)
        g.blueGain = min(max(g.blueGain, 1), maxG)
        return device.temperatureAndTintValues(for: g).temperature
    }

    private static func gains(kelvin: Float, device: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceGains {
        var g = device.deviceWhiteBalanceGains(for: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: 0))
        let maxG = device.maxWhiteBalanceGain
        g.redGain = min(max(g.redGain, 1), maxG)
        g.greenGain = min(max(g.greenGain, 1), maxG)
        g.blueGain = min(max(g.blueGain, 1), maxG)
        return g
    }

    /// Tap to focus (and meter) at a point in the preview.
    func focus(atLayerPoint point: CGPoint) {
        guard let layer = previewLayer else { return }
        let devicePoint = layer.captureDevicePointConverted(fromLayerPoint: point)
        sessionQueue.async {
            guard let d = self.videoInput?.device, (try? d.lockForConfiguration()) != nil else { return }
            // Like the Camera app: focus and expose where you tapped. Face tracking would
            // override the tap, so it pauses until the focus / exposure mode is changed again.
            if d.isFocusPointOfInterestSupported, self.sessionPreset?.focus.mode != .manual {
                d.automaticallyAdjustsFaceDrivenAutoFocusEnabled = false
                d.isFaceDrivenAutoFocusEnabled = false
                d.focusPointOfInterest = devicePoint
                if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                else if d.isFocusModeSupported(.autoFocus) { d.focusMode = .autoFocus }
            }
            if d.isExposurePointOfInterestSupported, self.sessionPreset?.exposure.mode != .manual {
                d.automaticallyAdjustsFaceDrivenAutoExposureEnabled = false
                d.isFaceDrivenAutoExposureEnabled = false
                d.exposurePointOfInterest = devicePoint
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            }
            d.unlockForConfiguration()
        }
        sidecar?.control("tapFocus", ["x": Double(devicePoint.x), "y": Double(devicePoint.y)])
    }

    private func logImageControls(_ p: Preset, old: Preset?) {
        guard let sidecar else { return }
        if old?.exposure != p.exposure {
            sidecar.control("exposure", ["mode": p.exposure.mode.rawValue, "bias": p.exposure.bias,
                                         "iso": p.exposure.mode == .manual ? p.exposure.iso : Double(isoReading),
                                         "shutter": p.exposure.mode == .manual ? p.exposure.shutter : Self.shutterString(shutterReading)])
        }
        if old?.whiteBalance != p.whiteBalance {
            sidecar.control("whiteBalance", ["mode": p.whiteBalance.mode.rawValue,
                                             "kelvin": p.whiteBalance.mode.presetKelvin ?? (p.whiteBalance.mode == .kelvin ? p.whiteBalance.kelvin : kelvinReading.rounded())])
        }
        if old?.focus != p.focus {
            sidecar.control("focus", ["mode": p.focus.mode.rawValue,
                                      "position": p.focus.mode == .manual ? p.focus.position : Double(lensPositionReading)])
        }
    }

    static func shutterString(_ seconds: Double) -> String {
        guard seconds > 0 else { return "–" }
        return seconds >= 0.5 ? String(format: "%.1fs", seconds) : "1/\(Int((1 / seconds).rounded()))"
    }

    // MARK: - Recording (main thread entry points)

    func startRecording(takeName: String, scriptName: String, scriptText: String) {
        guard access == .granted, !isRecording, let p = appliedPreset else { return }
        isRecording = true
        recordingStart = nil
        droppedFrames = 0
        let angle = recordingAngle(for: p.format.orientation)
        let url = TakeStore.newTakeURL(name: takeName)
        let side = Sidecar(preset: p, scriptName: scriptName, scriptText: scriptText,
                           lens: lensLabel, position: p.camera.position.rawValue)
        side.clock = { [weak self] in self?.currentVideoTime() ?? 0 }
        sidecar = side
        side.control("initial", [
            "exposure": ["mode": p.exposure.mode.rawValue, "bias": p.exposure.bias, "iso": Double(isoReading),
                         "shutter": Self.shutterString(shutterReading)] as [String: Any],
            "whiteBalance": ["mode": p.whiteBalance.mode.rawValue, "kelvin": kelvinReading.rounded()] as [String: Any],
            "focus": ["mode": p.focus.mode.rawValue, "position": Double(lensPositionReading)] as [String: Any],
        ], time: 0)
        clockLock.lock(); videoClockOrigin = nil; clockLock.unlock()

        sessionQueue.async {
            if let conn = self.videoOutput.connection(with: .video) {
                conn.isEnabled = true
                if conn.isVideoRotationAngleSupported(angle) { conn.videoRotationAngle = angle }
            }
            let landscape = p.format.orientation == .landscape
            let w = Int(landscape ? self.activeDims.w : self.activeDims.h)
            let h = Int(landscape ? self.activeDims.h : self.activeDims.w)
            var actual = p.format
            actual.fps = FrameRate(rawValue: self.activeFormatFPS) ?? p.format.fps
            if self.activeDims.h < 2160 { actual.resolution = .hd1080 }
            if let conn = self.videoOutput.connection(with: .video) {
                NSLog("AYK rec: plan %dx%d angle %.0f supported %d applied %.0f enabled %d dims %dx%d",
                      w, h, Double(angle), conn.isVideoRotationAngleSupported(angle) ? 1 : 0,
                      Double(conn.videoRotationAngle), conn.isEnabled ? 1 : 0, Int(self.activeDims.w), Int(self.activeDims.h))
            } else {
                NSLog("AYK rec: no video data connection")
            }
            let plan = RecordingPlan(url: url, width: w, height: h, fps: self.activeFormatFPS, codec: p.format.codec,
                                     mbps: actual.mbps, colour: self.hdrActive ? .hdr : .sdr, audio: p.audio)
            self.dataQueue.async {
                do {
                    self.originPublished = false
                    self.recorder.onSizeAdopted = { [weak self] w, h in
                        NSLog("AYK rec: adopted frame size %dx%d (planned %dx%d)", w, h, plan.width, plan.height)
                        self?.dataSidecar?.warning("frameSize", "camera sent \(w)x\(h) instead of \(plan.width)x\(plan.height); recorded as sent", time: 0)
                    }
                    self.recorder.onDroppedFrame = { [weak self] t, reason in
                        self?.dataSidecar?.warning("droppedFrame", reason, time: t)
                        DispatchQueue.main.async { self?.droppedFrames += 1 }
                    }
                    try self.recorder.start(plan, audioFormat: self.lastAudioFormat)
                    self.dataSidecar = side
                } catch {
                    DispatchQueue.main.async {
                        self.isRecording = false
                        self.sidecar = nil
                        self.errorMessage = "Couldn't start recording: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    func stopRecording() {
        guard isRecording, let p = appliedPreset else { return }
        let codec = p.format.codec.label + (hdrActive ? " HDR" : "")
        let mic = micName
        dataQueue.async {
            let duration = self.recorder.duration
            let frames = self.recorder.framesWritten
            let written = self.recorder.writtenSize
            let side = self.dataSidecar
            self.recorder.finish(on: self.dataQueue) { result in
                self.dataSidecar = nil
                switch result {
                case .success(let url):
                    if p.files.sidecar {
                        side?.write(videoURL: url, duration: duration, frames: frames, codec: codec,
                                    width: written.0, height: written.1,
                                    fps: self.activeFormatFPS, requestedMbps: self.requestedMbps(p), audio: p.audio, mic: mic)
                    }
                    DispatchQueue.main.async {
                        self.isRecording = false
                        self.recordingStart = nil
                        self.sidecar = nil
                        self.finishedTake = url
                        self.resetDataRotation()
                        self.updateFrameDelivery()
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.isRecording = false
                        self.recordingStart = nil
                        self.sidecar = nil
                        self.errorMessage = "Recording failed: \(error.localizedDescription)"
                        self.resetDataRotation()
                        self.updateFrameDelivery()
                    }
                }
            }
        }
    }

    private func frameSizeForSidecar(_ p: Preset) -> CGSize {
        p.format.orientation == .landscape
            ? CGSize(width: Int(activeDims.w), height: Int(activeDims.h))
            : CGSize(width: Int(activeDims.h), height: Int(activeDims.w))
    }

    private func requestedMbps(_ p: Preset) -> Double {
        var f = p.format
        f.fps = FrameRate(rawValue: activeFormatFPS) ?? f.fps
        if activeDims.h < 2160 { f.resolution = .hd1080 }
        return f.mbps
    }

    /// Full-size frames are only sent to the app while recording or showing zebras.
    /// The preview doesn't need them, and skipping them saves a lot of power and heat.
    private func updateFrameDelivery() {
        let needed = isRecording || (appliedPreset?.aids.zebras ?? false)
        sessionQueue.async {
            self.videoOutput.connection(with: .video)?.isEnabled = needed
        }
    }

    /// Seconds on the video clock (first frame = 0).
    func currentVideoTime() -> Double {
        clockLock.lock()
        let origin = videoClockOrigin
        clockLock.unlock()
        guard let origin else { return 0 }
        let clock = session.synchronizationClock ?? CMClockGetHostTimeClock()
        return max(0, CMTimeGetSeconds(CMClockGetTime(clock)) - origin)
    }

    /// The fixed orientations, never guessed from how the phone is held at the moment:
    /// vertical = phone upright; horizontal = camera on your left (charging port on your right).
    /// Cameras differ in how their sensor is mounted (the iPhone 17 front camera is turned compared
    /// with older ones), so the "upright" angle is learned per camera (see calibrateUpright).
    /// Measured from takes on iPhone 17 Pro Max: front upright 0° (vertical take upright), and 270° made horizontal upside down, so horizontal (camera left) is 90°.
    /// The front camera faces you, so it turns the opposite way to the back camera.
    private func recordingAngle(for orientation: RecordOrientation) -> CGFloat {
        let up = uprightAngle(for: position)
        guard orientation == .landscape else { return up }
        return Self.norm(position == .front ? up + 90 : up - 90)
    }

    /// The app's screen is always portrait, so the preview uses the upright angle. A mirrored front
    /// preview stays upright however the phone is turned; an unmirrored one would show upside down
    /// when held horizontally, so it gets a half turn then.
    var previewAngle: CGFloat {
        let up = uprightAngle(for: position)
        let mirrored = appliedPreset?.camera.mirrorPreview ?? true
        if position == .front, !mirrored, appliedPreset?.format.orientation == .landscape {
            return Self.norm(up + 180)
        }
        return up
    }

    /// Diagnostics: which formats of this camera can change aspect ratio (iOS 26 square sensors).
    static func logDynamicAspect(_ device: AVCaptureDevice) {
        guard #available(iOS 26.0, *) else { NSLog("AYK aspect: iOS < 26"); return }
        let active = device.activeFormat
        let ad = CMVideoFormatDescriptionGetDimensions(active.formatDescription)
        NSLog("AYK aspect: device %@ active %dx%d current %@ dynamicDims %dx%d centerStage %d",
              device.localizedName, ad.width, ad.height, device.dynamicAspectRatio?.rawValue ?? "nil",
              device.dynamicDimensions.width, device.dynamicDimensions.height, active.isCenterStageSupported ? 1 : 0)
        var seen = Set<String>()
        for f in device.formats {
            let d0 = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let fps0 = f.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
            let line = String(format: "%dx%d %.0ffps fov %.1f centerStage %d binned %d", d0.width, d0.height, fps0,
                              f.videoFieldOfView, f.isCenterStageSupported ? 1 : 0, f.isVideoBinned ? 1 : 0)
            if seen.insert(line).inserted { NSLog("AYK fmt: %@", line) }
            let ratios = f.supportedDynamicAspectRatios
            guard !ratios.isEmpty else { continue }
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let fps = f.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
            let fov = ratios.map { "\($0.rawValue)=\(String(format: "%.1f", f.videoFieldOfView(for: $0, geometricDistortionCorrected: false)))" }
            NSLog("AYK aspect: format %dx%d %.0ffps hdr %d ratios %@", d.width, d.height, fps,
                  f.supportedColorSpaces.contains(.HLG_BT2020) ? 1 : 0, fov.joined(separator: " "))
        }
    }

    static func norm(_ a: CGFloat) -> CGFloat {
        var x = a.truncatingRemainder(dividingBy: 360)
        if x < 0 { x += 360 }
        return x
    }

    /// Rotation that shows this camera's picture upright when the phone is held upright.
    /// Back cameras are 90°; learned and remembered per camera side.
    private func uprightAngle(for side: CameraPosition) -> CGFloat {
        if let v = UserDefaults.standard.object(forKey: "uprightAngle.\(side.rawValue)") as? Double { return CGFloat(v) }
        // Until learned: the square front sensor of iPhone 17 models (iPhone18,x and later) is turned.
        if side == .front, Self.modelMajor >= 18 { return 0 }
        return 90
    }

    /// "iPhone18,2" -> 18.
    static let modelMajor: Int = {
        var info = utsname()
        uname(&info)
        let id = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let digits = id.drop { !$0.isNumber }.prefix { $0.isNumber }
        return Int(digits) ?? 0
    }()

    @ObservationIgnored private let motion = CMMotionManager()

    /// Learns the upright angle from Apple's rotation coordinator (correct for the way the phone is
    /// held right now), but only while the phone is clearly standing upright.
    private func calibrateUpright() {
        guard let c = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture,
              let g = motion.deviceMotion?.gravity, abs(g.z) < 0.6, g.y < -0.8 else { return }
        let up = Self.norm(c)
        let side = position
        guard up != uprightAngle(for: side) else { return }
        UserDefaults.standard.set(Double(up), forKey: "uprightAngle.\(side.rawValue)")
        NSLog("AYK rot: learned upright angle %.0f for %@ camera", Double(up), side.rawValue)
        applyPreviewAngle()
        if !isRecording { resetDataRotation() }
    }

    private func resetDataRotation() {
        let angle = previewAngle
        sessionQueue.async {
            if let conn = self.videoOutput.connection(with: .video), conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
        }
    }

    // MARK: - Preview hookup (main thread)

    /// Sets the live picture to the app's fixed portrait angle. Called whenever the preview's
    /// connection may have been (re)created: attach, camera switch, session start.
    func applyPreviewAngle() {
        let angle = previewAngle
        if let conn = previewLayer?.connection, conn.isVideoRotationAngleSupported(angle), conn.videoRotationAngle != angle {
            conn.videoRotationAngle = angle
        }
    }

    func attachPreview(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        applyPreviewAngle()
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
            _ = c
            DispatchQueue.main.async {
                guard let self else { return }
                let angle = self.previewAngle
                self.calibrateUpright()
                if let conn = self.previewLayer?.connection, conn.isVideoRotationAngleSupported(angle) {
                    conn.videoRotationAngle = angle
                }
                // Frames used for zebras follow the preview while not recording.
                if !self.isRecording { self.resetDataRotation() }
            }
        }
    }

    private func updatePreviewMirroring() {
        let mirror = appliedPreset?.camera.mirrorPreview ?? true
        let front = position == .front
        guard let conn = previewLayer?.connection, conn.isVideoMirroringSupported else { return }
        conn.automaticallyAdjustsVideoMirroring = false
        // Mirroring is drawn by the screen (RecorderView.previewFlip) so it follows how the phone is held.
        _ = front; _ = mirror
        conn.isVideoMirrored = false
    }

    var previewIsMirrored: Bool { position == .front && (appliedPreset?.camera.mirrorPreview ?? true) }

    // MARK: - Monitoring (main thread)

    private func startMonitoring() {
        monitorTimer?.invalidate()
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.monitorTick()
        }
    }

    private func monitorTick() {
        calibrateUpright()
        // Audio peak (dBFS), held briefly by the system.
        let levels = audioOutput.connections.first?.audioChannels.map(\.peakHoldLevel) ?? []
        audioPeakDB = levels.max() ?? -160
        audioAverageDB = audioOutput.connections.first?.audioChannels.map(\.averagePowerLevel).max() ?? -160
        audioTick &+= 1

        if let d = currentDevice {
            isoReading = d.iso
            shutterReading = CMTimeGetSeconds(d.exposureDuration)
            kelvinReading = Double(Self.currentKelvin(d))
            lensPositionReading = d.lensPosition
        }

        var w: Set<CameraWarning> = []
        if droppedFrames > 0 && isRecording { w.insert(.droppedFrames) }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical { w.insert(.hot) }
        let battery = UIDevice.current.batteryLevel
        if battery >= 0 && battery < 0.15 && UIDevice.current.batteryState != .charging { w.insert(.lowBattery) }
        if let p = appliedPreset {
            let perMinute = Self.bytesPerMinute(p)
            storageMinutesLeft = perMinute > 0 ? Int(Double(TakeStore.freeBytes) / perMinute) : 0
            if storageMinutesLeft < 10 { w.insert(.lowStorage) }
            if p.exposure.mode == .auto, let d = currentDevice, d.iso >= d.activeFormat.maxISO * 0.9 { w.insert(.lowLight) }
            if let horizon = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture {
                let landscapeHeld = horizon == 0 || horizon == 180
                if landscapeHeld != (p.format.orientation == .landscape) { w.insert(.orientation) }
            }
        }
        if AVCaptureDevice.activeMicrophoneMode == .voiceIsolation { w.insert(.voiceIsolation) }

        if isRecording, let sidecar {
            for added in w.subtracting(warnings) where added != .droppedFrames {
                sidecar.warning(added.rawValue, Self.warningText(added, minutes: storageMinutesLeft))
            }
        }
        if w != warnings { warnings = w }
    }

    static func warningText(_ w: CameraWarning, minutes: Int) -> String {
        switch w {
        case .droppedFrames: return "Frames dropped"
        case .hot: return "Phone is getting hot"
        case .lowStorage: return "\(minutes) min of storage left"
        case .lowBattery: return "Battery under 15%"
        case .lowLight: return "Low light: ISO raised to keep the frame rate"
        case .orientation: return "Phone is held differently from the preset's orientation"
        case .voiceIsolation: return "Voice Isolation is on"
        }
    }

    /// Video + audio bytes per minute for a preset.
    static func bytesPerMinute(_ p: Preset) -> Double {
        let audioMbps: Double = p.audio.format == .pcm
            ? Double(p.audio.sampleRate * p.audio.bitDepth * 2) / 1_000_000
            : Double(p.audio.aacKbps) / 1000
        return (p.format.mbps + audioMbps) * 1_000_000 / 8 * 60
    }

    // MARK: - Zebras (data queue)

    private func makeZebra(from sample: CMSampleBuffer) {
        guard let pb = CMSampleBufferGetImageBuffer(sample) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        let width = CVPixelBufferGetWidthOfPlane(pb, 0)
        let height = CVPixelBufferGetHeightOfPlane(pb, 0)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let tenBit = CVPixelBufferGetPixelFormatType(pb) == CameraCapabilities.tenBit
        let step = 8
        let mw = width / step, mh = height / step
        guard mw > 0, mh > 0 else { return }
        // Video-range luma: 16…235 (8-bit) or 64…940 (10-bit).
        let t = zebraThreshold / 100
        let limit8 = UInt8(min(255, 16 + 219 * t))
        let limit10 = UInt16(min(1023, 64 + 876 * t))
        var rgba = [UInt8](repeating: 0, count: mw * mh * 4)
        var any = false
        for my in 0..<mh {
            let row = base.advanced(by: my * step * rowBytes)
            for mx in 0..<mw {
                let x = mx * step
                let over: Bool
                if tenBit {
                    let v = row.load(fromByteOffset: x * 2, as: UInt16.self) >> 6
                    over = v >= limit10
                } else {
                    over = row.load(fromByteOffset: x, as: UInt8.self) >= limit8
                }
                if over {
                    // Plain mask; the stripes are drawn on screen at full resolution.
                    any = true
                    let i = (my * mw + mx) * 4
                    rgba[i] = 255; rgba[i + 1] = 255; rgba[i + 2] = 255; rgba[i + 3] = 255
                }
            }
        }
        guard any else {
            DispatchQueue.main.async { if self.zebraImage != nil { self.zebraImage = nil } }
            return
        }
        let image: CGImage? = rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: mw, height: mh, bitsPerComponent: 8,
                                      bytesPerRow: mw * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            return ctx.makeImage()
        }
        let dataAngle = Double(videoOutput.connection(with: .video)?.videoRotationAngle ?? 0)
        DispatchQueue.main.async {
            let previewAngle = Double(self.previewLayer?.connection?.videoRotationAngle ?? CGFloat(dataAngle))
            var turn = previewAngle - dataAngle
            while turn > 180 { turn -= 360 }
            while turn <= -180 { turn += 360 }
            if self.zebraTurn != turn { self.zebraTurn = turn }
            self.zebraImage = image
        }
    }
}

// MARK: - Sample buffers

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            if recorder.state != .idle {
                recorder.appendVideo(sampleBuffer)
                if !originPublished, recorder.firstPTS.isValid {
                    originPublished = true
                    clockLock.lock()
                    videoClockOrigin = CMTimeGetSeconds(recorder.firstPTS)
                    clockLock.unlock()
                    DispatchQueue.main.async { self.recordingStart = Date() }
                }
            }
            if zebraOn {
                zebraCounter += 1
                if zebraCounter % 2 == 0 { makeZebra(from: sampleBuffer) }
            }
        } else if output === audioOutput {
            lastAudioFormat = CMSampleBufferGetFormatDescription(sampleBuffer)
            recorder.appendAudio(sampleBuffer)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === videoOutput, recorder.state == .recording else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        dataSidecar?.warning("droppedFrame", "dropped by camera: \(reason.map { "\($0)" } ?? "unknown")",
                             time: recorder.videoTime(of: pts))
        DispatchQueue.main.async { self.droppedFrames += 1 }
    }
}

extension Notification.Name {
    /// Posted by the take player so the camera pauses and audio goes to the speaker.
    static let playbackWillStart = Notification.Name("AYK.playbackWillStart")
    static let playbackDidEnd = Notification.Name("AYK.playbackDidEnd")
}
