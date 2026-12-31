import AVKit
import SwiftUI
import WebKit

private extension WKWebViewConfiguration {
    /// Nothing kept, nothing shared with anything else.
    static func alone(scripts: Bool) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript = scripts
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        return c
    }
}

// MARK: text

/// What .text-stage shows, as a page with scripts off.
enum TextPage {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    /// Off the main thread: a megabyte takes a second and more.
    nonisolated static func html(_ file: PreviewFile, _ text: String, cut: Bool, dark: Bool) async -> String {
        let body: String
        if file.isMarkdown { body = "<div class=\"text-md\">" + (await MDPage.shared.html(text)) + "</div>" }
        else if file.isDiff {
            body = "<pre class=\"text-plain text-diff\">" + text.components(separatedBy: "\n").map { l in
                let kind = l.hasPrefix("+++ ") || l.hasPrefix("--- ") || l.hasPrefix("+++\t") || l.hasPrefix("---\t") || l.hasPrefix("diff ") || l.hasPrefix("index ") ? "file" : l.hasPrefix("@@") ? "hunk" : l.hasPrefix("+") ? "add" : l.hasPrefix("-") ? "del" : ""
                return "<span class=\"diff-\(kind)\">\(escape(l))</span>"
            }.joined() + "</pre>"
        } else { body = "<pre class=\"text-plain\">" + escape(text) + "</pre>" }
        let note = cut ? "<p class=\"text-cut\">" + escape(L.t("只顯示開頭一部分，完整內容請下載檔案", "Only the beginning is shown; download the file for all of it")) + "</p>" : ""
        return """
        <!doctype html><html lang="\(L.isZH ? "zh-Hant" : "en")"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; font-src data:">
        <style>\(body.contains("md-copy") ? fontFace : "")
        :root{color-scheme:\(dark ? "dark" : "light")}
        html,body{margin:0;background:transparent;color:\(dark ? "#fff" : "#111");font-family:-apple-system,system-ui;-webkit-text-size-adjust:100%}
        body{padding:4px 22px 22px}
        .text-plain{margin:0;white-space:pre-wrap;overflow-wrap:anywhere;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:13px;line-height:1.55}
        .text-diff span{display:block;min-height:1.55em;padding:0 6px;margin:0 -6px}
        .diff-add{background:rgba(46,160,67,.18);color:#7ee787}.diff-del{background:rgba(248,81,73,.16);color:#ffa198}.diff-hunk{color:#79c0ff}
        .diff-file,.text-cut{color:\(dark ? "rgba(255,255,255,.6)" : "rgba(17,17,17,.62)")}.diff-file{font-weight:600}
        .text-cut{margin:14px 0 0;font-size:13px}
        .text-md{font-size:15px;line-height:1.55;overflow-wrap:anywhere}
        .text-md>:first-child{margin-top:0}
        .text-md p{margin:0 0 .7em}
        .text-md :is(h1,h2,h3,h4,h5,h6){margin:1.1em 0 .45em;line-height:1.3;font-weight:700}
        .text-md h1{font-size:1.35em}.text-md h2{font-size:1.2em}.text-md h3{font-size:1.08em}.text-md :is(h4,h5,h6){font-size:1em}
        .text-md :is(h1,h2){padding-bottom:.25em;border-bottom:1px solid color-mix(in srgb,currentColor 18%,transparent)}
        .text-md>:is(h1,h2,h3,h4,h5,h6):first-child{margin-top:0}
        .text-md :is(ul,ol){margin:0 0 .7em;padding-left:1.35em}
        .text-md li{margin:.18em 0}.text-md li>p{margin:0}
        .text-md code{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:.86em;padding:.14em .4em;border-radius:6px;background:color-mix(in srgb,currentColor 13%,transparent)}
        .text-md .md-code{display:grid;grid-template-columns:minmax(0,1fr)}
        .text-md pre{margin:0 0 .7em;padding:12px 44px 12px 14px;border-radius:10px;background:color-mix(in srgb,currentColor 8%,transparent);border:1px solid color-mix(in srgb,currentColor 12%,transparent);white-space:pre-wrap;overflow-wrap:anywhere;line-height:1.5}
        .text-md .md-code>pre{grid-area:1/1;min-width:0;margin-bottom:.7em}
        .text-md pre code{padding:0;border-radius:0;background:none}
        .text-md .md-copy{grid-area:1/1;justify-self:end;align-self:start;position:sticky;top:6px;margin:6px 6px 16.5px 0;display:flex;align-items:center;justify-content:center;width:30px;height:30px;border-radius:8px;background:color-mix(in srgb,currentColor 12%,transparent);color:inherit;opacity:.75;text-decoration:none;font:16px/1 F7;font-feature-settings:'liga';-webkit-user-select:none}
        .text-md blockquote{margin:0 0 .7em;padding:.1em 0 .1em .85em;border-left:3px solid color-mix(in srgb,currentColor 35%,transparent);color:color-mix(in srgb,currentColor 75%,transparent)}
        .text-md hr{height:1px;margin:1em 0;border:0;background:color-mix(in srgb,currentColor 22%,transparent)}
        .text-md a{color:inherit;text-decoration:underline;text-underline-offset:2px}
        .text-md .md-scroll{overflow-x:auto;margin:0 0 .7em}
        .text-md table{border-collapse:collapse}
        .text-md :is(th,td){padding:6px 10px;border:1px solid color-mix(in srgb,currentColor 18%,transparent);text-align:left}
        </style><body>\(body)\(note)
        """
    }
    /// The icon font, for the copy buttons.
    private static let fontFace: String = {
        guard let u = Bundle.main.url(forResource: "Framework7Icons-Regular", withExtension: "ttf"), let d = try? Data(contentsOf: u) else { return "" }
        return "@font-face{font-family:F7;src:url(data:font/ttf;base64,\(d.base64EncodedString()))}"
    }()
}

