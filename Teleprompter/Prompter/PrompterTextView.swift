import SwiftUI
import UIKit

/// The scrolling script. Built on UITextView so very long scripts stay smooth, and so you can
/// drag or flick the text by hand at any time, even while it auto-scrolls and while recording.
struct PrompterTextView: UIViewRepresentable {
    let text: String
    let config: PrompterConfig
    let engine: PrompterEngine
    let rewindToken: Int
    let backLineToken: Int
    let lineStartToken: Int
    let interactive: Bool
    var isPlaying: Bool = false

    func makeUIView(context: Context) -> PrompterContainerView {
        let view = PrompterContainerView()
        view.engine = engine
        view.apply(text: text, config: config)
        view.tokens = (rewindToken, backLineToken, lineStartToken)
        return view
    }

    func updateUIView(_ view: PrompterContainerView, context: Context) {
        view.engine = engine
        view.apply(text: text, config: config)
        view.textView.isUserInteractionEnabled = interactive
        view.setRunning(isPlaying)
        let (r, b, l) = view.tokens
        if rewindToken != r { view.jump(toLine: 0) }
        if backLineToken != b { view.jump(toLine: max(view.currentLine - 1, 0)) }
        if lineStartToken != l { view.jump(toLine: view.currentLine) }
        view.tokens = (rewindToken, backLineToken, lineStartToken)
    }
}

final class PrompterContainerView: UIView, UITextViewDelegate {
    let textView = UITextView()
    private let fadeHost = UIView()
    private let fadeMask = CAGradientLayer()

    weak var engine: PrompterEngine?
    var tokens = (0, 0, 0)

    private var config = PrompterConfig()
    private var appliedText: String?
    private var appliedLook: Look?
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    /// Exact scroll position, kept separately so very slow speeds aren't lost to pixel rounding.
    private var exactOffset: CGFloat = 0
    private var frameCounter = 0
    /// Eases scrolling in and out when voice pacing starts or stops it.
    private var voiceFactor: Double = 1

    /// Script lines and where each starts in the displayed text (UTF-16 offsets).
    private var lines: [String] = []
    private var lineStarts: [Int] = []
    private(set) var currentLine = 0

    private struct Look: Equatable {
        var fontSize: Double, font: String, weight: String, lineSpacing: Double
        var alignment: String, color: String, wordsPerLine: Int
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
        textView.delegate = self

        let tap = UITapGestureRecognizer(target: self, action: #selector(textTapped))
        textView.addGestureRecognizer(tap)

        fadeHost.addSubview(textView)
        fadeHost.layer.mask = fadeMask
        addSubview(fadeHost)

        fadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1)
        fadeMask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Tap the text to start or pause scrolling.
    @objc private func textTapped() {
        guard !textView.isDecelerating else { return }
        engine?.toggle()
    }

    // MARK: Style

    func apply(text: String, config: PrompterConfig) {
        self.config = config
        backgroundColor = config.backgroundUIColor.withAlphaComponent(config.backgroundOpacity)
        layer.cornerRadius = config.cornerRadius
        fadeHost.transform = config.mirror ? CGAffineTransform(scaleX: -1, y: 1) : .identity

        let look = Look(fontSize: config.fontSize, font: config.font, weight: config.weight,
                        lineSpacing: config.lineSpacing, alignment: config.alignment,
                        color: config.textColour, wordsPerLine: config.wordsPerLine)
        if text != appliedText || look != appliedLook {
            let textChanged = text != appliedText
            let keepLine = currentLine
            appliedText = text
            appliedLook = look
            textView.attributedText = buildText(text, config: config)
            textView.layoutIfNeeded()
            if textChanged {
                currentLine = 0
                setOffset(0)
            } else {
                // Keep your place when you only change the size or spacing.
                setOffset(offset(forLine: keepLine))
            }
        }
        setNeedsLayout()
    }

