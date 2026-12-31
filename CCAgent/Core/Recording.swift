import Observation
import SwiftUI
import UIKit

/// 錄製診斷 (keyboardDiagnostics.js), as the app can tell it: where things are while a person
/// touches, types and moves between boxes, kept in memory only, at most five minutes, for the
/// agent it was started from. Kinds of views only: no text, no identifiers, no network.
@MainActor @Observable final class Recording {
    static let shared = Recording()
    static let cap: TimeInterval = 5 * 60
    private static let units = "pt; boxes=[top,bottom,height]; window=[width,height]; safe=[top,bottom]; scroll=[offset,content height,inset bottom]"
    /// Enough for five minutes; the oldest go first past it.
    private static let most = 1000

    private(set) var active = false
    private(set) var agentId: String?
    private(set) var elapsed: TimeInterval = 0
    /// One JSON object each, in order.
    private(set) var rows: [String] = []
    private var placeholder = ""
    @ObservationIgnored private var started = Date()
    @ObservationIgnored private var last = ""
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var awakeUntil = Date.distantPast
    @ObservationIgnored private var seen: [NSObjectProtocol] = []
    @ObservationIgnored private var watches: [Watch] = []
    @ObservationIgnored private var keyboard: CGRect = .zero
    @ObservationIgnored private var badge: RecordingBadge?
    @ObservationIgnored private weak var app: AppState?

    /// What the report carries; empty when nothing was recorded.
    var trace: String { rows.isEmpty ? placeholder : Self.trace(rows, leftOut: 0) }
    static func trace(_ rows: [String], leftOut: Int) -> String {
        "{\n  \"units\": \"" + units + "\"," + (leftOut > 0 ? "\n  \"leftOut\": \"the oldest \(leftOut) samples, to fit the report\"," : "")
            + "\n  \"samples\": [\n    " + rows.joined(separator: ",\n    ") + "\n  ]\n}"
    }
    /// 0:23, 4:05.
    var clock: String { let s = Int(elapsed); return "\(s / 60):" + String(format: "%02d", s % 60) }

