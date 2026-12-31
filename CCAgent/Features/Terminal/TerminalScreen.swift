import SwiftUI
import WebKit
import UniformTypeIdentifiers
import ObjectiveC

/// The terminal's screen: xterm.js (the PWA's own, bundled: Resources/Terminal) in a web view
/// that reaches nothing outside. The app's TerminalSocket feeds it; what is typed comes back.
@MainActor @Observable
final class TerminalScreen: NSObject, WKScriptMessageHandler {
    /// Whether the terminal's text field has the keyboard.
    private(set) var focused = false
    private(set) var background = Color(hex: 0x121212)
    @ObservationIgnored private(set) var size: (cols: Int, rows: Int)?
    @ObservationIgnored var onInput: ((String) -> Void)?
    @ObservationIgnored var onFiles: (([URL]) -> Void)?
    /// One of the pasted files could not be kept (its name).
    @ObservationIgnored var onFilesUnread: (() -> Void)?
    /// Whether a file pasted here goes to the terminal (an agent's).
    @ObservationIgnored var takesFiles = false { didSet { if ready, takesFiles != oldValue { call("cc.files(on)", ["on": takesFiles]) } } }
    @ObservationIgnored var onSize: ((Int, Int) -> Void)?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var queued: [String] = []
    @ObservationIgnored private var theme: JSONValue?
    @ObservationIgnored private var claude = false
    @ObservationIgnored let webView: WKWebView
    /// Files dragged onto the terminal: taken on the web view itself, the page's own drop gone.
    @ObservationIgnored let drops = TerminalDropTarget()

