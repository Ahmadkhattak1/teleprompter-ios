import SwiftUI

/// Zebras and framing guides drawn over the preview only (never recorded).
struct AidsOverlay: View {
    let camera: CameraController
    let aids: AidsConfig
    let fill: Bool
    let landscapeUI: Bool
    /// The same flip as the camera picture (mirror), so zebras line up.
    var flip: CGSize = CGSize(width: 1, height: 1)

    var body: some View {
        GeometryReader { geo in
            let rect = videoRect(in: geo.size)
            ZStack(alignment: .topLeading) {
                if aids.zebras, let img = camera.zebraImage {
                    ZebraStripes()
                        .frame(width: rect.width, height: rect.height)
                        .mask {
                            let sideways = abs(abs(camera.zebraTurn) - 90) < 1
                            Image(decorative: img, scale: 1)
                                .interpolation(.medium)
                                .resizable()
                                .frame(width: sideways ? rect.height : rect.width,
                                       height: sideways ? rect.width : rect.height)
                                .rotationEffect(.degrees(camera.zebraTurn))
                                .frame(width: rect.width, height: rect.height)
                                .scaleEffect(x: flip.width, y: flip.height)
                        }
                        .offset(x: rect.minX, y: rect.minY)
                }
                if aids.guide != .off {
                    GuideShape(mode: aids.guide)
                        .stroke(.white.opacity(0.55), lineWidth: 1)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
        .allowsHitTesting(false)
    }

    /// Where the camera picture sits on screen (fit or fill).
    private func videoRect(in size: CGSize) -> CGRect {
        // The picture on the (portrait) screen: short side / long side of the camera frame.
        let f = camera.frameSize
        let ratio: CGFloat = f.width > 0 && f.height > 0 ? min(f.width, f.height) / max(f.width, f.height) : 9.0 / 16.0
        let aspect: CGFloat = landscapeUI ? 1 / ratio : ratio
        let screenAspect = size.width / max(size.height, 1)
        var w: CGFloat, h: CGFloat
        if (screenAspect > aspect) != fill {
            h = size.height; w = h * aspect
        } else {
            w = size.width; h = w / aspect
        }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}

struct GuideShape: Shape {
    let mode: GuideMode

    func path(in r: CGRect) -> Path {
        var p = Path()
        if mode == .thirds || mode == .both {
            for i in 1...2 {
                let x = r.minX + r.width * CGFloat(i) / 3
                let y = r.minY + r.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
                p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
            }
        }
        if mode == .centre || mode == .both {
            let c = CGPoint(x: r.midX, y: r.midY)
            let s = min(r.width, r.height) * 0.04
            p.move(to: CGPoint(x: c.x - s, y: c.y)); p.addLine(to: CGPoint(x: c.x + s, y: c.y))
            p.move(to: CGPoint(x: c.x, y: c.y - s)); p.addLine(to: CGPoint(x: c.x, y: c.y + s))
        }
        return p
    }
}

/// Classic diagonal zebra stripes.
struct ZebraStripes: View {
    var body: some View {
        Canvas { ctx, size in
            let spacing: CGFloat = 10
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            ctx.stroke(path, with: .color(.white.opacity(0.8)), lineWidth: 3)
            ctx.stroke(path.offsetBy(dx: 5, dy: 0), with: .color(.black.opacity(0.5)), lineWidth: 2)
        }
        .drawingGroup()
    }
}