/// A text file in the panel: its page is made once, when the file or the colours change.
struct TextStage: View {
    let file: PreviewFile
    let text: String
    let cut: Bool
    let copied: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var page: (key: String, html: String)?
    /// A large file takes a second or two to be made into a page.
    @State private var slow = false
    var body: some View {
        let key = "\(file.id)|\(file.name)|\(scheme)"
        Group {
            if let page { DocumentView(html: page.html, key: page.key, copied: copied) }
            else if slow { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else { Color.clear }
        }
        .task(id: key) {
            let h = await TextPage.html(file, text, cut: cut, dark: scheme == .dark)
            if !Task.isCancelled { page = (key, h) }
        }
        .task { try? await Task.sleep(for: .milliseconds(300)); slow = true }
    }
}

/// A page of our own making with scripts off; a link opens outside, a code block copies.
struct DocumentView: UIViewRepresentable {
    let html: String
    let key: String
    let copied: (String) -> Void

    func makeCoordinator() -> Guide { Guide() }
    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView(frame: .zero, configuration: .alone(scripts: false))
        wv.isOpaque = false; wv.backgroundColor = .clear; wv.scrollView.backgroundColor = .clear
        wv.allowsLinkPreview = false
        wv.navigationDelegate = context.coordinator
        return wv
    }
    func updateUIView(_ wv: WKWebView, context: Context) {
        context.coordinator.copied = copied
        guard context.coordinator.key != key else { return }
        context.coordinator.key = key
        context.coordinator.loads = 1
        wv.loadHTMLString(html, baseURL: nil)
    }

    final class Guide: NSObject, WKNavigationDelegate {
        var key = "", loads = 0
        var copied: (String) -> Void = { _ in }
        func webView(_ wv: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            if loads > 0, a.navigationType == .other, a.request.url?.absoluteString == "about:blank" { loads -= 1; return .allow }
            guard a.navigationType == .linkActivated, let url = a.request.url else { return .cancel }
            if url.scheme == RichText.copyScheme { if let t = RichText.copied(url) { copied(t) } }
            else if let out = MD.link(url.absoluteString) { await UIApplication.shared.open(out) }
            return .cancel
        }
    }
}

// MARK: an .html file as a page

