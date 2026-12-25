import Foundation
import Observation

/// One terminal's line to the server (TerminalPane.vue connect): /terminal/<agent>[/sh/<n>] or
/// /terminal/host/<machine>/<n>, with the session cookie and Origin as the page's own socket
/// has. {type:'input'|'resize'} out, {type:'data'|'error'} in. A line that closes is tried again
/// with the page's back-off (terminalRetry.js); one silent for 40 s is attached again.
@MainActor @Observable
final class TerminalSocket: NSObject {
    /// The status line's words, as the page writes them (translated when shown).
    private(set) var status = "正在附接終端…"
    private(set) var open = false
    /// Takes input now: the line open and attached (a refusal the server sent leaves it open).
    var ready: Bool { open && status == "終端已連線" }
    /// Counts the times the line came up: input meant for one that has gone is not sent on the next.
    private(set) var line = 0
    /// Where the screen's bytes go, and the screen cleared for a new attach.
    @ObservationIgnored var onData: ((String) -> Void)?
    @ObservationIgnored var onReset: (() -> Void)?
    /// Asked for the terminal's size once the line is up.
    @ObservationIgnored var currentSize: (() -> (cols: Int, rows: Int)?)?

    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let path: String
    @ObservationIgnored private let hostTerminal: Bool
    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var openedAt: Date?
    @ObservationIgnored private var refused = false
    @ObservationIgnored private var failed = false
    @ObservationIgnored private var lastHeard = Date()
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var disposed = false
    @ObservationIgnored private var background = false
    /// When the line now being made was asked for; nil once it is up, has closed or was let go.
    @ObservationIgnored private var began: Date?

    /// How long a line being made is left to come up before coming back in front makes another.
    static let comingUp: Double = 10
    static let delays: [Double] = [1, 2, 4, 8, 15]
    static let maxAttempts = 8

    /// path: "terminal/<agent>", "terminal/<agent>/sh/<n>" or "terminal/host/<machine>/<n>".
    init(client: APIClient, path: String) {
        self.client = client
        self.path = path
        self.hostTerminal = path.hasPrefix("terminal/host/")
    }

    // MARK: what the pane calls

