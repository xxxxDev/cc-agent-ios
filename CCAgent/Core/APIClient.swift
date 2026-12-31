import Foundation

/// What went wrong with a request, in the server's own words when it sent some.
struct APIError: Error, LocalizedError, Sendable {
    let status: Int
    let message: String
    let code: String?
    let retryAfter: TimeInterval?
    let body: Data?

    var errorDescription: String? { message }
    var isSignedOut: Bool { status == 401 }

    /// The system's own words, as the PWA shows the browser's (no prefix of ours).
    static func network(_ error: Error) -> APIError {
        APIError(status: 0, message: error.localizedDescription, code: nil, retryAfter: nil, body: nil)
    }
}

/// The server address the app talks to, and the Origin the server expects from it. There is
/// no default: the first start asks for the address of the person's own CC Agent.
struct ServerConfig: Sendable, Equatable {
    /// What the address field shows before anything is typed.
    static let placeholder = "https://cc-agent.example.com"
    let baseURL: URL

    enum AddressProblem: Error { case invalid, needsHTTPS }
    /// Hosts on this same device, the only ones reached over plain http (the session cookie and
    /// sign-in would otherwise cross the network unencrypted).
    static let loopback: Set<String> = ["localhost", "127.0.0.1"]

    /// An address as typed, as scheme://host[:port]: https, or http to this device only; a host,
    /// no user or password; a path, query or trailing slash is left out and a scheme's own port
    /// is not written, as a browser writes the Origin of a page there.
    static func check(_ text: String) -> Result<URL, AddressProblem> {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.percentEncodedHost?.lowercased(), !host.isEmpty,
              c.user == nil, c.password == nil else { return .failure(.invalid) }
        if scheme == "http", !loopback.contains(host) { return .failure(.needsHTTPS) }
        var s = scheme + "://" + host
        if let port = c.port, port != (scheme == "https" ? 443 : 80) { s += ":\(port)" }
        guard let u = URL(string: s) else { return .failure(.invalid) }
        return .success(u)
    }

    /// An address as someone types it: a host by its name or number, with a port or not, is meant
    /// as https. Each part of the name begins and ends with a letter or a digit (a hyphen only
    /// inside it). Anything else (a scheme given, a user, a path, a port that is none, a part that
    /// begins or ends with a hyphen) goes to the check as it was typed; nothing is tried over http instead.
    static func typed(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = t.wholeMatch(of: /(localhost|[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+)(?::([0-9]{1,5}))?/.ignoresCase()) else { return t }
        if let p = m.2 { guard let n = Int(p), (1...65535).contains(n) else { return t } }
        return "https://" + t.lowercased()
    }

    /// Nil when it is not such an address.
    static func normalized(_ text: String) -> URL? { try? check(text).get() }

    /// scheme://host[:port], exactly as a browser on that page would send it.
    var origin: String {
        Self.normalized(baseURL.absoluteString)?.absoluteString ?? baseURL.absoluteString
    }

    /// The same server, however its address was written: both are kept as `check` writes them.
    func isSame(as url: URL) -> Bool { ServerConfig(baseURL: url).origin == origin }

    var webSocketBase: URL {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.scheme = baseURL.scheme == "http" ? "ws" : "wss"
        c.path = ""
        return c.url!
    }

    /// The address saved on this device, nil until one is given.
    static func load() -> ServerConfig? {
        guard let s = UserDefaults.standard.string(forKey: "serverURL"), let u = normalized(s) else { return nil }
        return ServerConfig(baseURL: u)
    }

    func save() { UserDefaults.standard.set(origin, forKey: "serverURL") }
}

/// One place that speaks the CC Agent server's rules: Origin on every write, the
/// double-submit CSRF token, JSON bodies, the session cookie, and 429 waits
/// (server/middlewares/requestGuards.js).
final class APIClient: @unchecked Sendable {
    private let readLock = NSLock()
    private var reads = 0
    /// A read still on its way: the polling without a live line waits for it.
    var reading: Bool { readLock.withLock { reads > 0 } }
    let config: ServerConfig
    let session: URLSession
    let cookies: HTTPCookieStorage
    let userAgent: String
    /// Longest Retry-After the client waits out by itself before giving up to the caller.
    var autoRetryLimit: TimeInterval = 20

