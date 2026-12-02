import AVFoundation

/// A physical camera you can pick. Never a virtual multi-camera device, so the
/// phone can't switch lenses on its own.
struct LensInfo: Identifiable, Equatable {
    let label: String        // "0.5x", "1x", "4x"
    let deviceID: String
    var id: String { label }
}

/// What the phone's cameras can do, used to list only supported options and to
/// warn (never silently change) when a saved setting isn't available.
struct CameraCapabilities {
    let position: CameraPosition
    let lenses: [LensInfo]

    static func physicalDevices(_ position: CameraPosition) -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera]
            : [.builtInWideAngleCamera]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video,
                                                position: position == .back ? .back : .front).devices
    }

    static func query(position: CameraPosition) -> CameraCapabilities {
        let devices = physicalDevices(position)
        guard position == .back else {
            return CameraCapabilities(position: position,
                                      lenses: devices.prefix(1).map { LensInfo(label: "1x", deviceID: $0.uniqueID) })
        }
        let wide = devices.first { $0.deviceType == .builtInWideAngleCamera }
        let wideFOV = Double(wide?.activeFormat.videoFieldOfView ?? 70)
        var list: [(Double, LensInfo)] = []
        for d in devices {
            switch d.deviceType {
            case .builtInUltraWideCamera:
                list.append((0.5, LensInfo(label: "0.5x", deviceID: d.uniqueID)))
            case .builtInWideAngleCamera:
                list.append((1, LensInfo(label: "1x", deviceID: d.uniqueID)))
            case .builtInTelephotoCamera:
                let teleFOV = max(Double(d.activeFormat.videoFieldOfView), 1)
                let ratio = tan(wideFOV * .pi / 360) / tan(teleFOV * .pi / 360)
                let r = (ratio * 2).rounded() / 2
                let label = (r == r.rounded() ? String(Int(r)) : String(r)) + "x"
                list.append((r, LensInfo(label: label, deviceID: d.uniqueID)))
            default:
                break
            }
        }
        return CameraCapabilities(position: position, lenses: list.sorted { $0.0 < $1.0 }.map(\.1))
    }

    func device(forLens label: String) -> AVCaptureDevice? {
        let id = lenses.first { $0.label == label }?.deviceID ?? lenses.first { $0.label == "1x" }?.deviceID ?? lenses.first?.deviceID
        return id.flatMap { AVCaptureDevice(uniqueID: $0) }
    }

    // MARK: Format support

    static let eightBit = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    static let tenBit = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    static func supports(_ f: AVCaptureDevice.Format, fps: Int) -> Bool {
        f.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= Double(fps) + 0.01 && $0.maxFrameRate >= Double(fps) - 0.01
        }
    }

    /// The best format for exactly this resolution / fps / colour, or nil if the camera can't do it.
    static func format(for device: AVCaptureDevice, resolution: Resolution, fps: Int, colour: Colour) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            guard d.width == resolution.width, d.height == resolution.height, supports(f, fps: fps) else { return false }
            if colour == .hdr {
                return sub == tenBit && f.supportedColorSpaces.contains(.HLG_BT2020)
            }
            return sub == eightBit
        }
        func maxRate(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        // Prefer full-sensor (not binned) formats, then the one built for the lowest top frame rate.
        return candidates.min { a, b in
            if a.isVideoBinned != b.isVideoBinned { return !a.isVideoBinned }
            return maxRate(a) < maxRate(b)
        }
    }

    /// Nearest supported combination, trying the least noticeable change first.
    static func nearest(for device: AVCaptureDevice, _ f: FormatConfig) -> (Resolution, FrameRate, Colour, AVCaptureDevice.Format)? {
        var tries: [(Resolution, FrameRate, Colour)] = [(f.resolution, f.fps, f.colour)]
        let fpsOrder = FrameRate.allCases.sorted { abs($0.rawValue - f.fps.rawValue) < abs($1.rawValue - f.fps.rawValue) }
        for c in [f.colour, .sdr] {
            for r in [f.resolution, .hd1080] {
                for fr in fpsOrder { tries.append((r, fr, c)) }
            }
        }
        for t in tries {
            if let fmt = format(for: device, resolution: t.0, fps: t.1.rawValue, colour: t.2) { return (t.0, t.1, t.2, fmt) }
        }
        return nil
    }

    func supportedFrameRates(lens: String, resolution: Resolution, colour: Colour) -> [FrameRate] {
        guard let d = device(forLens: lens) else { return [] }
        return FrameRate.allCases.filter { Self.format(for: d, resolution: resolution, fps: $0.rawValue, colour: colour) != nil }
    }

    func supportedResolutions(lens: String, colour: Colour) -> [Resolution] {
        guard let d = device(forLens: lens) else { return [] }
        return Resolution.allCases.filter { r in
            FrameRate.allCases.contains { Self.format(for: d, resolution: r, fps: $0.rawValue, colour: colour) != nil }
        }
    }

    func supportsHDR(lens: String) -> Bool {
        guard let d = device(forLens: lens) else { return false }
        return d.formats.contains { $0.supportedColorSpaces.contains(.HLG_BT2020) }
    }

    func supportedStabilization(lens: String, format f: FormatConfig) -> [Stabilization] {
        guard let d = device(forLens: lens),
              let fmt = Self.format(for: d, resolution: f.resolution, fps: f.fps.rawValue, colour: f.colour) else { return [.off] }
        return Stabilization.allCases.filter { s in
            switch s {
            case .off: return true
            case .standard: return fmt.isVideoStabilizationModeSupported(.standard)
            case .cinematic: return fmt.isVideoStabilizationModeSupported(.cinematic)
            }
        }
    }

    /// Human-readable problems with a preset on this camera, each naming the nearest option.
    func problems(for p: Preset) -> [String] {
        var out: [String] = []
        let side = position == .front ? "front camera" : "back camera"
        guard !lenses.isEmpty else { return ["No \(side) found."] }
        if position == .back, !lenses.contains(where: { $0.label == p.camera.lens }) {
            out.append("The \(p.camera.lens) lens isn't on this phone. Using 1x.")
        }
        guard let device = device(forLens: p.camera.lens) else { return out }
        let f = p.format
        if Self.format(for: device, resolution: f.resolution, fps: f.fps.rawValue, colour: f.colour) == nil {
            let want = "\(f.resolution.label) \(f.fps.rawValue) fps\(f.colour == .hdr ? " HDR" : "")"
            if let n = Self.nearest(for: device, f) {
                out.append("\(want) isn't available on the \(side). Recording \(n.0.label) \(n.1.rawValue) fps\(n.2 == .hdr ? " HDR" : "") instead.")
            } else {
                out.append("\(want) isn't available on the \(side).")
            }
        } else if f.stabilization != .off, !supportedStabilization(lens: p.camera.lens, format: f).contains(f.stabilization) {
            out.append("\(f.stabilization.rawValue.capitalized) stabilization isn't available for this format. Recording without it.")
        }
        if f.antiBanding != .auto {
            out.append("iPhone handles anti-banding automatically; \(f.antiBanding.rawValue) can't be forced.")
        }
        return out
    }
}
