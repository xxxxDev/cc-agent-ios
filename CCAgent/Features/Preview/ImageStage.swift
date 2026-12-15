import ImageIO
import SwiftUI
import UIKit
import WebKit

/// A picture to preview: its pixels (moving where it moves), or an SVG for a web view.
struct PreviewImage {
    var image: UIImage?
    var svg: Data?
    /// Its own size, in points: a screenshot's pixels by the density it says it has.
    var size: CGSize

    static func read(_ url: URL, svg: Bool) async -> PreviewImage? {
        await Task.detached { () -> PreviewImage? in
            guard let d = try? Data(contentsOf: url) else { return nil }
            if svg || (d.prefix(1024).range(of: Data("<svg".utf8)) != nil && CGImageSourceCreateWithData(d as CFData, nil).map(CGImageSourceGetCount) ?? 0 == 0) {
                return d.count < 8 * 1024 * 1024 ? PreviewImage(svg: d, size: SVGPicture.size(d)) : nil
            }
            guard let s = CGImageSourceCreateWithData(d as CFData, nil), CGImageSourceGetCount(s) > 0, let still = BigPicture.image(d) else { return nil }
            let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] ?? [:]
            // Its own pixels, however much smaller it was read; lying on its side for 5 to 8.
            let w = p[kCGImagePropertyPixelWidth] as? CGFloat ?? still.size.width * still.scale, h = p[kCGImagePropertyPixelHeight] as? CGFloat ?? still.size.height * still.scale
            var size = (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
            if d.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]), let dpi = p[kCGImagePropertyDPIWidth] as? Double, dpi.rounded() >= 100, dpi <= 600 {
                let density = (dpi / 72 * 4).rounded() / 4
                size = CGSize(width: size.width / density, height: size.height / density)
            }
            return PreviewImage(image: frames(s) ?? still, size: size)
        }.value
    }

    /// A moving picture's frames, each for as long as it says; nil for a still one.
    private static func frames(_ s: CGImageSource) -> UIImage? {
        let n = CGImageSourceGetCount(s)
        guard n > 1, n <= 600, let first = CGImageSourceCreateImageAtIndex(s, 0, nil), first.width * first.height * n < 40_000_000 else { return nil }
        var parts: [(CGImage, Int)] = []
        for i in 0 ..< n {
            guard let c = CGImageSourceCreateImageAtIndex(s, i, nil) else { continue }
            let p = CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [CFString: Any] ?? [:]
            // A HEIC's or an AVIF's other pictures are not frames.
            guard let kind = [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyWebPDictionary].compactMap({ p[$0] as? [CFString: Any] }).first else { return nil }
            let t = (kind[kCGImagePropertyGIFUnclampedDelayTime] ?? kind[kCGImagePropertyGIFDelayTime]) as? Double ?? (kind["UnclampedDelayTime" as CFString] ?? kind["DelayTime" as CFString]) as? Double ?? 0.1
            parts.append((c, max(1, Int(((t < 0.011 ? 0.1 : t) * 100).rounded()))))
        }
        guard parts.count > 1 else { return nil }
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let unit = parts.map(\.1).reduce(0, gcd), all = parts.map(\.1).reduce(0, +)
        guard all / unit <= 6000 else { return nil }
        return .animatedImage(with: parts.flatMap { p in Array(repeating: UIImage(cgImage: p.0), count: p.1 / unit) }, duration: Double(all) / 100)
    }
}

/// Where the picture is zoomed and moved to (pinch, actual).
@MainActor @Observable final class ImageZoom {
    static let most: CGFloat = 5
    var scale: CGFloat = 1
    var x: CGFloat = 0
    var y: CGFloat = 0
    /// At its own size, past the panel, scrolling.
    var actual = false