    /// The cookies live in this client's own memory only (an ephemeral session): nothing is
    /// written to disk or into a backup. The session survives a restart through the Keychain
    /// copy alone (restoreSession). Redirects to another origin are refused (SameOriginRedirects).
    init(config: ServerConfig, session: URLSession? = nil, owns: Bool = false) {
        self.config = config
        let conf = URLSessionConfiguration.ephemeral
        conf.httpCookieAcceptPolicy = .always
        conf.httpShouldSetCookies = true
        conf.requestCachePolicy = .reloadIgnoringLocalCacheData
        conf.timeoutIntervalForRequest = 30
        let own = session ?? URLSession(configuration: conf, delegate: SameOriginRedirects(origin: config.origin), delegateQueue: nil)
        self.session = own
        self.ownSession = session == nil || owns
        self.cookies = own.configuration.httpCookieStorage ?? HTTPCookieStorage()
        self.userAgent = APIClient.makeUserAgent()
    }
    private let ownSession: Bool
    deinit { if ownSession { session.finishTasksAndInvalidate() } }

    static func makeUserAgent() -> String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "CCAgent-iOS/\(v) (\(b); iPhone; iOS \(os.majorVersion).\(os.minorVersion))"
    }

    // MARK: cookies

    func cookie(_ name: String) -> String? {
        cookies.cookies(for: config.baseURL)?.first(where: { $0.name == name })?.value
    }

    var sessionCookie: String? { cookie("session_id") }

