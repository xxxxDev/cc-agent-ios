import SwiftUI

struct LoginView: View {
    @Environment(AppState.self) private var app
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""
    @State private var ticket: String?
    @State private var busy = false
    @State private var error: String?
    @State private var showServer = false
    @State private var nameGiven = false
    @State private var showQR = false
    @State private var pageWidth: CGFloat = 0
    /// The address typed on the first start, before any is kept.
    @State private var address = ""
    /// Counts the servers chosen here: a step begun on the one before neither ends this one's
    /// wait nor leaves its words on it.
    @State private var flow = 0
    @FocusState private var focus: Field?
    enum Field { case server, user, pass, code }

    /// LoginPage.vue: the name alone in the middle of the page, then a white pill, the note
    /// under it; on a computer one column of 480. The server address is the app's own (top right).
    private static var statusTop: CGFloat {
        let w = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }
        return w?.safeAreaInsets.top ?? 0
    }

    var body: some View {
        NavigationStack {
            GeometryReader { g in
                ScrollView {
                    VStack(spacing: 0) {
                        if showQR { QRSignInBox(username: username.trimmingCharacters(in: .whitespaces)).padding(.bottom, 16) }
                        Text("CC Agent").font(.system(size: 28, weight: .semibold)).foregroundStyle(DP.text)
                            .padding(.bottom, 25)
                        form
                    }
                    .frame(maxWidth: 480)
                    // The PWA's login screen sits 68 higher than the middle under the bar.
                    .padding(.bottom, 136)
                    .frame(maxWidth: .infinity, minHeight: g.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: g.size.width, initial: true) { _, w in pageWidth = w }
            }
            .background(Color.mode(0x000000, 0xF2F2F7).ignoresSafeArea())
            // Under the status bar the page colour (the PWA's theme-color), black below.
            .overlay(alignment: .top) {
                DP.page.frame(height: Self.statusTop).ignoresSafeArea(edges: .top).allowsHitTesting(false)
            }
            .toolbar {
                if app.hasServer {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showServer = true } label: { Image(systemName: "server.rack") }
                            .accessibilityLabel(L.t("伺服器位址", "Server address"))
                    }
                }
            }
            .sheet(isPresented: $showServer) { ServerAddressSheet() }
            // Another server: the steps begun on the one before are over (AppState drops their answers).
            .onChange(of: app.config.origin) { _, _ in flow += 1; busy = false; startOver(nil) }
            // No keyboard on arrival: the PWA's login page waits for a tap (LoginPage.vue).
        }
    }

    // MARK: the steps

    @ViewBuilder private var form: some View {
        if !app.hasServer {
            // The first start: this CC Agent's own address, before anything is sent.
            pill { TextField("", text: $address, prompt: prompt(ServerConfig.placeholder))
                .accessibilityIdentifier("login.server").keyboardType(.URL).textContentType(.URL)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .focused($focus, equals: .server).submitLabel(.next).onSubmit(useAddress) }
            mainButton(L.t("繼續", "Continue"), enabled: !address.trimmingCharacters(in: .whitespaces).isEmpty, id: "login.serverNext", action: useAddress)
            note(L.t("輸入你的 CC Agent 網址。", "Enter your CC Agent address."))
        } else if let ticket {
            pill { TextField("", text: $code, prompt: prompt(L.t("6 位數驗證碼", "6-digit code")))
                .textContentType(.oneTimeCode).keyboardType(.asciiCapable)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .focused($focus, equals: .code).onSubmit { submitCode(ticket) } }
            mainButton(L.t("登入", "Sign in"), enabled: !code.trimmingCharacters(in: .whitespaces).isEmpty) { submitCode(ticket) }
            note(L.t("輸入驗證器 App 顯示的驗證碼；手機不在身邊可以輸入備用碼。", "Enter the code your authenticator app shows; without your phone, enter a recovery code."))
            link(L.t("改用其他帳號登入", "Sign in as someone else")) { startOver(nil) }
        } else if nameGiven {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(username.trimmingCharacters(in: .whitespaces)).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
                Button(L.t("換帳號", "Change")) { startOver(nil) }.font(.system(size: 13)).foregroundStyle(DP.accentBlue)
                    .buttonStyle(.plain).accessibilityIdentifier("login.change")
            }
            .padding(.bottom, 10)
            pill { SecureField("", text: $password, prompt: prompt(L.t("密碼", "Password")))
                .accessibilityIdentifier("login.password").textContentType(.password)
                .focused($focus, equals: .pass).submitLabel(.go).onSubmit(signIn) }
            mainButton(L.t("登入", "Sign in"), enabled: !password.isEmpty, id: "login.submit", action: signIn)
            note(nil)
            // A computer's screen only (LoginPage.vue: 768 or wider), and only once it is asked for.
            if pageWidth >= 768, !showQR { link(L.t("改用手機掃碼登入", "Scan with a phone instead")) { showQR = true }.accessibilityIdentifier("login.scan") }
        } else {
            pill { TextField("", text: $username, prompt: prompt(L.t("帳號", "Username")))
                .accessibilityIdentifier("login.username").textContentType(.username)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .focused($focus, equals: .user).submitLabel(.next).onSubmit(next) }
            mainButton(L.t("繼續", "Continue"), enabled: !username.trimmingCharacters(in: .whitespaces).isEmpty, id: "login.next", action: next)
            note(L.t("登入你的 AI 工作空間。", "Sign in to your AI workspace."))
        }
    }

    private func prompt(_ t: String) -> Text { Text(t).foregroundStyle(DP.text2) }

    /// .login-inputs: a 44 pt capsule at 8 % with a soft inner ring, 16 in from the sides.
    private func pill<F: View>(@ViewBuilder _ field: () -> F) -> some View {
        field()
            .font(.system(size: 17)).foregroundStyle(DP.text)
            .padding(.horizontal, 20).frame(height: 44)
            .background(Capsule().fill(DP.card))
            .overlay(Capsule().strokeBorder(DP.ringSoft, lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.bottom, 25)
    }

    /// .login-btn: the white pill, black 16 pt semibold, 20 in from the sides.
    private func mainButton(_ t: String, enabled: Bool, id: String? = nil, action: @escaping () -> Void) -> some View {
        Button { if enabled { action() } } label: {
            Text(busy ? L.t("登入中...", "Signing in...") : t)
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.onAccent)
                .frame(maxWidth: .infinity).frame(height: 44)
                .background(Capsule().fill(DP.accent))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        // Always the white pill, as the PWA's; an empty field just does nothing.
        .disabled(busy)
        .padding(.horizontal, 20)
        .accessibilityIdentifier(id ?? "")
    }

    /// .block-footer: 14 pt grey, centred, 320 wide; the error in red in its place.
    private func note(_ t: String?) -> some View {
        Text(error ?? t ?? " ")
            .font(.system(size: 14)).foregroundStyle(error != nil ? DP.red : Color(hex: 0x8E8E93))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320, minHeight: 34, alignment: .top)
            .padding(.top, 10)
    }

    private func link(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(t, action: action).font(.system(size: 14)).foregroundStyle(DP.accentBlue).buttonStyle(.plain).padding(.top, 10)
    }

    /// The address is checked against the server before it is kept: one that is not a CC Agent's
    /// own (a local network IP, say) is said so, never changed into another.
    private func useAddress() {
        guard !busy else { return }
        let u: URL
        switch ServerConfig.check(ServerConfig.typed(address)) {
        case .success(let url): u = url
        case .failure(let p): error = ServerAddressSheet.text(p); return
        }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await APIClient.probe(ServerConfig(baseURL: u)); await app.setServer(u); focus = .user }
            catch { self.error = errorText(error) }
        }
    }

    /// The name is given: on to the password (login/start says what the account can use).
    private func next() {
        guard !busy, !username.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        busy = true; error = nil
        let n = flow, c = app.client
        Task {
            defer { if n == flow { busy = false } }
            do { _ = try await c.call("POST", "auth/login/start", json: ["username": username.trimmingCharacters(in: .whitespaces)]) }
            catch let e as APIError where e.status == 429 { if n == flow { error = Self.tooMany }; return }
            catch let e as APIError where ["INVALID_HOST", "ORIGIN_NOT_ALLOWED"].contains(e.code ?? "") { if n == flow { error = e.message }; return }
            catch {}
            guard n == flow else { return }
            nameGiven = true
            focus = .pass
        }
    }
    private func startOver(_ message: String?) {
        nameGiven = false; showQR = false; password = ""; ticket = nil; code = ""; error = message; focus = .user
    }

    private func signIn() {
        guard !busy else { return }
        busy = true; error = nil
        let n = flow
        Task {
            defer { if n == flow { busy = false } }
            do {
                switch try await app.login(username: username.trimmingCharacters(in: .whitespaces), password: password) {
                case .signedIn: password = ""
                case .needCode(let t): if n == flow { ticket = t; focus = .code }
                }
            } catch is CancellationError {
            } catch { if n == flow { self.error = Self.message(error) } }
        }
    }

    private func submitCode(_ t: String) {
        guard !busy else { return }
        busy = true; error = nil
        let n = flow
        Task {
            defer { if n == flow { busy = false } }
            do { try await app.submitCode(ticket: t, code: code.trimmingCharacters(in: .whitespaces)); password = "" }
            catch is CancellationError {}
            catch _ where n != flow {}
            catch let e as APIError where e.code == "TICKET_GONE" {
                // Five wrong codes, or five minutes: from the start again.
                startOver(L.t("請重新輸入帳號密碼", "Enter your username and password again"))
            } catch let e as APIError where e.status == 400 && e.code == nil && !e.message.isEmpty {
                // At the code step the server's own words, not the password's.
                self.error = e.message
            } catch { self.error = Self.message(error) }
        }
    }

    static var tooMany: String { L.t("嘗試次數過多，請稍後再試。", "Too many attempts. Please try again later.") }
    static func message(_ e: Error) -> String {
        guard let a = e as? APIError else { return e.localizedDescription }
        switch (a.status, a.code) {
        case (_, "CODES_SPENT"): return L.t("今天驗證碼輸錯太多次，今天不再接受驗證器的碼，請改用備用碼、通行密鑰或手機掃碼", "Too many wrong codes today: no authenticator code is taken until tomorrow. Use a recovery code, a passkey or QR sign-in.")
        case (429, _): return tooMany
        case (_, "WRONG_CODE"): return L.t("驗證碼不正確", "That code is not right")
        case (_, "NEED_CODE"): return L.t("請輸入你的驗證碼或備用碼。", "Enter your code or a recovery code.")
        case (_, "INVALID_HOST"), (_, "ORIGIN_NOT_ALLOWED"): return a.message
        case (400, _), (401, _): return L.t("登入失敗，請確認帳號密碼。", "Sign-in failed. Please check your username and password.")
        default: return a.message.isEmpty ? L.t("登入失敗，請確認帳號密碼。", "Sign-in failed. Please check your username and password.") : a.message
        }
    }
}

