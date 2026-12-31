import Foundation
import Network
import Observation
import SwiftUI

struct User: Codable, Sendable, Hashable {
    let id: String
    let username: String
    var name: String?
    let role: String?
    var language: String?
    var twoStep: Bool?
    var isAdmin: Bool { role == "admin" }
    var displayName: String { name?.isEmpty == false ? name! : username }
}

private struct AuthReply: Decodable {
    let user: User?
    let step: String?
    let ticket: String?
    let expiresIn: Double?
}

enum LoginOutcome: Sendable { case signedIn, needCode(ticket: String) }

/// Who is signed in, and the pieces every screen shares (client, live socket).
@MainActor @Observable
final class AppState {
    enum Phase: Equatable { case checking, signedOut, signedIn }

    private(set) var config: ServerConfig
    private(set) var client: APIClient
    var phase: Phase = .checking
    var user: User? {
        // Another person (or nobody) signed in: nobody's half-written messages carry over (agent-chat.js drafts.clear()).
        didSet { if oldValue?.id != user?.id { ComposerDrafts.shared.clear(); GroupUnsent.shared.clear(); PendingSends.shared.byId = [:]; handOff = [:]; Recording.shared.clear(); dropAdmin(); adminShowing = adminPicked } }
    }
    var serverBuild: String?
    var liveConnected = false
    /// Bumped on every /live "changed"; screens refetch when it moves.
    var changeTick = 0
    /// Unread messages across the agents, for the Agents tab's badge.
    var unreadTotal = 0
    /// Pages open in each tab that cover the tab bar (a chat); the bar shows at the tab's 0.
    var tabBarHidden: [String: Int] = [:]
    /// The terminal colours were changed in Admin: open terminals take them.
    var terminalThemeTick = 0
    /// The sidebar's lit row tapped again: one page back in that tab (App.vue selectTab).
    struct Retap: Equatable { let tab: String; let n: Int }
    var retap: Retap?
    /// The same at a tab's first page: it scrolls to its top.
    var toTop: Retap?
    /// An agent whose chat a tag asked to open (a tap on @name in a bubble); the Agents stack pushes it.
    var openChat: String?
    /// Files for an agent's box, by its id (a diagnostics report handed to it).
    var handOff: [String: [URL]] = [:]
    /// A group a tag asked to open (an @group in a bubble).
    var openGroup: String?
    // MARK: the two tabs of their own (agentsSide.js, settingsSide.js, adminCounts.js)

    /// Group chats, and the admin's pages, as a tab of their own (外觀 on the Admin page). Kept on
    /// this device too, so the menu opens as it was left.
    var groupsTab = UserDefaults.standard.bool(forKey: "groupsTab") { didSet { UserDefaults.standard.set(groupsTab, forKey: "groupsTab") } }
    var adminTab = UserDefaults.standard.bool(forKey: "adminTab") { didSet { UserDefaults.standard.set(adminTab, forKey: "adminTab") } }
    /// Admin, Appearance, Agent pictures (agentPreferences.js). Off, the agents' and groups' lists,
    /// Agent Profile's upload row and the chat rooms leave the pictures out. Kept on this device too,
    /// so the list opens as it was left.
    var agentAvatars = UserDefaults.standard.object(forKey: "agentAvatars") as? Bool ?? true { didSet { UserDefaults.standard.set(agentAvatars, forKey: "agentAvatars") } }
    /// What the server's settings say of the look. One without the pictures' switch shows them.
    /// `asked`: the read that brought it, if a read did; one overtaken changes nothing (takes).
    func takeTabs(groups: Bool?, admin: Bool?, avatars: Bool?, asked: Asked? = nil) {
        guard takes(asked, over: &lookTaken) else { return }
        if let groups, groups != groupsTab { groupsTab = groups }
        if let admin, admin != adminTab { adminTab = admin }
        if (avatars ?? true) != agentAvatars { agentAvatars = avatars ?? true }
    }
    /// All of the server's settings, for the Admin page: read, or a save's answer (`asked` nil).
    func takePrefs(_ v: JSONValue, asked: Asked? = nil) {
        if takes(asked, over: &prefsTaken) { adminPrefs = v; adminPrefsLoaded = true }
        takeTabs(groups: v["groupsTab"]?.bool, admin: v["adminTab"]?.bool, avatars: v["agentAvatars"]?.bool, asked: asked)
    }

