import SwiftUI
import UIKit

/// The scrolling script. Built on UITextView so very long scripts stay smooth,
/// and so you can drag / flick the text by hand at any time, even mid-scroll.
struct PrompterTextView: UIViewRepresentable {
    let text: String
    let style: PrompterStyle
    let engine: PrompterEngine
    let rewindToken: Int
    let interactive: Bool

    func makeUIView(context: Context) -> PrompterContainerView {
        let view = PrompterContainerView()
        view.engine = engine
        view.apply(text: text, style: style)
        view.lastRewindToken = rewindToken
        return view
    }

    func updateUIView(_ view: PrompterContainerView, context: Context) {
        view.engine = engine
        view.apply(text: text, style: style)
        view.textView.isUserInteractionEnabled = interactive
        if rewindToken != view.lastRewindToken {
            view.lastRewindToken = rewindToken
            view.rewind()
        }
    }
}

final class PrompterContainerView: UIView {
    let textView = UITextView()
    private let fadeHost = UIView()
    private let fadeMask = CAGradientLayer()

    weak var engine: PrompterEngine?
    var lastRewindToken = 0

    private var style = PrompterStyle()
    private var appliedText: String?
    private var appliedLook: Look?
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    /// Exact scroll position, kept separately so very slow speeds don't get lost to pixel rounding.
    private var exactOffset: CGFloat = 0

    /// The parts of the style that change the text layout.
    private struct Look: Equatable {
        var fontSize: Double
        var font: FontChoice
        var weight: WeightChoice
        var lineSpacing: Double
        var alignment: TextAlign
        var color: RGBA
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isOpaque = false

        textView.isEditable = false
        textView.isSelectable = false
        textView.backgroundColor = .clear
        textView.showsVerticalScrollIndicator = false
        textView.showsHorizontalScrollIndicator = false
        textView.alwaysBounceVertical = true
        textView.contentInsetAdjustmentBehavior = .never
        textView.textContainer.lineFragmentPadding = 0
        textView.scrollsToTop = false

        fadeHost.addSubview(textView)
        fadeHost.layer.mask = fadeMask
        addSubview(fadeHost)

        fadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1)
        fadeMask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor,
                           UIColor.black.cgColor, UIColor.clear.cgColor]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Style

    func apply(text: String, style: PrompterStyle) {
        self.style = style
        backgroundColor = style.backgroundColor.uiColor.withAlphaComponent(style.backgroundOpacity)
        layer.cornerRadius = style.cornerRadius
        fadeHost.transform = style.mirrorText ? CGAffineTransform(scaleX: -1, y: 1) : .identity

        let look = Look(fontSize: style.fontSize, font: style.font, weight: style.weight,
                        lineSpacing: style.lineSpacing, alignment: style.alignment, color: style.textColor)
        if text != appliedText || look != appliedLook {
            let textChanged = text != appliedText
            let progress = scrollProgress
            appliedText = text
            appliedLook = look
            textView.attributedText = Self.attributed(text, style: style)
            textView.layoutIfNeeded()
            // Keep your place when you only change the size or spacing.
            setOffset(textChanged ? 0 : progress * maxOffset)
        }
        setNeedsLayout()
    }

    static func attributed(_ text: String, style: PrompterStyle) -> NSAttributedString {
        let base = UIFont.systemFont(ofSize: style.fontSize, weight: style.weight.uiWeight)
        let font: UIFont
        if let desc = base.fontDescriptor.withDesign(style.font.design) {
            font = UIFont(descriptor: desc, size: style.fontSize)
        } else {
            font = base
        }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = style.lineSpacing
        para.paragraphSpacing = style.lineSpacing + style.fontSize * 0.4
        para.alignment = style.alignment.nsAlignment
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: style.textColor.uiColor,
            .paragraphStyle: para,
        ])
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        fadeHost.bounds = CGRect(origin: .zero, size: bounds.size)
        fadeHost.center = CGPoint(x: bounds.midX, y: bounds.midY)

        let pad = CGFloat(style.horizontalPadding)
        let newFrame = CGRect(x: pad, y: 0, width: max(bounds.width - pad * 2, 20), height: bounds.height)
        if textView.frame != newFrame {
            let progress = scrollProgress
            textView.frame = newFrame
            updateInsets()
            textView.layoutIfNeeded()
            setOffset(progress * maxOffset)
        } else {
            updateInsets()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = fadeHost.bounds
        let top = min(max(style.fadeTop, 0), 0.5)
        let bottom = min(max(style.fadeBottom, 0), 0.5)
        fadeMask.locations = [0, NSNumber(value: top), NSNumber(value: 1 - bottom), 1]
        CATransaction.commit()
    }

    private func updateInsets() {
        let h = bounds.height
        let top = h * CGFloat(min(max(style.readingPosition, 0), 0.9))
        let insets = UIEdgeInsets(top: top, left: 0, bottom: max(h - top - CGFloat(style.fontSize) * 1.5, 0), right: 0)
        if textView.textContainerInset != insets {
            textView.textContainerInset = insets
        }
    }

    private var maxOffset: CGFloat {
        max(textView.contentSize.height - textView.bounds.height, 0)
    }

    private var scrollProgress: CGFloat {
        let m = maxOffset
        return m > 0 ? min(max(textView.contentOffset.y / m, 0), 1) : 0
    }

    private func setOffset(_ y: CGFloat, animated: Bool = false) {
        exactOffset = y
        textView.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
    }

    func rewind() {
        setOffset(0, animated: true)
    }

    // MARK: Auto-scroll

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startDisplayLink()
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let proxy = DisplayLinkProxy()
        proxy.owner = self
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTimestamp = 0
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let dt = lastTimestamp > 0 ? min(now - lastTimestamp, 0.1) : 0
        lastTimestamp = now

        guard let engine, engine.isPlaying, dt > 0 else { return }
        // You are touching the text: let your finger win, then continue from where you left it.
        if textView.isTracking || textView.isDragging || textView.isDecelerating {
            exactOffset = textView.contentOffset.y
            return
        }
        if abs(textView.contentOffset.y - exactOffset) > 2 {
            exactOffset = textView.contentOffset.y
        }
        let limit = maxOffset
        var y = exactOffset + CGFloat(style.speed * dt)
        if y >= limit {
            y = limit
            engine.reachedEnd()
        }
        exactOffset = y
        textView.contentOffset = CGPoint(x: 0, y: y)
    }
}

private final class DisplayLinkProxy: NSObject {
    weak var owner: PrompterContainerView?
    @objc func tick(_ link: CADisplayLink) {
        if let owner {
            owner.tick(link)
        } else {
            link.invalidate()
        }
    }
}