/// Sign in by scanning this with a phone bound as a login key (LoginPage.vue .qr-login): a new
/// request when one lapses or is refused; none while the app is out of sight.
struct QRSignInBox: View {
    let username: String
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var phase
    @State private var request: AppState.QRSignIn?
    /// The server's client that made `request`: it alone is asked about it.
    @State private var issuer: APIClient?
    @State private var image: UIImage?
    @State private var state = "loading"
    @State private var left = 60

    private var note: String { Self.note(state, left: left) }
    static func note(_ state: String, left: Int) -> String {
        switch state {
        case "denied": return L.t("手機拒絕了這次登入", "The phone refused this sign-in")
        case "incomplete": return L.t("已核准，但這台裝置沒有收到登入資料，請再掃一次", "Approved, but the sign-in did not reach this device. Scan again.")
        case "error": return L.t("暫時無法產生 QR code", "Could not make a QR code right now")
        case "loading": return L.t("產生中…", "Making…")
        default: return L.t("手機：設定 → 掃碼登入 → 掃描", "On the phone: Settings → QR sign-in → Scan") + " · \(left) " + L.t("秒後更新", "s until refreshed")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(.white)
                if let image { Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(10) }
            }
            .frame(width: 208, height: 208).opacity(state == "waiting" ? 1 : 0.25)
            Text(L.t("用手機 CC Agent 掃描登入", "Scan with CC Agent on your phone to sign in")).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text).padding(.top, 12)
            if state == "waiting", let code = request?.code, !code.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L.t("手機上選這個數字", "On the phone, pick")).font(.system(size: 14))
                    Text(code).font(.system(size: 22, weight: .bold)).kerning(2)
                }
                .foregroundStyle(DP.text).padding(.top, 8)
            }
            Text(note).font(.system(size: 13)).foregroundStyle(DP.text2).padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine).accessibilityIdentifier("login.qr")
        .task { await run() }
    }

    private func run() async {
        var polled = 0
        while !Task.isCancelled {
            if phase == .background { request = nil; state = "loading"; await pause(1); continue }
            // Another server, or the same address saved again: this request is not its.
            if let i = issuer, i !== app.client { request = nil; issuer = nil; state = "loading" }
            guard let q = request, let from = issuer else {
                do {
                    let c = app.client
                    let made = try await app.startQR(username: username)
                    guard !Task.isCancelled else { return }
                    request = made; issuer = c; left = made.expiresIn; polled = 0
                    image = qrImage(app.config.origin + "/?qr=" + made.id.urlPath)
                    state = "waiting"
                } catch is CancellationError { continue
                } catch { state = "error"; await pause(60) }
                continue
            }
            await pause(1)
            // Gone from the screen while waiting (the sleep's cancel is not thrown on): nothing more is asked.
            if Task.isCancelled { return }
            left -= 1; polled += 1
            if left <= 0 { request = nil; continue }
            guard polled % 2 == 0, let status = try? await app.pollQR(q, issuer: from) else { continue }
            switch status {
            case "approved": return
            case "denied": state = "denied"; request = nil; await pause(3)
            // Approved without the session: not signed in. Said, and a new code follows.
            case "incomplete": state = "incomplete"; request = nil; await pause(4)
            case "expired": request = nil
            // Gone early: wait before asking again, so a flood does not spend this address's caps.
            case "unknown": state = "loading"; request = nil; await pause(15)
            default: break
            }
        }
    }
    private func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
}