    init(claude: Bool) {
        TerminalKeyboard.allowFocusFromApp()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = false
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = UIColor(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255, alpha: 1)
        wv.scrollView.backgroundColor = wv.backgroundColor
        wv.scrollView.isScrollEnabled = false
        wv.scrollView.bounces = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.allowsLinkPreview = false
        webView = wv
        self.claude = claude
        super.init()
        config.userContentController.add(WeakHandler(self), name: "term")
        if let page = Bundle.main.url(forResource: "terminal", withExtension: "html") {
            wv.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        TerminalKeyboard.hideAccessoryBar(in: wv)
        wv.addInteraction(UIDropInteraction(delegate: drops))
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let type = m["type"] as? String else { return }
        switch type {
        case "ready":
            ready = true
            if let c = m["cols"] as? Int, let r = m["rows"] as? Int { size = (c, r) }
            call("cc.claude(on)", ["on": claude])
            call("cc.files(on)", ["on": takesFiles])
            // A file dragged here is the app's, not the page's.
            for v in webView.scrollView.subviews { for i in v.interactions where i is UIDropInteraction { v.removeInteraction(i) } }
            if let theme { applyTheme(theme) }
            for d in queued { call("cc.write(d)", ["d": d]) }
            queued = []
        case "input": if let d = m["data"] as? String { onInput?(d) }
        case "size":
            if let c = m["cols"] as? Int, let r = m["rows"] as? Int { size = (c, r); onSize?(c, r) }
        case "files":
            guard takesFiles else { break }
            let given = m["files"] as? [[String: Any]] ?? []
            let urls = given.compactMap { f -> URL? in
                guard let b = (f["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return nil }
                return TempCopy.write(b, name: f["name"] as? String ?? "file")
            }
            if urls.count < given.count { onFilesUnread?() }
            if !urls.isEmpty { onFiles?(urls) }
        case "focus": focused = m["on"] as? Bool ?? false
        default: break
        }
    }

    func write(_ data: String) {
        guard ready else { queued.append(data); return }
        call("cc.write(d)", ["d": data])
    }
    func reset() { queued = []; if ready { call("cc.reset()", [:]) } }
    func paste(_ text: String, enter: Bool = false) { call("cc.paste(t, e)", ["t": text, "e": enter]) }
    /// What a paste of `text` sends, as the page makes it; nil when the page cannot say.
    func pasteData(_ text: String) async -> String? {
        guard ready else { return nil }
        return try? await webView.callAsyncJavaScript("return cc.pasteData(t)", arguments: ["t": text], in: nil, contentWorld: .page) as? String
    }
    func focus() { call("cc.focus()", [:]) }
    func blur() { call("cc.blur()", [:]) }
    func refresh() { call("cc.refresh()", [:]) }

    /// The computer's own colours ({theme, fontSize} from /preferences/terminal-theme), or
    /// CC Agent's when nil.
    func applyTheme(_ t: JSONValue?) {
        theme = t ?? .null
        guard ready else { return }
        let any: Any = t?.any ?? NSNull()
        Task {
            let bg = try? await webView.callAsyncJavaScript("return cc.theme(t)", arguments: ["t": any], in: nil, contentWorld: .page) as? String
            if let bg, let c = Color(css: bg) { background = c; webView.backgroundColor = UIColor(c) }
        }
    }

    private func call(_ js: String, _ args: [String: Any]) {
        webView.callAsyncJavaScript(js, arguments: args, in: nil, in: .page) { _ in }
    }

    /// The handler holds the screen weakly: the content controller keeps its handlers.
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: TerminalScreen?
        init(_ t: TerminalScreen) { target = t }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { target?.userContentController(c, didReceive: message) }
        }
    }
}

/// The terminal's drop target, on the web view: how many files are over it, and the files let go
/// of (as item providers, read by the one who takes them). Takes nothing while `take` is nil.
final class TerminalDropTarget: NSObject, UIDropInteractionDelegate {
    var count: (Int?) -> Void = { _ in }
    var take: (([NSItemProvider]) -> Void)?
    func dropInteraction(_ i: UIDropInteraction, canHandle s: UIDropSession) -> Bool {
        take != nil && s.hasItemsConforming(toTypeIdentifiers: [UTType.item.identifier])
    }
    func dropInteraction(_ i: UIDropInteraction, sessionDidEnter s: UIDropSession) { count(s.items.count) }
    func dropInteraction(_ i: UIDropInteraction, sessionDidUpdate s: UIDropSession) -> UIDropProposal { UIDropProposal(operation: .copy) }
    func dropInteraction(_ i: UIDropInteraction, sessionDidExit s: UIDropSession) { count(nil) }
    func dropInteraction(_ i: UIDropInteraction, sessionDidEnd s: UIDropSession) { count(nil) }
    func dropInteraction(_ i: UIDropInteraction, performDrop s: UIDropSession) {
        count(nil)
        take?(s.items.map(\.itemProvider))
    }
}

struct TerminalScreenView: UIViewRepresentable {
    let screen: TerminalScreen
    func makeUIView(context: Context) -> WKWebView { screen.webView }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

extension Color {
    /// "#rrggbb" or "#rgb" as the terminal theme writes its colours.
    init?(css: String) {
        var s = css.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("#") else { return nil }
        s.removeFirst()
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

/// Two things a web view's text field does differently from the PWA in Safari, put right for
/// the terminal: the app's keyboard button may give it the keyboard (Safari lets a tap's own
/// handler do that; a web view in an app wants a tap inside it), and no form bar (‹ › Done)
/// sits over the key row.
enum TerminalKeyboard {
    @MainActor private static var allowed = false

    /// WKContentView's focus hook told every focus is the user's own, as Capacitor and
    /// Cordova apps do for keyboardDisplayRequiresUserAction = false. Without the hook (a
    /// newer WebKit), the keyboard button does nothing and a tap on the terminal still works.
    @MainActor static func allowFocusFromApp() {
        guard !allowed, let cls = NSClassFromString("WKContentView") else { return }
        allowed = true
        let sel = sel_getUid("_elementDidFocus:userIsInteracting:blurPreviousNode:activityStateChanges:userObject:")
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        let original = method_getImplementation(method)
        typealias Fn = @convention(c) (AnyObject, Selector, UnsafeRawPointer?, Bool, Bool, UInt64, AnyObject?) -> Void
        let call = unsafeBitCast(original, to: Fn.self)
        let block: @convention(block) (AnyObject, UnsafeRawPointer?, Bool, Bool, UInt64, AnyObject?) -> Void = { me, info, _, blur, changes, obj in
            call(me, sel, info, true, blur, changes, obj)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    /// The web view's content view swapped for a subclass with no input accessory view, and no
    /// paste-by-drop: a file dropped on the terminal is the app's (its drop target around the page
    /// takes it). Without its own drop interaction the view, still saying it takes pastes, had
    /// UIKit hand the drop to pasteItemProviders:, which it does not have, and the app stopped.
    @MainActor static func hideAccessoryBar(in wv: WKWebView) {
        guard let content = wv.scrollView.subviews.first(where: { String(describing: type(of: $0)).hasPrefix("WKContent") }) else { return }
        let base: AnyClass = type(of: content)
        let name = "CCTerminalContentView"
        var cls: AnyClass? = NSClassFromString(name)
        if cls == nil, let made = objc_allocateClassPair(base, name, 0) {
            let block: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
            let sel = #selector(getter: UIResponder.inputAccessoryView)
            if let m = class_getInstanceMethod(UIView.self, sel) {
                class_addMethod(made, sel, imp_implementationWithBlock(block), method_getTypeEncoding(m))
            }
            let config = #selector(getter: UIResponder.pasteConfiguration)
            if let m = class_getInstanceMethod(UIResponder.self, config) {
                class_addMethod(made, config, imp_implementationWithBlock(block), method_getTypeEncoding(m))
            }
            let none: @convention(block) (AnyObject, AnyObject) -> Void = { _, _ in }
            let paste = #selector(UIResponder.paste(itemProviders:))
            if let m = class_getInstanceMethod(UIResponder.self, paste) {
                class_addMethod(made, paste, imp_implementationWithBlock(none), method_getTypeEncoding(m))
            }
            takeWords(made, base)
            objc_registerClassPair(made)
            cls = made
        }
        if let cls { object_setClass(content, cls) }
    }

    /// ⌘V, and the edit menu's own item: words copied are read here and given to the page to paste.
    /// Left to the web view they came empty, or not at all, now and then: the key itself is asked for
    /// ahead of the text system, which at times took it and passed nothing on. Pictures and files,
    /// and everything else asked of the view, go its way as before.
    @MainActor private static func takeWords(_ made: AnyClass, _ base: AnyClass) {
        typealias Can = @convention(c) (AnyObject, Selector, Selector, AnyObject?) -> Bool
        typealias Paste = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let can = #selector(UIResponder.canPerformAction(_:withSender:)), paste = #selector(UIResponderStandardEditActions.paste(_:))
        guard let c = class_getInstanceMethod(base, can), let p = class_getInstanceMethod(base, paste) else { return }
        let itsCan = unsafeBitCast(method_getImplementation(c), to: Can.self), itsPaste = unsafeBitCast(method_getImplementation(p), to: Paste.self)
        @MainActor func words() -> Bool {
            let b = UIPasteboard.general
            return b.hasStrings && !b.hasImages && !b.contains(pasteboardTypes: [UTType.fileURL.identifier])
        }
        let canNow: @convention(block) (AnyObject, Selector, AnyObject?) -> Bool = { v, a, s in
            (a == paste && MainActor.assumeIsolated { words() }) || itsCan(v, can, a, s)
        }
        let pasteNow: @convention(block) (AnyObject, AnyObject?) -> Void = { v, s in
            let taken = MainActor.assumeIsolated { () -> Bool in
                var up = v as? UIView
                while let x = up, !(x is WKWebView) { up = x.superview }
                guard let web = up as? WKWebView, words(), let t = UIPasteboard.general.string, !t.isEmpty else { return false }
                web.callAsyncJavaScript("cc.pasteWords(t)", arguments: ["t": t], in: nil, in: .page)
                return true
            }
            if !taken { itsPaste(v, paste, s) }
        }
        class_addMethod(made, can, imp_implementationWithBlock(canNow), method_getTypeEncoding(c))
        class_addMethod(made, paste, imp_implementationWithBlock(pasteNow), method_getTypeEncoding(p))
        typealias Keys = @convention(c) (AnyObject, Selector) -> NSArray?
        let keys = #selector(getter: UIResponder.keyCommands)
        guard let k = class_getInstanceMethod(base, keys) else { return }
        let itsKeys = unsafeBitCast(method_getImplementation(k), to: Keys.self)
        let commandV = UIKeyCommand(input: "v", modifierFlags: .command, action: paste)
        commandV.wantsPriorityOverSystemBehavior = true
        let keysNow: @convention(block) (AnyObject) -> NSArray = { v in ([commandV] + ((itsKeys(v, keys) as? [UIKeyCommand]) ?? [])) as NSArray }
        class_addMethod(made, keys, imp_implementationWithBlock(keysNow), method_getTypeEncoding(k))
    }
}