/// Someone's own page: its scripts may run, with no origin, nothing kept and nothing fetched
/// (the server's own header for it, ccAgentRoutes PAGE_CSP), and it goes nowhere else.
struct PageView: UIViewRepresentable {
    let data: Data
    let key: String
    static let policy = "sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; form-action 'none'; base-uri 'none'; webrtc 'block'"
    static let scheme = "ccagent-page"
    /// Before anything in the page runs, in every frame. WebRTC passes by the policy and the rules:
    /// taken away. A link for a new window has WebKit open a line before anyone is asked: no link
    /// but a jump within the page does anything, whoever clicks it.
    static let closed = """
    (() => {
      for (const n of ['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','RTCIceTransport','WebTransport']) { try { Object.defineProperty(window, n, { value: undefined, writable: false, configurable: false }) } catch {} }
      const call = Reflect.apply, path = Event.prototype.composedPath, prevent = Event.prototype.preventDefault, get = Element.prototype.getAttribute, set = Element.prototype.setAttribute, root = Node.prototype.getRootNode, add = EventTarget.prototype.addEventListener, E = Element;
      const stop = e => {
        const p = call(path, e, []);
        for (let i = 0; i < p.length; i++) {
          const n = p[i];
          if (!(n instanceof E) || (n.localName !== 'a' && n.localName !== 'area')) continue;
          const h = call(get, n, ['href']) ?? call(get, n, ['xlink:href']);
          // An event that cannot be prevented still meets the page's policy, in its own frame.
          if (h !== null && h[0] !== '#') { call(set, n, ['target', '_self']); call(prevent, e, []); return }
        }
      };
      const watch = t => { call(add, t, ['click', stop, true]); call(add, t, ['auxclick', stop, true]) };
      watch(window);
      const before = (o, k) => { const was = o[k]; Object.defineProperty(o, k, { configurable: false, writable: false, value: function (...a) { if (this instanceof Node) watch(call(root, this, [])); return call(was, this, a) } }) };
      before(HTMLElement.prototype, 'click'); before(EventTarget.prototype, 'dispatchEvent');
      const shadow = Element.prototype.attachShadow;
      Object.defineProperty(Element.prototype, 'attachShadow', { configurable: false, writable: false, value: function (...a) { const r = call(shadow, this, a); watch(r); return r } });
    })()
    """
    /// The page stands in a frame, as on the web: a link in it is refused by this policy, where one
    /// in a page of its own has WebKit open a line to the place before anyone is asked.
    static let around = "default-src 'none'; frame-src ccagent-page:; style-src 'unsafe-inline'"
    static let frame = "<!doctype html><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><style>html,body{margin:0;height:100%;overflow:hidden;background:#fff}iframe{display:block;border:0;width:100%;height:100%}</style><iframe sandbox=\"allow-scripts\" src=\"ccagent-page://page/file\"></iframe>"

    func makeCoordinator() -> Keeper { Keeper(data) }
    func makeUIView(context: Context) -> WKWebView { Self.view(context.coordinator) }
    func updateUIView(_ wv: WKWebView, context: Context) {}

    static func view(_ keeper: Keeper) -> WKWebView {
        let c = WKWebViewConfiguration.alone(scripts: true)
        c.setURLSchemeHandler(keeper, forURLScheme: scheme)
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.userContentController.addUserScript(WKUserScript(source: Self.closed, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        let wv = WKWebView(frame: .zero, configuration: c)
        wv.allowsLinkPreview = false
        wv.navigationDelegate = keeper
        keeper.open(wv)
        return wv
    }

    final class Keeper: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
        private let data: Data
        private var opened: Set<URL> = []
        /// The frame it is shown in (the tests look into it).
        private(set) var frame: WKFrameInfo?
        init(_ d: Data) { data = d }
        private let address = URL(string: PageView.scheme + "://page/")!, file = URL(string: PageView.scheme + "://page/file")!
        /// Every request out is refused as well, whatever the page's policy let by; with no such
        /// rule the page is not shown.
        func open(_ wv: WKWebView) {
            // One rule each: their patterns have no alternatives.
            let rules = "[" + ["^https?://", "^wss?://", "^ftp://"].map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"# }.joined(separator: ",") + "]"
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "ccagent-page", encodedContentRuleList: rules) { [weak self, weak wv] list, _ in
                guard let self, let wv, let list else { return }
                wv.configuration.userContentController.add(list)
                wv.load(URLRequest(url: self.address))
            }
        }
        func webView(_ wv: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let u = a.request.url, let at = a.targetFrame else { return .cancel }
            if u == (at.isMainFrame ? address : file), opened.insert(u).inserted { if u == file { frame = at }; return .allow }
            // A jump within the page is no way out.
            if !at.isMainFrame, u.fragment != nil, u.scheme == PageView.scheme, u.host == "page", u.path == file.path, u.query == nil { return .allow }
            return .cancel
        }
        func webView(_ wv: WKWebView, start task: any WKURLSchemeTask) {
            guard let u = task.request.url, u == address || u == file, let r = HTTPURLResponse(url: u, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": u == file ? PageView.policy : PageView.around, "Cache-Control": "no-store", "X-DNS-Prefetch-Control": "off"]) else {
                task.didFailWithError(URLError(.unsupportedURL)); return
            }
            task.didReceive(r); task.didReceive(u == file ? data : Data(PageView.frame.utf8)); task.didFinish()
        }
        func webView(_ wv: WKWebView, stop task: any WKURLSchemeTask) {}
    }
}