    func reset() { scale = 1; x = 0; y = 0 }
    /// To `s`, the point `p` (from the picture's middle, unzoomed) staying where it is.
    func to(_ s: CGFloat, at p: CGPoint, from: (scale: CGFloat, x: CGFloat, y: CGFloat)? = nil) {
        let f = from ?? (scale, x, y), k = s / f.scale
        x = p.x - (p.x - f.x) * k; y = p.y - (p.y - f.y) * k; scale = s
    }
    func step(_ d: Int) {
        let s = min(Self.most, max(1, scale * (d > 0 ? 1.5 : 1 / 1.5)))
        if s <= 1.01 { reset(); return }
        actual = false
        to(s, at: .zero)
    }
}

/// .image-stage: the picture in the room there is; two fingers zoom it, a double tap goes in or
/// out, a tap shows it at its own size, a swipe steps to the next file.
struct ImageStage: View {
    let image: PreviewImage
    let zoom: ImageZoom
    let most: CGSize
    let swipe: (Int) -> Void

    private var fitted: CGSize {
        let k = min(1, most.width / max(1, image.size.width), most.height / max(1, image.size.height))
        return CGSize(width: image.size.width * k, height: image.size.height * k)
    }
    var body: some View {
        // Enlarged, the stage takes all the room: a wide strip is not cut to the band it fitted in.
        let box = zoom.scale > 1 ? most
            : zoom.actual ? CGSize(width: min(most.width, image.size.width), height: min(most.height, image.size.height)) : fitted
        ImageCanvas(image: image, fitted: fitted, zoom: zoom, scale: zoom.scale, at: CGPoint(x: zoom.x, y: zoom.y), actual: zoom.actual, swipe: swipe)
            .frame(width: box.width, height: box.height)
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("preview.image")
            .accessibilityValue(zoom.actual ? "actual" : String(format: "%.1f", zoom.scale))
    }
}

private struct ImageCanvas: UIViewRepresentable {
    let image: PreviewImage
    let fitted: CGSize
    let zoom: ImageZoom
    // Read here so a change draws it again.
    let scale: CGFloat, at: CGPoint, actual: Bool
    let swipe: (Int) -> Void
    func makeUIView(context: Context) -> CanvasView { CanvasView(image, zoom) }
    func updateUIView(_ v: CanvasView, context: Context) {
        v.swipe = swipe; v.fitted = fitted; v.zoom = zoom; v.setNeedsLayout()
    }
}

final class CanvasView: UIScrollView, UIGestureRecognizerDelegate {
    var zoom: ImageZoom
    var fitted: CGSize = .zero
    var swipe: (Int) -> Void = { _ in }
    private let picture: PreviewImage
    private let content: UIView
    private var start: (scale: CGFloat, x: CGFloat, y: CGFloat) = (1, 0, 0)
    private var pinchAt = CGPoint.zero
    private let pan = UIPanGestureRecognizer(), pinch = UIPinchGestureRecognizer(), wheel = UIPanGestureRecognizer()