    func start(_ app: AppState, agentId: String) {
        stopWatching()
        self.app = app
        self.agentId = agentId
        started = Date(); elapsed = 0; rows = []; last = ""; placeholder = "Recording…"; keyboard = .zero
        active = true
        watch()
        badge = RecordingBadge { [weak self] in self?.ask() }
        badge?.show(label)
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.second() } }
        RunLoop.main.add(t, forMode: .common)
        tick = t
        wake()
    }
    /// Stopped: what was recorded stays, for 複製 and 回報 in 工程診斷資訊.
    func stop() {
        guard active else { return }
        stopWatching()
        active = false
        placeholder = "Nothing was recorded."
    }
    /// Signed out, or someone else signed in: one person's samples never go with the next one's report.
    func clear() {
        stopWatching()
        active = false; agentId = nil; elapsed = 0; rows = []; last = ""; placeholder = ""; app = nil
    }

    private var label: String { L.t("錄製中", "Recording") + " " + clock }

    private func second() {
        guard active else { return }
        elapsed = min(Self.cap, Date().timeIntervalSince(started))
        if elapsed >= Self.cap { stop(); return }
        // A window made since (an alert's, a picker's) is watched too.
        watchWindows()
        badge?.show(label)
    }

    // MARK: what happens

    private var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { !($0 is RecordingBadge.Pill) }
    }
    private var window: UIWindow? { windows.first { $0.isKeyWindow } ?? windows.first }

    private func watch() {
        watchWindows()
        func on(_ name: Notification.Name, _ kind: String, keyboard: Bool = false) {
            seen.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                let frame = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                let target = n.object as? UIView
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let frame, keyboard { self.keyboard = frame }
                    self.note(kind, target, extra: keyboard ? ["keyboard": frame.map { Self.box($0) } ?? []] : [:])
                    self.wake()
                }
            })
        }
        on(UIResponder.keyboardWillShowNotification, "keyboard-will-show", keyboard: true)
        on(UIResponder.keyboardDidShowNotification, "keyboard-did-show", keyboard: true)
        on(UIResponder.keyboardWillChangeFrameNotification, "keyboard-will-change", keyboard: true)
        on(UIResponder.keyboardWillHideNotification, "keyboard-will-hide", keyboard: true)
        on(UIResponder.keyboardDidHideNotification, "keyboard-did-hide", keyboard: true)
        on(UITextField.textDidBeginEditingNotification, "focusin")
        on(UITextField.textDidEndEditingNotification, "focusout")
        on(UITextView.textDidBeginEditingNotification, "focusin")
        on(UITextView.textDidEndEditingNotification, "focusout")
        on(UIApplication.didBecomeActiveNotification, "app-active")
        on(UIApplication.willResignActiveNotification, "app-inactive")
        on(UIApplication.didEnterBackgroundNotification, "app-background")
    }
    private func watchWindows() {
        watches.removeAll { $0.view == nil }
        for w in windows where !watches.contains(where: { $0.view === w }) {
            let r = Watch()
            r.touched = { [weak self] kind, v in self?.note(kind, v); self?.wake() }
            w.addGestureRecognizer(r)
            watches.append(r)
        }
    }
    private func stopWatching() {
        tick?.invalidate(); tick = nil
        link?.invalidate(); link = nil
        seen.forEach { NotificationCenter.default.removeObserver($0) }; seen = []
        watches.forEach { $0.view?.removeGestureRecognizer($0) }; watches = []
        badge?.hide(); badge = nil
    }

    private var ms: Int { Int(Date().timeIntervalSince(started) * 1000) }
    private static func round(_ n: CGFloat) -> Double { n.isFinite ? (Double(n) * 10).rounded() / 10 : 0 }
    private static func box(_ r: CGRect) -> [Double] { [round(r.minY), round(r.maxY), round(r.height)] }
    private static func kind(_ v: AnyObject?) -> String { v.map { String(describing: type(of: $0)).components(separatedBy: "<")[0] } ?? "-" }

    private func add(_ row: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), let s = String(data: d, encoding: .utf8) else { return }
        rows.append(s)
        if rows.count > Self.most { rows.removeFirst() }
    }
    private func note(_ kind: String, _ target: UIView?, extra: [String: Any] = [:]) {
        guard active else { return }
        add(["ms": ms, "event": kind, "target": Self.kind(target), "active": Self.kind(Self.responder(window))].merging(extra) { $1 })
    }

    // MARK: where things are, for two seconds after something happened

    private func wake() {
        guard active else { return }
        awakeUntil = Date().addingTimeInterval(2)
        guard link == nil else { return }
        let l = CADisplayLink(target: Frame { [weak self] in self?.sample() }, selector: #selector(Frame.run))
        l.preferredFrameRateRange = .init(minimum: 10, maximum: 30)
        l.add(to: .main, forMode: .common)
        link = l
    }
    private func sample() {
        guard active, Date() < awakeUntil, let window else { link?.invalidate(); link = nil; return }
        var row: [String: Any] = [
            "window": [Self.round(window.bounds.width), Self.round(window.bounds.height)],
            "safe": [Self.round(window.safeAreaInsets.top), Self.round(window.safeAreaInsets.bottom)],
            "keyboard": Self.box(keyboard),
        ]
        let r = Self.responder(window)
        if let r { row["editor"] = Self.box(r.convert(r.bounds, to: nil)) }
        if let c = Self.find(window, where: { $0 is ComposerTextView }) { row["composer"] = Self.box(c.convert(c.bounds, to: nil)) }
        if let s = Self.largestScroll(window) {
            row["scroll"] = [Self.round(s.contentOffset.y), Self.round(s.contentSize.height), Self.round(s.adjustedContentInset.bottom)]
            row["page"] = Self.box(s.convert(s.bounds, to: nil))
        }
        guard let d = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), let key = String(data: d, encoding: .utf8), key != last else { return }
        last = key
        row["ms"] = ms
        add(row)
    }
    private static func find(_ v: UIView, where hit: (UIView) -> Bool) -> UIView? {
        if hit(v) { return v }
        for s in v.subviews { if let f = find(s, where: hit) { return f } }
        return nil
    }
    private static func responder(_ v: UIView?) -> UIView? { v.flatMap { find($0) { $0.isFirstResponder } } }
    private static func largestScroll(_ v: UIView) -> UIScrollView? {
        var best: UIScrollView?
        func walk(_ v: UIView) {
            guard !v.isHidden, v.alpha > 0 else { return }
            if let s = v as? UIScrollView, !(s is UITextView), s.window != nil, s.bounds.width * s.bounds.height > (best.map { $0.bounds.width * $0.bounds.height } ?? 0) { best = s }
            v.subviews.forEach(walk)
        }
        walk(v)
        return best
    }
    private final class Frame: NSObject {
        let step: () -> Void
        init(_ step: @escaping () -> Void) { self.step = step }
        @objc func run() { step() }
    }
    /// Sees touches without taking part in them.
    private final class Watch: UIGestureRecognizer {
        var touched: (String, UIView?) -> Void = { _, _ in }
        init() { super.init(target: nil, action: nil); cancelsTouchesInView = false; delaysTouchesEnded = false }
        override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent) { touched("touchstart", t.first?.view) }
        override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent) { touched("touchend", t.first?.view); if e.touches(for: self)?.contains(where: { $0.phase != .ended && $0.phase != .cancelled }) != true { state = .failed } }
        override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent) { touched("touchcancel", t.first?.view); state = .failed }
        override func canPrevent(_ r: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by r: UIGestureRecognizer) -> Bool { false }
    }

    // MARK: the badge's question (RecordingBadge.vue)

    private func ask() {
        guard let top = Self.top(window) , !(top is UIAlertController) else { return }
        let a = UIAlertController(title: L.t("診斷錄製中", "Recording diagnostics"), message: L.t("要停止錄製並把診斷資訊送給管理員嗎？", "Stop recording and send the diagnostics to the admins?"), preferredStyle: .alert)
        a.addAction(UIAlertAction(title: L.t("停止並回報", "Stop and report"), style: .default) { [weak self] _ in Task { await self?.stopAndReport() } })
        a.addAction(UIAlertAction(title: L.t("只停止", "Stop only"), style: .default) { [weak self] _ in self?.stop() })
        a.addAction(UIAlertAction(title: L.t("繼續錄製", "Keep recording"), style: .cancel))
        top.present(a, animated: true)
    }
    private static func top(_ w: UIWindow?) -> UIViewController? {
        var c = w?.rootViewController
        while let p = c?.presentedViewController, !p.isBeingDismissed { c = p }
        return c
    }

    private func stopAndReport() async {
        guard let app, let id = agentId else { return }
        stop()
        // The report is one server's: read from it, sent to it and said while it is the one in
        // use. Signed out, someone else in, or another server being changed to meanwhile:
        // nothing more is read, sent or said.
        let who = app.user?.id, c = app.client
        func still() -> Bool { app.serves(c) && app.user?.id == who && agentId == id }
        guard still() else { return }
        guard let raw = try? await c.call("GET", "conversations/\(id)") else {
            if still() { offerCopy(id) }
            return
        }
        // Left while it was read: not even the token is asked for.
        guard still() else { return }
        // The token a first request waits for is waited for here; looked at once more after it.
        await c.ensureCSRF()
        guard still() else { return }
        do {
            try await DiagnosticsText.send(c, agentId: id, text: DiagnosticsText.text(raw))
            if still() { app.say(L.t("已回報給管理員", "Sent to the admins")) }
        } catch { if still() { say((error as? APIError)?.message ?? error.localizedDescription) } }
    }
    /// The agent is gone, or no longer this account's: nothing is sent; the text can be copied.
    private func offerCopy(_ id: String) {
        let text = DiagnosticsText.text(.object(["id": .string(id), "unavailable": .bool(true)]))
        let a = UIAlertController(title: L.t("回報診斷", "Report diagnostics"), message: L.t("這個 agent 已經無法取得，診斷資訊沒有送出。可以改為複製下來。", "This agent is no longer available, so the diagnostics were not sent. You can copy them instead."), preferredStyle: .alert)
        a.addAction(UIAlertAction(title: L.t("取消", "Cancel"), style: .cancel))
        a.addAction(UIAlertAction(title: L.t("複製診斷資訊", "Copy diagnostics"), style: .default) { [weak self] _ in
            UIPasteboard.general.string = text
            self?.app?.say(L.t("已複製", "Copied"))
        })
        Self.top(window)?.present(a, animated: true)
    }
    private func say(_ text: String) {
        let a = UIAlertController(title: "CC Agent", message: text, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: L.t("好", "OK"), style: .default))
        Self.top(window)?.present(a, animated: true)
    }
}