    /// Put the Keychain's copy of the session into this client's jar (memory only, no expiry
    /// of its own: it goes when the app does).
    func restoreSession(_ value: String) {
        guard sessionCookie == nil, let host = config.baseURL.host() else { return }
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: "session_id", .value: value, .domain: host, .path: "/",
        ]
        if config.baseURL.scheme == "https" { props[.secure] = "TRUE" }
        if let c = HTTPCookie(properties: props) { cookies.setCookie(c) }
    }

    func clearCookies() {
        for c in cookies.cookies(for: config.baseURL) ?? [] { cookies.deleteCookie(c) }
    }

    /// A client for one errand of its own (a sign-out, a QR code asked about): the same server
    /// and transport, but a jar of its own that starts with `session` only (and this client's
    /// CSRF token). Whatever its answers set or clear stays in that jar, never in this one.
    func detached(session value: String?) -> APIClient {
        let conf = URLSessionConfiguration.ephemeral
        conf.protocolClasses = session.configuration.protocolClasses
        conf.httpAdditionalHeaders = session.configuration.httpAdditionalHeaders
        conf.httpCookieAcceptPolicy = .always
        conf.httpShouldSetCookies = true
        conf.requestCachePolicy = .reloadIgnoringLocalCacheData
        conf.timeoutIntervalForRequest = 30
        let own = URLSession(configuration: conf, delegate: SameOriginRedirects(origin: config.origin), delegateQueue: nil)
        let d = APIClient(config: config, session: own, owns: true)
        d.autoRetryLimit = autoRetryLimit
        if let value { d.restoreSession(value) }
        if let t = cookies.cookies(for: config.baseURL)?.first(where: { $0.name == "csrf_token" }) { d.cookies.setCookie(t) }
        return d
    }
    /// The session a detached client was given, or got from the server, put in this jar in
    /// place of any there.
    func adoptSession(_ value: String) {
        for c in cookies.cookies(for: config.baseURL) ?? [] where c.name == "session_id" { cookies.deleteCookie(c) }
        restoreSession(value)
    }

    // MARK: requests

    func url(_ path: String, query: [String: String?] = [:]) -> URL {
        var c = URLComponents(url: config.baseURL, resolvingAgainstBaseURL: false)!
        c.path = path.hasPrefix("/") ? path : "/api/" + path
        let items = query.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }.sorted { $0.name < $1.name }
        c.queryItems = items.isEmpty ? nil : items
        // URLComponents leaves "+" as it is, which the server's query parser reads as a space:
        // a path "A+B.txt" would be "A B.txt" there. Every "+" left is a value's own.
        if let q = c.percentEncodedQuery, q.contains("+") { c.percentEncodedQuery = q.replacingOccurrences(of: "+", with: "%2B") }
        return c.url!
    }

    func makeRequest(_ method: String, _ path: String, query: [String: String?] = [:], body: Data? = nil, contentType: String? = nil, headers: [String: String] = [:]) -> URLRequest {
        var r = URLRequest(url: url(path.hasPrefix("/") ? path : "/api/" + path, query: query))
        r.httpMethod = method
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let unsafe = !["GET", "HEAD", "OPTIONS"].contains(method)
        if unsafe {
            r.setValue(config.origin, forHTTPHeaderField: "Origin")
            if let t = cookie("csrf_token") { r.setValue(t, forHTTPHeaderField: "X-CSRF-Token") }
        }
        if let body {
            r.httpBody = body
            r.setValue(contentType ?? "application/json", forHTTPHeaderField: "Content-Type")
        }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    /// The CSRF cookie is minted on any /api response that lacks it.
    func ensureCSRF(timeout: TimeInterval? = nil) async {
        if cookie("csrf_token") != nil { return }
        var r = makeRequest("GET", "health")
        if let timeout { r.timeoutInterval = timeout }
        _ = try? await send(r, retries: 0)
    }

    /// Asked each time just before the request leaves, the first time and after a wait (the token, a
    /// 429's): false, and it does not go (CancellationError).
    typealias Still = @MainActor @Sendable () -> Bool

    /// `waits`: false for a request that leaves now or not at all. Whoever asks has waited for
    /// the token a first request needs (ensureCSRF) and looked again at what it is for; nothing
    /// more is waited for before it leaves.
    @discardableResult
    func send(_ request: URLRequest, retries: Int = 1, waits: Bool = true, still: Still? = nil) async throws -> (Data, HTTPURLResponse) {
        var req = request
        if req.httpMethod != "GET", req.value(forHTTPHeaderField: "X-CSRF-Token") == nil, !(req.url?.path.hasSuffix("/auth/login") ?? false) {
            if waits { await ensureCSRF() }
            if let t = cookie("csrf_token") { req.setValue(t, forHTTPHeaderField: "X-CSRF-Token") }
        }
        if let still { guard await still() else { throw CancellationError() } }
        let data: Data, resp: URLResponse
        // The request runs on even if the view that asked goes away (a .task restarted, a
        // page left mid-load): cancelling it only showed 「無法連上伺服器：已取消」 in red,
        // and the answer still updates the shared state.
        let session = self.session, sent = req
        let read = req.httpMethod == "GET"
        if read { readLock.withLock { reads += 1 } }
        defer { if read { readLock.withLock { reads -= 1 } } }
        do { (data, resp) = try await Task.detached { try await session.data(for: sent) }.value } catch { throw APIError.network(error) }
        guard let http = resp as? HTTPURLResponse else { throw APIError(status: 0, message: "No response", code: nil, retryAfter: nil, body: nil) }
        if (200..<300).contains(http.statusCode) { return (data, http) }
        let err = APIClient.error(from: data, http)
        if http.statusCode == 429, retries > 0, let wait = err.retryAfter, wait <= autoRetryLimit {
            try await Task.sleep(for: .seconds(max(1, wait)))
            return try await send(req, retries: retries - 1, still: still)
        }
        throw err
    }

    static func error(from data: Data, _ http: HTTPURLResponse) -> APIError {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        var msg = obj?["message"] as? String ?? obj?["error"] as? String
        if msg == nil || msg!.isEmpty {
            msg = http.statusCode == 429
                ? L.t("太多請求，請稍等\(Int(retry ?? 60)) 秒再試。", "Too many requests; try again in \(Int(retry ?? 60)) s.")
                : HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        }
        // The server's Host and Origin checks (server/app.js, middlewares/requestGuards.js):
        // said plainly, since the cause is the address typed into the app.
        if http.statusCode == 403, msg == "Invalid Host" {
            return APIError(status: 403, message: L.t("這台 CC Agent 不接受這個網址。它只接受自己的公開網址，或同一台電腦上的 127.0.0.1／localhost；區域網路 IP 會被拒絕。請改輸入 CC Agent 的公開網址。", "This CC Agent does not accept this address. It answers only on its public address, or on 127.0.0.1/localhost on the same computer; a local network IP is refused. Enter the CC Agent's public address instead."), code: "INVALID_HOST", retryAfter: retry, body: data)
        }
        if http.statusCode == 403, msg == "Origin not allowed" {
            return APIError(status: 403, message: L.t("CC Agent 不接受從這個網址送來的要求。請輸入它設定的公開網址（伺服器的 CC_AGENT_PUBLIC_ORIGIN）。", "CC Agent refuses requests sent from this address. Enter the public address it is set up with (the server's CC_AGENT_PUBLIC_ORIGIN)."), code: "ORIGIN_NOT_ALLOWED", retryAfter: retry, body: data)
        }
        return APIError(status: http.statusCode, message: msg!, code: obj?["code"] as? String, retryAfter: retry, body: data)
    }

    /// The address answers as a CC Agent would (GET /api/health), before it is kept.
    static func probe(_ config: ServerConfig) async throws {
        let c = APIClient(config: config)
        var r = c.makeRequest("GET", "health")
        r.timeoutInterval = 10
        try await c.send(r, retries: 0)
    }

    // MARK: JSON helpers

    static let decoder: JSONDecoder = JSONDecoder()

    func get<T: Decodable>(_ path: String, query: [String: String?] = [:], as: T.Type = T.self, timeout: TimeInterval? = nil) async throws -> T {
        var r = makeRequest("GET", path, query: query)
        if let timeout { r.timeoutInterval = timeout }
        let (d, _) = try await send(r)
        return try decode(d)
    }

    func decode<T: Decodable>(_ d: Data) throws -> T {
        do { return try APIClient.decoder.decode(T.self, from: d) } catch {
            throw APIError(status: 0, message: L.t("伺服器回應的格式看不懂：", "Unreadable server response: ") + String(describing: error), code: "DECODE", retryAfter: nil, body: d)
        }
    }

    /// `retries`: how many times a 429 that names a short wait is waited out and the request sent
    /// again by itself (send). 0 for what someone pressed and must not go twice on one press.
    func call<T: Decodable>(_ method: String, _ path: String, json: JSONBody? = nil, query: [String: String?] = [:], as: T.Type = T.self, timeout: TimeInterval? = nil, retries: Int = 1, waits: Bool = true, still: Still? = nil) async throws -> T {
        let body = json?.data ?? (method == "GET" || method == "DELETE" ? nil : Data("{}".utf8))
        var r = makeRequest(method, path, query: query, body: body)
        if let timeout { r.timeoutInterval = timeout }
        let (d, _) = try await send(r, retries: retries, waits: waits, still: still)
        return try decode(d)
    }

    @discardableResult
    func call(_ method: String, _ path: String, json: JSONBody? = nil, query: [String: String?] = [:], retries: Int = 1, waits: Bool = true, still: Still? = nil) async throws -> JSONValue {
        try await call(method, path, json: json, query: query, as: JSONValue.self, retries: retries, waits: waits, still: still)
    }

    /// Raw bytes (attachments, thumbnails, avatars) with the session cookie.
    /// A file to disk, saying how far it got (saveWithProgress.js): bytes here and in all (0 when not told).
    func download(_ path: String, query: [String: String?] = [:], to dest: URL, size: Int? = nil, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws {
        // What is in its place is removed below: never a folder named by "." or "..".
        guard !["", ".", ".."].contains(dest.lastPathComponent), !dest.lastPathComponent.contains("/") else {
            throw APIError(status: 0, message: L.t("檔名不正確", "Not a valid file name"), code: nil, retryAfter: nil, body: nil)
        }
        let req = makeRequest("GET", path, query: query)
        let box = DownloadBox()
        let temp: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let t = session.downloadTask(with: req) { url, resp, err in
                    box.stop()
                    if let err { c.resume(throwing: APIError.network(err)); return }
                    guard let url, let http = resp as? HTTPURLResponse else { c.resume(throwing: APIError(status: 0, message: "No response", code: nil, retryAfter: nil, body: nil)); return }
                    guard (200..<300).contains(http.statusCode) else { c.resume(throwing: APIClient.error(from: (try? Data(contentsOf: url)) ?? Data(), http)); return }
                    // The system takes its copy away when this returns.
                    let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    do { try FileManager.default.moveItem(at: url, to: kept); c.resume(returning: kept) } catch { c.resume(throwing: error) }
                }
                box.start(t, size: size, progress)
                t.resume()
            }
        } onCancel: { box.cancel() }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
    }

    func data(_ path: String, query: [String: String?] = [:], headers: [String: String] = [:]) async throws -> Data {
        let (d, _) = try await send(makeRequest("GET", path, query: query, headers: headers))
        return d
    }
}

