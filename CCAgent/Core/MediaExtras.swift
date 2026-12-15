import ImageIO
import SwiftUI
import WebKit

/// A still picture, read smaller where its pixels would not fit in memory.
enum BigPicture {
    static let most = 24_000_000
    static func image(_ d: Data) -> UIImage? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double, w * h > Double(most) else { return UIImage(data: d) }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                  kCGImageSourceThumbnailMaxPixelSize: Int(max(w, h) * (Double(most) / (w * h)).squareRoot())]
        return CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// A picture's bytes; an SVG is drawn by a web view with scripts off and nothing to reach.
enum SVGPicture {
    @MainActor static func image(_ d: Data) async -> UIImage? {
        if let i = BigPicture.image(d) { return i }
        guard d.count < 4 * 1024 * 1024, d.prefix(1024).range(of: Data("<svg".utf8)) != nil else { return nil }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let own = size(d), k = 800 / max(own.width, own.height, 1)
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: max(1, own.width * k), height: max(1, own.height * k)), configuration: config)
        wv.isOpaque = false; wv.backgroundColor = .clear
        wv.loadHTMLString(page(d), baseURL: nil)
        for _ in 0..<40 where wv.isLoading || wv.url == nil { try? await Task.sleep(for: .milliseconds(50)); if !wv.isLoading { break } }
        try? await Task.sleep(for: .milliseconds(80))
        return try? await wv.takeSnapshot(configuration: nil)
    }

    /// In an <img>, where an SVG's scripts never run.
    static func page(_ d: Data) -> String {
        "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data:; style-src 'unsafe-inline'\"><style>html,body{margin:0;background:transparent;overflow:hidden}img{display:block;width:100vw;height:100vh;object-fit:contain}</style><img src=\"data:image/svg+xml;base64,\(d.base64EncodedString())\">"
    }

    /// What a browser takes an SVG's own size to be: width and height, else the viewBox's shape.
    /// Never more than a screen could hold, nor less than a point: a file may say anything.
    static func size(_ d: Data) -> CGSize {
        let s = said(d)
        func sane(_ n: CGFloat) -> CGFloat { n.isFinite ? min(max(n, 1e-6), 1e9) : (n > 0 ? 1e9 : 1) }
        let w = sane(s.width), h = sane(s.height), k = min(1, 8192 / max(w, h))
        return CGSize(width: max(1, w * k), height: max(1, h * k))
    }
    private static func said(_ d: Data) -> CGSize {
        let head = String(decoding: d.prefix(8192), as: UTF8.self)
        guard let at = head.range(of: #"<svg\b[^>]*>"#, options: .regularExpression) else { return CGSize(width: 300, height: 150) }
        let tag = String(head[at])
        func attr(_ name: String) -> String? {
            guard let r = tag.range(of: #"\s"# + name + #"\s*=\s*["'][^"']*["']"#, options: [.regularExpression]) else { return nil }
            return tag[r].split(whereSeparator: { $0 == "\"" || $0 == "'" }).dropFirst().first.map(String.init)
        }
        func length(_ s: String?) -> CGFloat? {
            guard let s, let m = s.range(of: #"^\s*[0-9.]+(px)?\s*$"#, options: .regularExpression) else { return nil }
            return Double(s[m].replacingOccurrences(of: "px", with: "").trimmingCharacters(in: .whitespaces)).map { CGFloat($0) }.flatMap { $0 > 0 && $0 < 20000 ? $0 : nil }
        }
        let box = (attr("viewBox") ?? "").split(whereSeparator: { " ,\n\t".contains($0) }).compactMap { Double($0) }
        let shape: CGFloat? = box.count == 4 && box[2] > 0 && box[3] > 0 ? CGFloat(box[2] / box[3]) : nil
        switch (length(attr("width")), length(attr("height")), shape) {
        case let (w?, h?, _): return CGSize(width: w, height: h)
        case let (w?, nil, s?): return CGSize(width: w, height: w / s)
        case let (nil, h?, s?): return CGSize(width: h * s, height: h)
        case let (w?, nil, nil): return CGSize(width: w, height: 150)
        case let (nil, h?, nil): return CGSize(width: 300, height: h)
        case let (nil, nil, s?): return CGSize(width: 300, height: 300 / s)
        default: return CGSize(width: 300, height: 150)
        }
    }
}