    private func buildText(_ text: String, config: PrompterConfig) -> NSAttributedString {
        let base = UIFont.systemFont(ofSize: config.fontSize, weight: config.uiWeight)
        let font = base.fontDescriptor.withDesign(config.fontDesign).map { UIFont(descriptor: $0, size: config.fontSize) } ?? base
        let para = NSMutableParagraphStyle()
        para.lineSpacing = config.lineSpacing
        para.paragraphSpacing = config.lineSpacing
        para.alignment = config.textAlignment

        // One script line = one line number, however it's wrapped on screen.
        lines = text.components(separatedBy: .newlines)
        lineStarts = []
        var display = ""
        var offset = 0
        for line in lines {
            lineStarts.append(offset)
            var shown = line
            if config.wordsPerLine > 0 {
                let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                shown = stride(from: 0, to: words.count, by: config.wordsPerLine).map {
                    words[$0..<min($0 + config.wordsPerLine, words.count)].joined(separator: " ")
                }.joined(separator: "\u{2028}")   // soft line break, same paragraph
            }
            let piece = shown + "\n"
            display += piece
            offset += piece.utf16.count
        }
        return NSAttributedString(string: display, attributes: [
            .font: font,
            .foregroundColor: config.textUIColor,
            .paragraphStyle: para,
        ])
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        fadeHost.bounds = CGRect(origin: .zero, size: bounds.size)
        fadeHost.center = CGPoint(x: bounds.midX, y: bounds.midY)

        let pad = CGFloat(config.sidePadding)
        let newFrame = CGRect(x: pad, y: 0, width: max(bounds.width - pad * 2, 20), height: bounds.height)
        if textView.frame != newFrame {
            let line = currentLine
            textView.frame = newFrame
            updateInsets()
            textView.layoutIfNeeded()
            setOffset(offset(forLine: line))
        } else {
            updateInsets()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = fadeHost.bounds
        let top = min(max(config.fadeTop, 0), 0.5)
        let bottom = min(max(config.fadeBottom, 0), 0.5)
        fadeMask.locations = [0, NSNumber(value: top), NSNumber(value: 1 - bottom), 1]
        CATransaction.commit()
    }

    private func updateInsets() {
        let h = bounds.height
        let top = h * CGFloat(min(max(config.startLine, 0), 0.9))
        let insets = UIEdgeInsets(top: top, left: 0, bottom: max(h - top - CGFloat(config.fontSize) * 1.5, 0), right: 0)
        if textView.textContainerInset != insets { textView.textContainerInset = insets }
    }

    private var maxOffset: CGFloat { max(textView.contentSize.height - textView.bounds.height, 0) }

    private func setOffset(_ y: CGFloat, animated: Bool = false) {
        let clamped = min(max(y, 0), maxOffset)
        exactOffset = clamped
        textView.setContentOffset(CGPoint(x: 0, y: clamped), animated: animated)
    }

    // MARK: Lines

    private func line(atCharacter offset: Int) -> Int {
        var lo = 0, hi = lineStarts.count - 1, ans = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lineStarts[mid] <= offset { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    /// Script line under the reading position.
    private func lineAtReadingPosition() -> Int {
        guard !lineStarts.isEmpty else { return 0 }
        let y = textView.contentOffset.y + textView.textContainerInset.top + CGFloat(config.fontSize) * 0.5
        guard let pos = textView.closestPosition(to: CGPoint(x: 2, y: y)) else { return currentLine }
        return line(atCharacter: textView.offset(from: textView.beginningOfDocument, to: pos))
    }

    /// Scroll offset that puts the start of `line` at the reading position.
    private func offset(forLine index: Int) -> CGFloat {
        guard index > 0, index < lineStarts.count,
              let pos = textView.position(from: textView.beginningOfDocument, offset: lineStarts[index]) else { return 0 }
        let rect = textView.caretRect(for: pos)
        return rect.minY - textView.textContainerInset.top
    }

    func jump(toLine index: Int) {
        let target = min(max(index, 0), max(lines.count - 1, 0))
        let from = currentLine
        setOffset(offset(forLine: target), animated: true)
        currentLine = target
        let text = lines.indices.contains(target) ? lines[target] : ""
        DispatchQueue.main.async { [weak self] in
            self?.engine?.jumped(from: from, to: target)
            self?.engine?.lineReached(target, text: text)
        }
    }

    private func trackLine() {
        let l = lineAtReadingPosition()
        if l != currentLine {
            currentLine = l
            engine?.lineReached(l, text: lines.indices.contains(l) ? lines[l] : "")
        }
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
        link.isPaused = !running
        displayLink = link
        lastTimestamp = 0
    }

    /// The display link only runs while auto-scrolling, so the screen isn't forced to 120 Hz
    /// (and the phone doesn't warm up) while the text is still.
    private var running = false
    func setRunning(_ on: Bool) {
        guard on != running else { return }
        running = on
        lastTimestamp = 0
        displayLink?.isPaused = !on
    }

    /// Keep the current line up to date when you drag the text by hand.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !running else { return }
        frameCounter += 1
        if frameCounter % 4 == 0 { trackLine() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { trackLine() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { trackLine() }
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let dt = lastTimestamp > 0 ? min(now - lastTimestamp, 0.1) : 0
        lastTimestamp = now

        frameCounter += 1
        if frameCounter % 6 == 0 { trackLine() }

        guard let engine, engine.isPlaying, dt > 0 else { return }
        // Your finger wins; auto-scroll continues from wherever you leave the text.
        if textView.isTracking || textView.isDragging || textView.isDecelerating {
            exactOffset = textView.contentOffset.y
            return
        }
        if abs(textView.contentOffset.y - exactOffset) > 2 { exactOffset = textView.contentOffset.y }
        let limit = maxOffset
        voiceFactor += (engine.voiceTarget - voiceFactor) * min(1, dt / 0.25)
        var y = exactOffset + CGFloat(config.pointsPerSecond * voiceFactor * dt)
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
        if let owner { owner.tick(link) } else { link.invalidate() }
    }
}