    /// The server's settings asked for, or being saved: where that began (Seat), and its place
    /// among the others. Its answer counts only for that server and that person.
    struct Asked { let seat: Seat; fileprivate let people: Int, n: Int }
    func askSettings() -> Asked { asks += 1; return Asked(seat: seat, people: people, n: asks) }
    /// The same for what is no question about the settings: which sign-in it belongs to, the same
    /// person signed in again being another. It has no place among the asks: takes refuses it.
    var thisSignIn: Asked { Asked(seat: seat, people: people, n: 0) }
    func holds(_ a: Asked) -> Bool { a.people == people && holds(a.seat) }
    func still(_ a: Asked) -> APIClient.Still { { self.holds(a) } }
    @ObservationIgnored private var asks = 0
    /// The last ask whose answer was taken, for the look (which the agents' list tells too) and
    /// for the whole set.
    @ObservationIgnored private var lookTaken = 0
    @ObservationIgnored private var prefsTaken = 0
    /// Counts the changes of who is signed in: the same person back again is another sign-in.
    @ObservationIgnored private var people = 0
    /// May this answer be taken? A read's only when none begun after it was; a save's always,
    /// and then no read begun before it any more: it may tell what was there before.
    private func takes(_ a: Asked?, over last: inout Int) -> Bool {
        guard let a else { last = asks; return true }
        guard holds(a), a.n > last else { return false }
        last = a.n
        return true
    }
    /// Saves of the settings go one after another: each answer is the whole set, and one that
    /// came late would put back what the next had changed.
    func settingsTurn<T>(_ save: () async throws -> T) async rethrows -> T {
        let before = lastSave, (line, end) = AsyncStream<Never>.makeStream()
        lastSave = Task { for await _ in line {} }
        await before?.value
        defer { end.finish() }
        return try await save()
    }
    @ObservationIgnored private var lastSave: Task<Void, Never>?

    var ownGroupsTab: Bool { user?.isAdmin == true && groupsTab }
    var ownAdminTab: Bool { user?.isAdmin == true && adminTab }
    /// Group chats open from the button beside the Agents search.
    var groupsInAgents: Bool { user?.isAdmin == true && !groupsTab }
    /// On a computer they take the Agents page's place; on a phone they are pushed over it.
    var agentsOnGroups = false
    var groupsShowing: Bool { wide && groupsInAgents && agentsOnGroups }
    /// The groups page has a stack of its own, which opens a room; otherwise the Agents stack does.
    var groupsApart: Bool { ownGroupsTab || (wide && groupsInAgents) }
    /// The pages open in each tab, for the tab made anew when the window turns to or from a
    /// computer's layout, or the sixth tab comes or goes (KeepsPages).
    @ObservationIgnored var kept: [String: Any] = [:]
    /// The Settings tab shows its Admin side. The side picked is where the tab opens, on this
    /// device for this account; one an address opened is not remembered.
    var adminShowing = false
    private var sideKey: String { "settingsSide:" + (user?.id ?? "") }
    var adminPicked: Bool { user?.isAdmin == true && !adminTab && UserDefaults.standard.string(forKey: sideKey) == "admin" }
    func pickSide(admin: Bool) {
        UserDefaults.standard.set(admin ? "admin" : "settings", forKey: sideKey)
        adminShowing = admin
    }
    /// What the Admin page shows, kept while it goes from one tab to the other.
    var adminPrefs: JSONValue = .object([:])
    var adminPrefsLoaded = false
    var adminUsage: JSONValue?
    /// How far down the Admin page was when it was moved by its own switch.
    var adminScroll: CGFloat?
    /// What waits for an admin: scope reports and diagnostics not handled yet.
    var openReports = 0
    var openDiagnostics = 0
    var adminWaiting: Int { openReports + openDiagnostics }
    func loadAdminCounts() async {
        guard user?.isAdmin == true else { return }
        let asked = thisSignIn
        struct R: Decodable { @Lenient var reports: [JSONValue]? }
        func open(_ r: R?) -> Int? { r.map { ($0.reports ?? []).filter { $0["status"]?.string == "open" }.count } }
        func read(_ path: String) async -> Int? { open(try? await asked.seat.client.call("GET", path, still: still(asked))) }
        let a = await read("access-reports")
        guard holds(asked) else { return }
        let b = await read("diagnostic-reports")
        guard holds(asked) else { return }
        if let a { openReports = a }
        if let b { openDiagnostics = b }
    }
    /// Another person (or nobody) signed in: nothing of the Admin page carries over.
    private func dropAdmin() {
        people += 1; lastSave = nil
        adminPrefs = .object([:]); adminPrefsLoaded = false; adminUsage = nil; adminScroll = nil
        openReports = 0; openDiagnostics = 0; agentsOnGroups = false; kept = [:]
    }