struct ServerAddressSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?
    @State private var busy = false
    /// The server in use is being left for the other: from here on there is no calling it off.
    @State private var leaving = false
    @State private var attempt: Attempt?
    /// One press of 儲存, until it is called off: 取消 does, while it is on its way the sheet cannot be pulled down.
    private final class Attempt { var live = true }

    static var invalidText: String { L.t("網址格式不對，請輸入像 \(ServerConfig.placeholder) 這樣的網址", "Not a valid address; enter one like \(ServerConfig.placeholder)") }
    static func text(_ p: ServerConfig.AddressProblem) -> String {
        switch p {
        case .invalid: return invalidText
        case .needsHTTPS: return L.t("另一台電腦上的 CC Agent 要用 https 網址連線；http 只限同一台裝置上的 localhost 或 127.0.0.1。", "A CC Agent on another computer needs an https address; http is only for localhost or 127.0.0.1 on this same device.")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(ServerConfig.placeholder, text: $text)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                } footer: {
                    Text(L.t("你的 CC Agent 網址。", "Your CC Agent address."))
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                if leaving { Text(L.t("正在離開目前的伺服器…", "Leaving the current server…")).foregroundStyle(.secondary) }
            }
            .navigationTitle(L.t("伺服器位址", "Server address"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L.t("取消", "Cancel")) { callOff(); dismiss() }.disabled(leaving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.t("儲存", "Save")) { save() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .onAppear { text = app.hasServer ? app.config.origin : "" }
            .onDisappear { callOff() }
        }
    }

    /// An answer still to come changes nothing any more. Once the old server is being left it is too late.
    private func callOff() { if !leaving { attempt?.live = false } }

    /// Kept only once the server answers on it (APIClient.probe); a refused one is said, not changed.
    /// The address in use, signed in there: nothing changes, so nothing is asked or signed in anew.
    private func save() {
        let u: URL
        switch ServerConfig.check(ServerConfig.typed(text)) {
        case .success(let url): u = url
        case .failure(let p): problem = Self.text(p); return
        }
        if app.phase == .signedIn, app.config.isSame(as: u) { dismiss(); return }
        let mine = Attempt()
        attempt = mine; busy = true; problem = nil
        Task {
            do { try await APIClient.probe(ServerConfig(baseURL: u)) }
            catch { if mine.live { busy = false; problem = errorText(error) }; return }
            guard mine.live else { return }
            leaving = true
            await app.setServer(u)
            dismiss()
        }
    }
}