/// The red pill over every page and sheet while it records: a window of its own, no larger
/// than the pill, that never takes the keyboard.
@MainActor private final class RecordingBadge {
    final class Pill: UIWindow { override var canBecomeKey: Bool { false } }
    private var pill: Pill?
    private let button = UIButton(type: .custom)
    private let tap: () -> Void

    init(_ tap: @escaping () -> Void) {
        self.tap = tap
        button.backgroundColor = UIColor(Color(hex: 0xE5342B))
        button.layer.cornerRadius = 14
        button.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        button.setTitleColor(.white, for: .normal)
        button.accessibilityIdentifier = "recording.badge"
        button.addAction(UIAction { [weak self] _ in self?.tap() }, for: .touchUpInside)
    }

    func show(_ label: String) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) ?? pill?.windowScene,
              let main = scene.windows.first(where: { !($0 is Pill) }) else { return }
        if pill?.windowScene !== scene {
            hide()
            let w = Pill(windowScene: scene)
            w.windowLevel = .normal + 1
            let c = UIViewController()
            c.view.addSubview(button)
            w.rootViewController = c
            pill = w
        }
        button.setTitle("● " + label, for: .normal)
        button.accessibilityLabel = label
        let width = ceil(button.titleLabel?.intrinsicContentSize.width ?? 90) + 24
        let room = main.bounds.width, safe = main.safeAreaInsets
        let x = room >= 1024 ? room - 16 - safe.right - width : (room - width) / 2
        pill?.frame = CGRect(x: x, y: safe.top + 50, width: width, height: 28)
        button.frame = CGRect(x: 0, y: 0, width: width, height: 28)
        pill?.isHidden = false
    }
    func hide() { pill?.isHidden = true; pill = nil }
}