    /// A tab a ccagent:// address asked for.
    var openTab: String?
    /// An address that came before anyone was signed in.
    var waitingLink: AppLink?
    func follow(_ link: AppLink) {
        guard phase == .signedIn else { waitingLink = link; return }
        waitingLink = nil
        switch link {
        case .agent(let id): openChat = id
        case .group(let id): openGroup = id
        case .tab(let t): openTab = t
        }
    }
    // MARK: the computer layout (iPad, Mac): App.vue DESKTOP, listDetail.js, sidebarState.js

    /// The window's width; set by MainTabs.
    var windowWidth: CGFloat = 0
    /// 1024 and up: the sidebar in place of the tab bar, side panels, the terminal beside the chat.
    var wide: Bool { windowWidth >= 1024 }
    /// The sidebar folded by hand to its icon rail (default off).
    var sidebarFolded = UserDefaults.standard.bool(forKey: "cc-agent-sidebar-folded") {
        didSet { UserDefaults.standard.set(sidebarFolded, forKey: "cc-agent-sidebar-folded") }
    }
    /// 自動收合電腦版選單: kept folded, opening over the page under the pointer (default on).
    var sidebarAuto = UserDefaults.standard.object(forKey: "cc-agent-sidebar-auto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sidebarAuto, forKey: "cc-agent-sidebar-auto") }
    }
    /// The page keeps only the rail's room.
    var sidebarRail: Bool { sidebarAuto || sidebarFolded }
    /// 清單在左、聊天在右 (default on).
    var listDetailOn = UserDefaults.standard.object(forKey: "cc-agent-list-detail") as? Bool ?? true {
        didSet { UserDefaults.standard.set(listDetailOn, forKey: "cc-agent-list-detail") }
    }
    /// The split view is showing (it keeps its own layout).
    var splitOpen = false
    /// 1280 and up with the setting on: the list in a column beside what is open.
    var listDetailActive: Bool { listDetailOn && windowWidth >= Self.listDetailWidth && !splitOpen }
    /// The narrowest window that shows the list beside what is open.
    static let listDetailWidth: CGFloat = 1280
    /// The list column's width dragged at its edge; nil is the built-in clamp(380, 28vw, 420).
    var listColumnSet: CGFloat? = {
        let n = UserDefaults.standard.double(forKey: "cc-agent-list-column")
        return n >= 260 && n <= 640 ? n : nil
    }() {
        didSet { if let w = listColumnSet { UserDefaults.standard.set(Double(w), forKey: "cc-agent-list-column") } else { UserDefaults.standard.removeObject(forKey: "cc-agent-list-column") } }
    }
    /// The width the page beside the sidebar has.
    var pageWidth: CGFloat { wide ? windowWidth - (sidebarRail ? 72 : 260) : windowWidth }

    /// The largest file the server takes (agentPreferences.js uploadMaxBytes).
    var uploadMaxBytes = 99 * 1024 * 1024
    /// The glass menu showing over everything (GlassDropdown.vue), if any.
    var glassMenu: GlassMenuState?
    /// The toast over the tab bar (f7.toast); set with say(_:).
    var toast: String?
    /// A layer over the whole app, navbar included (a bubble's long-press menu).
    var cover: AnyView?
    @ObservationIgnored private var live: LiveSocket?
    @ObservationIgnored private var fallbackPoll: Task<Void, Never>?
    @ObservationIgnored var currentView: String?

    /// False until an address is given: the sign-in page asks for it first.
    private(set) var hasServer: Bool

    /// How a server's client is made (another session in tests).
    @ObservationIgnored var makeClient: (ServerConfig) -> APIClient = { APIClient(config: $0) }

    init(config: ServerConfig? = .load()) {
        // Until an address is given nothing is sent: bootstrap stops at the sign-in page.
        let c = config ?? ServerConfig(baseURL: URL(string: "about:blank")!)
        self.config = c
        self.client = APIClient(config: c)
        hasServer = config != nil
    }

