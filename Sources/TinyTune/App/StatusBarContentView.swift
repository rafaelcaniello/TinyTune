import AppKit

/// Menu bar item content: ♪ icon + a fixed-width title. Titles that don't fit
/// scroll like a marquee using a Core Animation layer animation, which runs in
/// the system render server (no per-frame work in the app).
///
/// The whole title (two copies when scrolling) is rendered into one bitmap and
/// set as a plain layer's contents. Using NSTextField views here doesn't work:
/// AppKit only draws the part of a view that's visible inside the clip, so the
/// scrolled-in part would appear cut off.
final class StatusBarContentView: NSView {
    static let titleWidth: CGFloat = 150
    private static let iconSize: CGFloat = 16
    private static let padding: CGFloat = 5
    private static let spacing: CGFloat = 5
    private static let gap: CGFloat = 40          // space between the two copies
    private static let speed: CGFloat = 26        // points per second
    private static let pause: CFTimeInterval = 2  // still time at the start of each loop

    private let icon = NSImageView()
    private let clip = NSView()
    private let textLayer = CALayer()
    private var textWidth: CGFloat = 0
    private var textHeight: CGFloat = 0

    var title: String? {
        didSet {
            guard title != oldValue else { return }
            render()
        }
    }

    var preferredWidth: CGFloat {
        let iconOnly = Self.padding * 2 + Self.iconSize
        return title == nil ? iconOnly : iconOnly + Self.spacing + Self.titleWidth
    }

    override init(frame: NSRect) {
        super.init(frame: frame)

        let image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "TinyTune")
        image?.isTemplate = true
        icon.image = image
        icon.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon)

        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        textLayer.anchorPoint = .zero
        textLayer.contentsGravity = .resize
        clip.layer?.addSublayer(textLayer)
        addSubview(clip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // Clicks go to the status item button underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let height = bounds.height
        icon.frame = NSRect(x: Self.padding, y: (height - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
        clip.isHidden = title == nil
        clip.frame = NSRect(x: icon.frame.maxX + Self.spacing, y: 0, width: Self.titleWidth, height: height)
        positionTextLayer()
        updateFadeMask()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        render() // backing scale is known now
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render() // light/dark menu bar: re-resolve the text color
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        render()
    }

    // MARK: - Private

    private var overflows: Bool { textWidth > Self.titleWidth }

    private func render() {
        let text = title ?? ""
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.menuBarFont(ofSize: 0),
            .foregroundColor: NSColor.labelColor,
        ])
        let size = attributed.size()
        textWidth = ceil(size.width)
        textHeight = ceil(size.height)

        let totalWidth = overflows ? textWidth * 2 + Self.gap : max(textWidth, 1)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.contents = makeBitmap(attributed, width: totalWidth, height: max(textHeight, 1), scale: scale)
        textLayer.contentsScale = scale
        textLayer.bounds = CGRect(x: 0, y: 0, width: totalWidth, height: textHeight)
        positionTextLayer()
        CATransaction.commit()

        needsLayout = true
        restartAnimation()
    }

    private func makeBitmap(_ text: NSAttributedString, width: CGFloat, height: CGFloat, scale: CGFloat) -> CGImage? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(width * scale)), pixelsHigh: Int(ceil(height * scale)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // Resolve labelColor for the menu bar's current (light/dark) appearance.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            text.draw(at: .zero)
            if overflows {
                text.draw(at: NSPoint(x: textWidth + Self.gap, y: 0))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    private func positionTextLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.position = CGPoint(x: 0, y: floor((clip.bounds.height - textHeight) / 2))
        CATransaction.commit()
    }

    private func restartAnimation() {
        textLayer.removeAnimation(forKey: "marquee")
        guard overflows, title != nil else { return }

        let distance = textWidth + Self.gap
        let scroll = CABasicAnimation(keyPath: "transform.translation.x")
        scroll.fromValue = 0
        scroll.toValue = -distance
        scroll.beginTime = Self.pause
        scroll.duration = CFTimeInterval(distance / Self.speed)

        let loop = CAAnimationGroup()
        loop.animations = [scroll]
        loop.duration = Self.pause + scroll.duration
        loop.repeatCount = .infinity
        textLayer.add(loop, forKey: "marquee")
    }

    /// Soft fade on both edges for long titles.
    private func updateFadeMask() {
        guard let layer = clip.layer else { return }
        guard overflows else {
            layer.mask = nil
            return
        }
        let mask = CAGradientLayer()
        mask.frame = clip.bounds
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        let edge = Double(8 / Self.titleWidth)
        mask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        layer.mask = mask
    }
}