/// Follows a redirect only within the server's own origin, so the CSRF token, device keys,
/// poll tokens and request bodies never go to another host.
final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    let origin: String
    init(origin: String) { self.origin = origin }
    static func same(_ url: URL?, _ origin: String) -> Bool {
        guard let url, let o = ServerConfig.normalized(url.absoluteString) else { return false }
        return o.absoluteString == origin
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(Self.same(request.url, origin) ? request : nil)
    }
}

/// A JSON request body, serialized when it is made so it can cross into the client's
/// tasks: written as a dictionary literal at the call site, or JSONBody(dict).
struct JSONBody: ExpressibleByDictionaryLiteral, Sendable {
    let data: Data
    init(_ object: [String: Any]) {
        data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }
    init(dictionaryLiteral elements: (String, Any)...) {
        self.init(Dictionary(elements, uniquingKeysWith: { _, b in b }))
    }
}

private final class DownloadBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var watch: NSKeyValueObservation?
    private var cancelled = false
    func start(_ t: URLSessionDownloadTask, size: Int?, _ progress: @escaping @Sendable (Int, Int) -> Void) {
        let w = t.observe(\.countOfBytesReceived) { t, _ in
            let total = t.countOfBytesExpectedToReceive
            progress(Int(t.countOfBytesReceived), total > 0 ? Int(total) : size ?? 0)
        }
        lock.withLock { task = t; watch = w; if cancelled { t.cancel() } }
    }
    func stop() { lock.withLock { watch?.invalidate(); watch = nil } }
    func cancel() { lock.withLock { cancelled = true; task?.cancel() } }
}

/// saveWithProgress.js downloadText.
func downloadText(_ got: Int, _ total: Int) -> String {
    total > 0 ? L.t("已下載 \(got.byteText)／\(total.byteText)（\(min(100, got * 100 / total))%）", "Downloaded \(got.byteText) of \(total.byteText) (\(min(100, got * 100 / total))%)")
        : L.t("已下載 \(got.byteText)", "Downloaded \(got.byteText)")
}