    var keychainAccount: String { config.origin }

    /// Another server: the old one's session ends there (best effort) and nothing of it stays
    /// on this device, its Keychain items and the attachments read from it included.
    func setServer(_ url: URL) async {
        let next = ServerConfig(baseURL: url)
        if hasServer, next.origin != config.origin {
            signIns += 1
            leaving = true
            await tellLeft(client)
            Keychain.delete(account: "loginKey " + config.origin)
            forgetSession()
        }
        stopLive()
        // A check of the server before resting between tries ends now (it sees the client changed).
        nap?.cancel()
        config = next
        config.save()
        hasServer = true
        client = makeClient(config)
        leaving = false
        user = nil
        phase = .checking
        Task { await bootstrap() }
    }
    /// How long a server being left is waited for, all of it together: the token its first
    /// request needs and the sign-out itself.
    static let leavingLimit: Duration = .seconds(8)
    /// The server being left is told to end its session, once. Not done by the limit, the change
    /// goes on without it (whether the session ended there is then not known): a request does not
    /// end by being cancelled (APIClient.send), so it is left to itself, on a client no longer in
    /// use, and a token that comes too late sends no sign-out.
    private func tellLeft(_ c: APIClient) async {
        guard c.sessionCookie != nil else { return }
        let clock = ContinuousClock(), end = clock.now + Self.leavingLimit, most = TimeInterval(Self.leavingLimit.components.seconds)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var waiting = true
            func goOn() { if waiting { waiting = false; done.resume() } }
            let limit = Task { try? await clock.sleep(until: end); goOn() }
            Task {
                await c.ensureCSRF(timeout: most)
                if clock.now < end {
                    var r = c.makeRequest("POST", "auth/logout", body: Data("{}".utf8))
                    r.timeoutInterval = most
                    _ = try? await c.send(r, retries: 0, waits: false)
                }
                limit.cancel()
                goOn()
            }
        }
    }
    /// Another server is being changed to: the one in use is told it is left, which takes a
    /// moment, and a page of it still coming in a few at a time stops there.
    @ObservationIgnored private(set) var leaving = false
    /// The server in use, and not one being left.
    func serves(_ c: APIClient) -> Bool { c === client && !leaving }

    /// Where something begins: the server in use and who is signed in on it. What waits for an
    /// answer or a choice in between goes on, asks further and says anything only while both are
    /// still so (holds); going away and coming back is not.
    struct Seat { let client: APIClient; let user: String? }
    var seat: Seat { Seat(client: client, user: user?.id) }
    func holds(_ s: Seat) -> Bool { serves(s.client) && user?.id == s.user }
    /// The same for a request that may have to wait before it leaves.
    func still(_ s: Seat) -> APIClient.Still { { self.holds(s) } }

    // MARK: sign-in

    /// The server could not be reached while the app shows the account it last saw signed in;
    /// a note above the page says so until a check gets through (auth.js connectionTrouble).
    var connectionTrouble = false
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var nap: Task<Void, Never>?
    @ObservationIgnored private var path: NWPathMonitor?

    /// The account this device last saw signed in (the server's public fields, no token), so a
    /// start with no network opens the app with it; only the server saying so (401/403) or
    /// signing out forgets it (auth.js remember).
    private var rememberKey: String { "cc-agent-signed-in " + config.origin }
    private func remember(_ u: User?) {
        if let u, let d = try? JSONEncoder().encode(u) { UserDefaults.standard.set(d, forKey: rememberKey) } else { UserDefaults.standard.removeObject(forKey: rememberKey) }
    }
    private var remembered: User? { UserDefaults.standard.data(forKey: rememberKey).flatMap { try? JSONDecoder().decode(User.self, from: $0) } }

    /// GET /auth/verify; only 401/403 means signed out (the PWA's rule, js/auth.js verifyAuth).
    /// One check at a time.
    /// A check still on its way for a server left behind is not waited for: it ends by itself
    /// (it sees the client changed) and this server is checked at once.
    func bootstrap() async {
        guard hasServer else { phase = .signedOut; return }
        watchNetwork()
        let c = client
        // A check begun before a sign-out ends by itself (it sees `outs` changed): not waited for.
        if let t = checking, checkingFor === c, checkingOuts == outs { await t.value; return }
        let t = Task { await check(c) }
        checking = t; checkingFor = c; checkingOuts = outs
        await t.value
        if checking == t { checking = nil; checkingFor = nil }
    }
    @ObservationIgnored private weak var checkingFor: APIClient?
    @ObservationIgnored private var checkingOuts = 0

    /// A device that remembers an account opens the app with it at once and checks behind it;
    /// while checks fail the note shows and they keep being asked, 1 s doubling to 8 s. Only a
    /// device never signed in waits on the start page, and after 90 s shows the sign-in.
    /// Signing out or in while a check is on its way: its answer is the old session's, asked again.
    private func check(_ c: APIClient) async {
        guard c === client else { return }
        if let saved = Keychain.load(account: keychainAccount) { c.restoreSession(saved) }
        guard c.sessionCookie != nil else { phase = .signedOut; return }
        // A sign-out from here on ends this check: before each ask, after each answer, after each rest.
        let outs0 = outs
        var shown = phase == .signedIn
        if !shown, let u = remembered {
            user = u
            if let lang = u.language, !lang.isEmpty { UserDefaults.standard.set(lang == "en" ? "en" : "zh-TW", forKey: "language") }
            phase = .signedIn; startLive(); shown = true
        }
        let deadline = Date().addingTimeInterval(90)
        var wait = 1.0
        while true {
            guard c === client, outs == outs0 else { return }
            let sent = signIns
            do {
                let r: AuthReply = try await c.get("auth/verify", timeout: 8)
                guard c === client, outs == outs0 else { return }
                if sent != signIns { continue }
                connectionTrouble = false
                // Signed out while this check was on its way: its answer does not sign back in.
                if shown && phase != .signedIn { return }
                if let u = r.user { signedIn(u) } else { remember(nil); user = nil; phase = .signedOut }
                return
            } catch let e as APIError where e.status == 401 || e.status == 403 {
                guard c === client, outs == outs0 else { return }
                if sent != signIns { continue }
                connectionTrouble = false
                forgetSession(); user = nil; phase = .signedOut; return
            } catch {
                guard c === client, outs == outs0 else { return }
                if sent != signIns { continue }
                if shown {
                    if phase != .signedIn { connectionTrouble = false; return }
                    connectionTrouble = true
                } else if Date().addingTimeInterval(wait) > deadline { phase = .signedOut; return }
                else { phase = .checking }
                let t = Task { _ = try? await Task.sleep(for: .seconds(wait)) }
                nap = t; await t.value; nap = nil
                guard c === client, outs == outs0 else { return }
                wait = min(wait * 2, 8)
            }
        }
    }

    /// The device lost or got back its network: say so at once, and check again (back online,
    /// without waiting out the pause between checks).
    private func watchNetwork() {
        guard path == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] p in
            let up = p.status == .satisfied
            Task { @MainActor in
                guard let self, self.phase == .signedIn, self.user != nil else { return }
                if !up { self.connectionTrouble = true; Task { await self.bootstrap() } }
                else if self.connectionTrouble { self.nap?.cancel(); Task { await self.bootstrap() } }
            }
        }
        m.start(queue: .main)
        path = m
    }

    @ObservationIgnored private var rechecking = false
    /// One quiet ask with the kept session; the sign-in page stays unless it answers.
    /// Its answer counts only for the session it asked about: another server, or a sign-in or
    /// out meanwhile (signIns), and it is dropped.
    private func recheck() async {
        let c = client, mine = signIns, outs0 = outs
        // Only with a kept session (signing out removes it first).
        guard let saved = Keychain.load(account: keychainAccount) else { return }
        c.restoreSession(saved)
        do {
            let r: AuthReply = try await c.get("auth/verify", timeout: 8)
            if c === client, mine == signIns, outs == outs0, let u = r.user, phase == .signedOut { signedIn(u) }
        } catch let e as APIError where e.status == 401 || e.status == 403 {
            if c === client, mine == signIns, outs == outs0 { forgetSession() }
        } catch {}
    }

    /// A sign-in step on the server it began on: its answer, or its error, counts only while that
    /// server is still the one in use (another chosen meanwhile, it is CancellationError).
    private func on<T>(_ c: APIClient, _ step: () async throws -> T) async throws -> T {
        do {
            let v = try await step()
            guard c === client else { throw CancellationError() }
            return v
        } catch {
            guard c === client else { throw CancellationError() }
            throw error
        }
    }

    func login(username: String, password: String) async throws -> LoginOutcome {
        let c = client
        let r: AuthReply = try await on(c) {
            await c.ensureCSRF()
            guard c === self.client else { throw CancellationError() }
            return try await c.call("POST", "auth/login", json: ["username": username, "password": password])
        }
        if r.step == "code", let t = r.ticket { return .needCode(ticket: t) }
        guard let u = r.user else { throw APIError(status: 0, message: L.t("登入回應缺少使用者", "Sign-in reply had no user"), code: nil, retryAfter: nil, body: nil) }
        signedIn(u)
        return .signedIn
    }

    func submitCode(ticket: String, code: String) async throws {
        let c = client
        let r: AuthReply = try await on(c) { try await c.call("POST", "auth/login/code", json: ["ticket": ticket, "code": code]) }
        guard let u = r.user else { throw APIError(status: 0, message: L.t("登入回應缺少使用者", "Sign-in reply had no user"), code: nil, retryAfter: nil, body: nil) }
        signedIn(u)
    }

    // QR sign-in, the login page's side (qrLogin.js): a request shown as a code, asked about until a phone answers.
    struct QRSignIn: Decodable { let id: String; let poll: String; let code: String?; let expiresIn: Int }
    func startQR(username: String) async throws -> QRSignIn {
        let c = client
        return try await on(c) {
            await c.ensureCSRF()
            guard c === self.client else { throw CancellationError() }
            // In a jar of its own, as pollQR asks: whatever comes with a late answer (the box long
            // closed, someone signed in) never lands in the session in use.
            return try await c.detached(session: nil).call("POST", "auth/qr/start", json: username.isEmpty ? [:] : ["username": username])
        }
    }
    /// approved (and signed in), incomplete (approved, but the session did not come with it: not
    /// signed in), denied, expired, unknown or waiting. Asked only of the server
    /// that made the request (`issuer`, the client startQR used): another one chosen since, or
    /// the same address saved again, and nothing is sent.
    /// Asked in a jar of its own: the session an approval sets lands there, and is moved into the
    /// app's client only when this poll still stands as it ends: not cancelled (the box gone, a
    /// new code), the same server, and no sign-in or out since it was sent. Otherwise it is let
    /// go of with that jar, and the session in use, whoever's, is left as it is.
    func pollQR(_ q: QRSignIn, issuer: APIClient) async throws -> String {
        struct Reply: Decodable { let status: String; let user: User? }
        let c = issuer
        guard c === client else { throw CancellationError() }
        let mine = signIns, own = c.detached(session: nil)
        let (d, _) = try await on(c) { try await own.send(own.makeRequest("GET", "auth/qr/poll", query: ["id": q.id], headers: ["X-QR-Poll": q.poll])) }
        if Task.isCancelled || mine != signIns { throw CancellationError() }
        let r: Reply = try c.decode(d)
        guard r.status == "approved" else { return r.status }
        // Approved signs in only with the account it names and the session this very request was
        // given (its jar began without one, so one in use before does not count). With either
        // missing nothing is signed in, kept or started, the session in use stays as it is, and
        // the box is told ("incomplete") so that it says so and shows a new code.
        guard let u = r.user, let s = own.sessionCookie, !s.isEmpty else { return "incomplete" }
        c.adoptSession(s)
        signedIn(u)
        return r.status
    }

    /// Signed out here at once: the account, the kept session and its cookie, the login key and
    /// the live line of this server go before the server is told, so no check or reply on its
    /// way can bring them back, and a check resting between tries ends. The server is told in a
    /// jar of its own holding only the session being signed out of (its CSRF token is fetched
    /// there too): a sign-in meanwhile is never sent as the one to end, and what the server's
    /// answer clears is that jar alone. With no session there is nothing to tell.
    func logout() async {
        signIns += 1; outs += 1
        let c = client, origin = config.origin
        let ending = c.sessionCookie ?? Keychain.load(account: origin)
        let away = ending.map { c.detached(session: $0) }
        c.clearCookies()
        // A client of its own from here on: an answer still on its way to the old one (a cookie
        // the server refreshes on any signed-in request) lands in the old jar, not in this one.
        client = makeClient(config)
        nap?.cancel()
        // Signing out on the phone unbinds it on the server: its login key is no good any more.
        Keychain.delete(account: "loginKey " + origin)
        remember(nil)
        connectionTrouble = false
        stopLive()
        Keychain.delete(account: origin)
        PreviewFile.clearCache()
        user = nil
        phase = .signedOut
        if let away { _ = try? await away.call("POST", "auth/logout") }
    }

    private func signedIn(_ u: User) {
        signIns += 1
        user = u
        // The language follows the account (auth.js): another one signed in, or changed elsewhere.
        if let lang = u.language, !lang.isEmpty { UserDefaults.standard.set(lang == "en" ? "en" : "zh-TW", forKey: "language") }
        if let c = client.sessionCookie { Keychain.save(c, account: keychainAccount) }
        remember(u)
        phase = .signedIn
        startLive()
    }

    private func forgetSession() {
        remember(nil)
        connectionTrouble = false
        stopLive()
        Keychain.delete(account: keychainAccount)
        client.clearCookies()
        PreviewFile.clearCache()
    }

    /// A request came back 401: the session ended elsewhere.
    /// Asked once more first (auth.js verifyAuth): one refused answer alone does not sign out.
    func sessionEnded() {
        guard phase == .signedIn, !verifying else { return }
        verifying = true
        let mine = signIns, c = client
        Task {
            defer { verifying = false }
            do {
                let r: AuthReply = try await c.get("auth/verify", timeout: 8)
                // Signed out, or in again, or another server, meanwhile: this answer is the old sign-in's.
                guard mine == signIns, c === client, phase == .signedIn else { return }
                if let u = r.user { user = u; remember(u); if live?.isConnected != true { try? await Task.sleep(for: .seconds(2)); if phase == .signedIn, mine == signIns { startLive() } }; return }
            } catch let e as APIError where e.status == 401 || e.status == 403 {
            } catch { return }
            guard mine == signIns, c === client, phase == .signedIn else { return }
            forgetSession(); user = nil; phase = .signedOut
        }
    }
    @ObservationIgnored private var verifying = false
    @ObservationIgnored private var signIns = 0
    /// Counts sign-outs: a check that was on its way across one changes nothing, and asks no more.
    @ObservationIgnored private var outs = 0

    // MARK: live updates

    func startLive() {
        stopLive()
        let s = LiveSocket(client: client)
        s.onEvent = { [weak self] ev in
            guard let self else { return }
            switch ev {
            case .changed: self.changeTick &+= 1
            case .version(let b): self.serverBuild = b
            case .connected(let b): self.liveConnected = true; if let b { self.serverBuild = b }
            case .signedOut: self.sessionEnded()
            }
        }
        live = s
        s.start()
        if let v = currentView { s.view(v) }
        fallbackPoll = Task { [weak self] in
            var waited = 0.0, beat = 0.0
            while !Task.isCancelled {
                // Without the socket every 1.2 s, with it once in 20 s regardless (agent-chat.js tick).
                try? await Task.sleep(for: .milliseconds(1200))
                guard let self, !Task.isCancelled else { return }
                self.liveConnected = self.live?.isConnected ?? false
                waited += 1.2
                // The server forgets who is watching after 5 s (agent-chat.js tick: every 2 s).
                beat += 1.2
                if self.liveConnected, beat >= 2, let v = self.currentView { beat = 0; self.live?.view(v) }
                guard !self.liveConnected || waited >= 20, !self.client.reading else { continue }
                waited = 0
                self.changeTick &+= 1
            }
        }
    }

    func stopLive() {
        live?.stop(); live = nil
        fallbackPoll?.cancel(); fallbackPoll = nil
        liveConnected = false
    }

    /// Which agent or group is on screen (marks read, holds back pushes for it).
    func viewing(_ id: String?) {
        currentView = id
        live?.view(id)
    }

    func scenePhase(_ p: ScenePhase) {
        // On the sign-in page after the server could not be reached: coming back asks again with
        // the kept session, as the PWA does when it is opened again.
        if phase == .signedOut, p == .active, !rechecking, Keychain.load(account: keychainAccount) != nil {
            rechecking = true
            Task { await recheck(); rechecking = false }
            return
        }
        guard phase == .signedIn else { return }
        switch p {
        case .active: startLive(); changeTick &+= 1
        case .background: stopLive()
        default: break
        }
    }
}
