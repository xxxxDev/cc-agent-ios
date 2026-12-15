import Foundation

/// The /live doorbell: the server says something changed, the app refetches.
/// Handshake needs Origin and the session cookie (no Bearer); see server/liveUpdates.js.
@MainActor
final class LiveSocket: NSObject {
    enum Event: Sendable { case changed, version(String), signedOut, connected(String?) }

    private let client: APIClient
    private var task: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var attempt = 0
    private var lastHeard = Date()
    private var watchdog: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var running = false
    private var viewing: String?
    private var lastSentAt: [Date] = []
    var onEvent: ((Event) -> Void)?
    private(set) var isConnected = false

    init(client: APIClient) { self.client = client }

    func start() {
        guard !running else { return }
        running = true
        connect()
    }

    func stop() {
        running = false
        watchdog?.cancel(); reconnectTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        isConnected = false
    }

    func view(_ id: String?) {
        viewing = id
        sendJSON(["type": "view", "id": id as Any? ?? NSNull(), "onScreen": true])
    }

    private func connect() {
        guard running, let cookie = client.sessionCookie else { return }
        var req = URLRequest(url: client.config.webSocketBase.appending(path: "live"))
        req.setValue(client.config.origin, forHTTPHeaderField: "Origin")
        req.setValue("session_id=\(cookie)", forHTTPHeaderField: "Cookie")
        req.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        // Its own memory-only jar: the cookie is set on the request from the Keychain-backed client.
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
        urlSession = s
        let t = s.webSocketTask(with: req)
        t.maximumMessageSize = 1 << 20
        task = t
        t.resume()
        lastHeard = Date()
        receive(t)
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.running else { return }
                if Date().timeIntervalSince(self.lastHeard) > 30 { self.reconnect() ; return }
            }
        }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, t === self.task else { return }
                switch result {
                case .failure: self.closed(code: t.closeCode.rawValue)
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
        switch type {
        case "hello":
            attempt = 0; isConnected = true
            onEvent?(.connected(obj["buildId"] as? String))
            sendJSON(["type": "presence", "hidden": false, "present": true, "active": true, "device": "ios-app"])
            if let v = viewing { sendJSON(["type": "view", "id": v, "onScreen": true]) }
            onEvent?(.changed)
        case "changed": onEvent?(.changed)
        case "version": if let b = obj["buildId"] as? String { onEvent?(.version(b)) }
        default: break
        }
    }

    private func closed(code: Int) {
        isConnected = false
        if code == 4401 { running = false; onEvent?(.signedOut); return }
        reconnect()
    }

    private func reconnect() {
        task?.cancel(with: .goingAway, reason: nil); task = nil; isConnected = false
        guard running else { return }
        let delay = min(15.0, pow(2.0, Double(attempt)))
        attempt += 1
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.running, !Task.isCancelled else { return }
            self.connect()
        }
    }

    /// At most 5 messages a second reach the server (liveUpdates.js:23); stay well under.
    private func sendJSON(_ obj: [String: Any]) {
        guard let task, let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
        let now = Date()
        lastSentAt = lastSentAt.filter { now.timeIntervalSince($0) < 1 }
        guard lastSentAt.count < 3 else { return }
        lastSentAt.append(now)
        task.send(.string(s)) { _ in }
    }
}

extension LiveSocket: URLSessionWebSocketDelegate {
    /// The upgrade is never followed to another address: the session cookie goes with it.
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        Task { @MainActor in if webSocketTask === self.task { self.closed(code: closeCode.rawValue) } }
    }
}