    /// Also after close(): the same pane seen again attaches again.
    func start() {
        disposed = false
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !self.disposed else { return }
                if !self.background, self.task != nil, self.open, Date().timeIntervalSince(self.lastHeard) >= 40 { self.connect() }
            }
        }
        connect(manual: true)
    }

    /// The reattach button: the budget starts over.
    func connect(manual: Bool = false) {
        guard !disposed else { return }
        if manual { retries = 0 }
        let old = task
        task = nil
        old?.cancel(with: .goingAway, reason: nil)
        session?.finishTasksAndInvalidate()
        retryTask?.cancel(); retryTask = nil
        openedAt = nil; failed = false; open = false
        onReset?()
        status = "正在附接終端…"
        lastHeard = Date()
        guard let cookie = client.sessionCookie else { status = hostTerminal ? "附接失敗，請確認登入與連線" : "附接失敗，請確認登入與 Claude 狀態"; return }
        var req = URLRequest(url: client.config.webSocketBase.appending(path: path))
        req.setValue(client.config.origin, forHTTPHeaderField: "Origin")
        req.setValue("session_id=\(cookie)", forHTTPHeaderField: "Cookie")
        req.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        // Its own memory-only jar: the cookie is set on the request from the Keychain-backed client.
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
        session = s
        let t = s.webSocketTask(with: req)
        t.maximumMessageSize = 4 << 20
        task = t
        began = Date()
        t.resume()
        receive(t)
    }

    func send(_ data: String) {
        guard open, !data.isEmpty else { return }
        sendJSON(["type": "input", "data": data])
    }

    /// Each part in turn on line `on` (as `line` was when it was asked), only while that line is
    /// still up and attached. sent: every part went out; notSent: none did (the line had gone);
    /// unsure: the line went while they were going out.
    func deliver(_ parts: [String], on want: Int) async -> TerminalDelivery {
        guard ready, line == want, let t = task else { return .notSent }
        var went = 0
        for d in parts where !d.isEmpty {
            // Each part only while the same line is still up (the next part, Enter, never goes on another).
            guard ready, line == want, task === t else { return went == 0 ? .notSent : .unsure }
            guard let s = try? JSONSerialization.data(withJSONObject: ["type": "input", "data": d]).utf8 else { return went == 0 ? .notSent : .unsure }
            let failed: Bool = await withCheckedContinuation { done in t.send(.string(s)) { e in done.resume(returning: e != nil) } }
            // The first part refused: nothing went (no Enter after it). A later one: some did.
            if failed { return went == 0 ? .notSent : .unsure }
            went += 1
        }
        return .sent
    }

    func resize(cols: Int, rows: Int) {
        guard open else { return }
        sendJSON(["type": "resize", "cols": cols, "rows": rows])
    }

    /// The app put away: the line is let go (TerminalPane.vue onVisible on a phone).
    func wentBackground() {
        background = true
        let old = task
        task = nil; open = false; began = nil
        status = "終端已離線"
        retryTask?.cancel(); retryTask = nil
        old?.cancel(with: .goingAway, reason: nil)
    }

    /// Back in front: attached again, the budget kept for a line that was refused.
    func cameForward() {
        background = false
        if !refused { retries = 0 }
        // A line still coming up is left to: another one would only drop it for a second handshake
        // (the page shown as the app comes in front is both started and told it is in front).
        // One that has taken too long is made again, as before.
        if task != nil, !open, let began, Date().timeIntervalSince(began) < Self.comingUp { return }
        if task == nil || !open || Date().timeIntervalSince(lastHeard) >= 40 { connect() }
    }

    func close() {
        disposed = true
        watchdog?.cancel(); retryTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil; open = false; began = nil
        status = "終端已離線"
        session?.invalidateAndCancel()
    }

    // MARK: the line

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, t === self.task else { return }
                switch result {
                case .failure:
                    self.failed = self.openedAt == nil
                    self.closed(t)
                case .success(let msg):
                    self.lastHeard = Date()
                    if case .string(let s) = msg { self.handle(s) }
                    self.receive(t)
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let type = obj["type"] as? String else { return }
        if type == "data", let d = obj["data"] as? String { onData?(d) }
        else if type == "error", let m = obj["message"] as? String { status = m }
    }

    fileprivate func opened(_ t: URLSessionWebSocketTask) {
        guard t === task else { return }
        openedAt = Date(); open = true; began = nil
        line += 1
        status = "終端已連線"
        lastHeard = Date()
        if let s = currentSize?() { resize(cols: s.cols, rows: s.rows) }
    }

    fileprivate func closed(_ t: URLSessionWebSocketTask) {
        guard t === task else { return }
        task = nil; open = false; began = nil
        refused = openedAt == nil
        if let at = openedAt, Date().timeIntervalSince(at) > 5 { retries = 0 }
        let reason = refused || failed ? (hostTerminal ? "附接失敗，請確認登入與連線" : "附接失敗，請確認登入與 Claude 狀態") : "終端已離線"
        scheduleRetry(reason)
    }

    private func scheduleRetry(_ reason: String) {
        guard !disposed, !background, retryTask == nil else { return }
        guard retries < Self.maxAttempts else { status = reason + "，可重新附接"; return }
        let delay = Self.delays[min(retries, Self.delays.count - 1)]
        retries += 1
        status = reason + "，正在重新連線…"
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, !self.disposed, !self.background else { return }
            self.retryTask = nil
            self.connect()
        }
    }

    private func sendJSON(_ obj: [String: Any]) {
        guard let task, let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
        task.send(.string(s)) { _ in }
    }
}

extension TerminalSocket: URLSessionWebSocketDelegate {
    /// The upgrade is never followed to another address: the session cookie goes with it.
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        Task { @MainActor in self.opened(webSocketTask) }
    }
    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        Task { @MainActor in self.closed(webSocketTask) }
    }
}

/// The status line's words in the app's language: agent-i18n.js's whole sentences.
func terminalStatusText(_ s: String) -> String {
    let english: [String: String] = [
        "正在附接終端…": "Attaching terminal…",
        "終端已連線": "Terminal connected",
        "終端已離線": "Terminal disconnected",
        "終端已離線，可重新附接": "Terminal disconnected. You can reattach.",
        "終端已離線，正在重新連線…": "Terminal disconnected. Reconnecting…",
        "附接失敗，請確認登入與連線，正在重新連線…": "Attachment failed. Check your sign-in and connection. Reconnecting…",
        "附接失敗，請確認登入與連線，可重新附接": "Attachment failed. Check your sign-in and connection. You can attach again.",
        "附接失敗，請確認登入與 Claude 狀態，正在重新連線…": "Attachment failed. Check your login and Claude status. Reconnecting…",
        "附接失敗，請確認登入與 Claude 狀態，可重新附接": "Attachment failed. Check your login and Claude status. You can reattach.",
    ]
    guard L.english else { return s }
    return english[s] ?? s
}

/// How input given to a terminal line went.
enum TerminalDelivery: Equatable { case sent, notSent, unsure }

private extension Data { var utf8: String? { String(data: self, encoding: .utf8) } }