/// The text 工程診斷資訊 shows, copies and reports (diagnosticsText.js): chosen fields only,
/// never the account, memory, chat or credentials.
@MainActor enum DiagnosticsText {
    /// What the server takes; past it the oldest samples are left out, and the text says so.
    static let most = 512 * 1024

    static func text(_ raw: JSONValue, most: Int = most) -> String {
        let rows = Recording.shared.rows
        let full = assemble(raw, Recording.shared.trace)
        if full.utf8.count <= most { return full }
        var lo = 1, hi = rows.count
        func without(_ k: Int) -> String { assemble(raw, Recording.trace(Array(rows.dropFirst(k)), leftOut: k)) }
        while lo < hi {
            let mid = (lo + hi) / 2
            if without(mid).utf8.count <= most { hi = mid } else { lo = mid + 1 }
        }
        return without(lo)
    }

    private static func assemble(_ d: JSONValue, _ trace: String) -> String {
        func s(_ k: String) -> String { d[k]?.string ?? "undefined" }
        let gone = d["unavailable"]?.bool == true
        var lines = ["CC Agent", "Version: ios-\(build)", "Agent ID: \(s("id"))"]
        if gone { lines.append("Agent: no longer available to this account") } else {
            lines.append("Session ID: \(s("sessionId"))")
            let status = (try? JSONEncoder().encode(d)).flatMap { try? JSONDecoder().decode(Agent.self, from: $0) }?.state.label ?? ""
            lines += ["Generation: \(s("generation"))",
                      "Status: \(status) (\(s("phase")))",
                      "Compact: \(s("compactCount")) / \(d["threshold"]?.int.map(String.init) ?? "off (no automatic handoff)")",
                      "Configured model: \(s("model"))", "Configured effort: \(s("effort"))",
                      "Session model: \(d["sessionModel"]?.string ?? "legacy / unspecified")", "Session effort: \(d["sessionEffort"]?.string ?? "legacy / unspecified")"]
        }
        if !trace.isEmpty { lines += ["Recorded diagnostics:", trace] }
        if !gone {
            lines.append("Session history:")
            for run in d["runs"]?.array ?? [] {
                let sid = run["sessionId"]?.string ?? ""
                lines.append("  Generation \(run["number"]?.string ?? ""): \(sid)\(sid == d["sessionId"]?.string ? " (current)" : "")")
            }
        }
        return lines.joined(separator: "\n")
    }

    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    /// To the server it was read from, one time only and without waiting before it leaves
    /// (sent again by itself after a wait, or held up for the token, it could leave after
    /// another server was chosen): whoever asks has waited for the token and looked again.
    static func send(_ c: APIClient, agentId: String, text: String) async throws {
        _ = try await c.call("POST", "diagnostic-reports", json: ["conversationId": agentId, "text": text, "build": "ios-" + build], retries: 0, waits: false)
    }
}