// MARK: sound and video

/// The browser's own player, as the web page has it: what it plays and how it looks are the same.
struct MediaView: UIViewRepresentable {
    nonisolated static let folderPrefix = "player-"
    /// This run's own, never taken for left ones.
    nonisolated static let thisRun = folderPrefix + UUID().uuidString + "-"
    let url: URL
    let video: Bool
    var size: (CGSize) -> Void = { _ in }
    var failed: () -> Void

    func makeCoordinator() -> Hub { Hub(self) }
    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration.alone(scripts: true)
        c.allowsAirPlayForMediaPlayback = true
        c.preferences.isElementFullscreenEnabled = true
        c.userContentController.add(context.coordinator, name: "media")
        let wv = WKWebView(frame: .zero, configuration: c)
        wv.isOpaque = false; wv.backgroundColor = .clear; wv.scrollView.backgroundColor = .clear
        wv.scrollView.isScrollEnabled = false
        wv.allowsLinkPreview = false
        wv.navigationDelegate = context.coordinator
        context.coordinator.open(wv)
        return wv
    }
    func updateUIView(_ wv: WKWebView, context: Context) { context.coordinator.parent = self }
    static func dismantleUIView(_ wv: WKWebView, coordinator: Hub) {
        wv.configuration.userContentController.removeScriptMessageHandler(forName: "media")
        wv.stopLoading()
        wv.loadHTMLString("", baseURL: nil)
        coordinator.clear()
    }

    final class Hub: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: MediaView
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(MediaView.thisRun + UUID().uuidString, isDirectory: true)
        private var opened = false
        init(_ p: MediaView) { parent = p }
        /// The file by a name of ours beside a page of ours, in a folder that holds nothing else.
        func open(_ wv: WKWebView) {
            let ext = parent.url.pathExtension.lowercased()
            let name = "media." + (ext.range(of: "^[a-z0-9]{1,5}$", options: .regularExpression) == nil ? "bin" : ext == "mov" ? "mp4" : ext)
            let tag = parent.video ? "video" : "audio"
            let page = """
            <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src file:; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
            <style>:root{color-scheme:light dark}html,body{margin:0;height:100%;overflow:hidden;background:transparent}audio,video{display:block;width:100%;height:100%}</style>
            <\(tag) id="m" src="\(name)" controls autoplay playsinline preload="auto"></\(tag)>
            <script>const m=document.getElementById('m'),say=o=>webkit.messageHandlers.media.postMessage(o);m.onerror=()=>say({failed:1});m.onloadedmetadata=()=>{if(m.videoWidth)say({w:m.videoWidth,h:m.videoHeight})}</script>
            """
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                do { try fm.linkItem(at: parent.url, to: folder.appendingPathComponent(name)) } catch { try fm.copyItem(at: parent.url, to: folder.appendingPathComponent(name)) }
                let index = folder.appendingPathComponent("player.html")
                try Data(page.utf8).write(to: index)
                wv.loadFileURL(index, allowingReadAccessTo: folder)
            } catch { DispatchQueue.main.async { self.parent.failed() } }
        }
        func clear() { try? FileManager.default.removeItem(at: folder) }
        func webView(_ wv: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard !opened, a.request.url?.lastPathComponent == "player.html" else { return .cancel }
            opened = true
            return .allow
        }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let o = m.body as? [String: Any] else { return }
            if o["failed"] != nil { parent.failed() }
            if let w = o["w"] as? Double, let h = o["h"] as? Double, w > 0, h > 0 { parent.size(CGSize(width: w, height: h)) }
        }
    }
}

/// A large video played as it arrives, with the session it needs.
struct StreamedVideo: UIViewControllerRepresentable {
    let url: URL
    let client: APIClient
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.queryItems = [URLQueryItem(name: "as", value: "video")]
        let u = parts?.url ?? url
        let cookies = client.cookies.cookies(for: u) ?? []
        let asset = AVURLAsset(url: u, options: [AVURLAssetHTTPCookiesKey: cookies, AVURLAssetHTTPUserAgentKey: client.userAgent])
        let vc = AVPlayerViewController()
        vc.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        vc.player?.play()
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: ()) { vc.player?.pause(); vc.player = nil }
}