    init(_ p: PreviewImage, _ z: ImageZoom) {
        picture = p; zoom = z
        if let svg = p.svg {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let wv = WKWebView(frame: .zero, configuration: config)
            wv.isOpaque = false; wv.backgroundColor = .clear; wv.scrollView.backgroundColor = .clear
            wv.isUserInteractionEnabled = false
            wv.loadHTMLString(SVGPicture.page(svg), baseURL: nil)
            content = wv
        } else {
            let v = UIImageView(image: p.image)
            v.contentMode = .scaleToFill
            content = v
        }
        super.init(frame: .zero)
        clipsToBounds = true
        contentInsetAdjustmentBehavior = .never
        bounces = false
        addSubview(content)
        pinch.addTarget(self, action: #selector(pinched)); pinch.delegate = self; addGestureRecognizer(pinch)
        pan.addTarget(self, action: #selector(panned)); pan.delegate = self; pan.maximumNumberOfTouches = 1; addGestureRecognizer(pan)
        wheel.addTarget(self, action: #selector(wheeled)); wheel.allowedScrollTypesMask = .all; wheel.allowedTouchTypes = []; wheel.delegate = self; addGestureRecognizer(wheel)
        let touch = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        let twice = UITapGestureRecognizer(target: self, action: #selector(doubled)); twice.numberOfTapsRequired = 2; twice.allowedTouchTypes = touch; addGestureRecognizer(twice)
        let once = UITapGestureRecognizer(target: self, action: #selector(tapped)); once.allowedTouchTypes = touch; once.require(toFail: twice); addGestureRecognizer(once)
        let click = UITapGestureRecognizer(target: self, action: #selector(clicked)); click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]; addGestureRecognizer(click)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var zoomable: Bool { fitted.width + 1 < picture.size.width || fitted.height + 1 < picture.size.height }

    override func layoutSubviews() {
        super.layoutSubviews()
        let own = zoom.actual && zoom.scale == 1
        isScrollEnabled = own
        let size = own ? picture.size : fitted
        content.transform = .identity
        content.bounds = CGRect(origin: .zero, size: size)
        if own {
            contentSize = size
            content.center = CGPoint(x: size.width / 2, y: size.height / 2)
        } else {
            contentSize = bounds.size
            if contentOffset != .zero { contentOffset = .zero }
            content.center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
            content.transform = CGAffineTransform(translationX: zoom.x, y: zoom.y).scaledBy(x: zoom.scale, y: zoom.scale)
        }
    }

    /// From the stage's middle, where the zoom is measured from.
    private func point(_ r: UIGestureRecognizer) -> CGPoint {
        let p = r.location(in: self)
        return CGPoint(x: p.x - bounds.midX, y: p.y - bounds.midY)
    }

    @objc private func pinched() {
        switch pinch.state {
        case .began:
            zoom.actual = false
            start = (zoom.scale, zoom.x, zoom.y); pinchAt = point(pinch)
        case .changed:
            let s = min(ImageZoom.most, max(1, start.scale * pinch.scale)), k = s / start.scale, m = point(pinch)
            zoom.x = m.x - (pinchAt.x - start.x) * k; zoom.y = m.y - (pinchAt.y - start.y) * k; zoom.scale = s
        case .ended, .cancelled, .failed:
            if zoom.scale < 1.02 { zoom.reset() }
        default: break
        }
    }
    @objc private func panned() {
        let t = pan.translation(in: self)
        switch pan.state {
        case .began: start = (zoom.scale, zoom.x, zoom.y)
        case .changed:
            if zoom.scale > 1 { zoom.x = start.x + t.x; zoom.y = start.y + t.y }
        case .ended:
            if zoom.scale == 1, start.scale == 1, !zoom.actual, abs(t.x) > 50, abs(t.x) > abs(t.y) * 1.5 { swipe(t.x < 0 ? 1 : -1) }
        default: break
        }
    }
    /// A computer's wheel, or two fingers on its trackpad, zooms where it points.
    @objc private func wheeled() {
        guard !zoom.actual, wheel.state == .changed else { return }
        let dy = wheel.translation(in: self).y
        wheel.setTranslation(.zero, in: self)
        let s = min(ImageZoom.most, max(1, zoom.scale * exp(dy / 100)))
        if s == 1 { zoom.reset() } else { zoom.to(s, at: point(wheel)) }
    }
    @objc private func doubled(_ r: UIGestureRecognizer) {
        if zoom.scale > 1 { zoom.reset() } else { zoom.actual = false; zoom.to(2.5, at: point(r)) }
    }
    @objc private func tapped() {
        guard zoom.scale == 1 else { return }
        if zoom.actual || zoomable { zoom.actual.toggle() }
    }
    @objc private func clicked(_ r: UIGestureRecognizer) {
        if zoom.scale > 1 || zoom.actual { zoom.actual = false; zoom.reset(); return }
        let own = picture.size.width / max(1, fitted.width)
        zoom.to(min(ImageZoom.most, own > 1.2 ? own : 2), at: point(r))
    }

    override func gestureRecognizerShouldBegin(_ r: UIGestureRecognizer) -> Bool {
        if r === pan || r === wheel { return !zoom.actual || zoom.scale > 1 }
        return super.gestureRecognizerShouldBegin(r)
    }
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { false }
}
