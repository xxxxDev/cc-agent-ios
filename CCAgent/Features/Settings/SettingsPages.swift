import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

// Settings sub-pages, ported from the PWA: ScanLoginPage.vue, DevicesPage.vue,
// PasskeysPage.vue, TwoStepPage.vue and ChangePasswordPage.vue, with the helpers they use
// (js/qrLogin.js, js/passkeys.js, js/auth.js). Texts are the PWA's ct()/t() strings.

private let productName = "CC Agent"

// MARK: - Shared helpers

/// "11/25 09:05" in local time, as the pages' day() writes it; empty for no date.
private func shortDay(_ iso: String?) -> String {
    guard let iso, !iso.isEmpty else { return "" }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var d = f.date(from: iso)
    if d == nil { f.formatOptions = [.withInternetDateTime]; d = f.date(from: iso) }
    guard let d else { return "" }
    let c = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: d)
    return "\(c.month ?? 0)/\(c.day ?? 0) " + String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

/// A short, readable name for a browser's user agent: "Mac · Chrome" (qrLogin.js describeAgent).
private func describeAgent(_ ua: String) -> String {
    func has(_ s: String) -> Bool { ua.contains(s) }
    let os = has("iPhone") ? "iPhone" : has("iPad") ? "iPad" : has("Android") ? "Android" : (has("Mac OS X") || has("Macintosh")) ? "Mac" : has("Windows") ? "Windows" : has("Linux") ? "Linux" : ""
    let browser = has("Edg/") ? "Edge" : (has("CriOS") || has("Chrome/")) ? "Chrome" : (has("FxiOS") || has("Firefox/")) ? "Firefox" : has("Safari/") ? "Safari" : ""
    let s = [os, browser].filter { !$0.isEmpty }.joined(separator: " · ")
    if !s.isEmpty { return s }
    return ua.isEmpty ? "?" : String(ua.prefix(40))
}

private var codesSpentText: String { L.t("今天驗證碼輸錯太多次，今天不再接受驗證器的碼，請改用備用碼", "Too many wrong codes today: no authenticator code is taken until tomorrow. Use a recovery code.") }
private var tooManyText: String { L.t("嘗試次數過多，請稍後再試。", "Too many attempts. Please try again later.") }
private var needCodeText: String { L.t("請輸入你的驗證碼或備用碼。", "Enter your code or a recovery code.") }
private var wrongCodeText: String { L.t("驗證碼不正確", "That code is not right") }
private var wrongPasswordText: String { L.t("密碼不正確", "Wrong password") }
private var codeLabel: String { L.t("驗證碼或備用碼", "Code or recovery code") }
private var passwordLabel: String { L.t("密碼", "Password") }

/// This phone's login key (qrLogin.js loginKey): its id and secret, kept on this device
/// only, in the Keychain, one per server.
private struct LoginKey: Codable, Equatable {
    let id: String
    let secret: String
    var name: String?
}

@MainActor private enum LoginKeyStore {
    static func account(_ app: AppState) -> String { "loginKey " + app.config.origin }
    static func load(_ app: AppState) -> LoginKey? {
        guard let s = Keychain.load(account: account(app)), let k = try? JSONDecoder().decode(LoginKey.self, from: Data(s.utf8)),
              !k.id.isEmpty, !k.secret.isEmpty else { return nil }
        return k
    }
    static func save(_ key: LoginKey?, _ app: AppState) {
        if let key, let d = try? JSONEncoder().encode(key) { Keychain.save(String(decoding: d, as: UTF8.self), account: account(app)) }
        else { Keychain.delete(account: account(app)) }
    }
}

// MARK: - Form pieces (f7-list-input, f7-block, f7-button fill round large)

/// An inset list of inputs: as every list on these pages, each field is its own card,
/// 10 pt apart.
private struct SPFormCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 10) { content }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 25)
            .padding(.top, 35)
    }
}

private struct SPFormDivider: View {
    // The fields are separate cards, so nothing is drawn between them.
    var body: some View { EmptyView() }
}

/// One f7-list-input: the label over the field, 16 pt in.
private struct SPFormField: View {
    var label: String
    @Binding var text: String
    var secure = false
    var placeholder = ""
    var content: UITextContentType? = nil
    var keyboard: UIKeyboardType = .default
    var maxLength: Int? = nil
    var submit: (() -> Void)? = nil

    var body: some View {
        // F7's list input: 64 high, a 12 label 16 high, a 16 field and its #a9a9a9 placeholder.
        ListInput(label: label) {
            Group {
                if secure { SecureField("", text: $text, prompt: inputPrompt(placeholder)) } else { TextField("", text: $text, prompt: inputPrompt(placeholder)) }
            }
            .textContentType(content).keyboardType(keyboard)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(submit == nil ? .next : .go)
            .onSubmit { submit?() }
            .onChange(of: text) { _, v in if let m = maxLength, v.count > m { text = String(v.prefix(m)) } }
            .accessibilityLabel(label)
        }
        .dpCard()
    }
}

/// f7-button round large: filled in the accent colour, or a plain one on a soft fill.
private struct SPBigButton: View {
    var title: String
    var fill = true
    var tint: Color? = nil
    var disabled = false
    var action: () -> Void
    var body: some View {
        // A disabled f7 button is the same button at 0.55 opacity; the system's own dimming
        // of a disabled Button would darken it twice.
        Text(title).font(.system(size: 17, weight: .semibold))
            .foregroundStyle(fill ? DP.onAccent : (tint ?? DP.text))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Capsule().fill(fill ? DP.accent : DP.text.opacity(0.15)))
            .contentShape(Capsule())
            .opacity(disabled ? 0.55 : 1)
            .onTapGesture { if !disabled { action() } }
            .accessibilityElement().accessibilityLabel(title).accessibilityAddTraits(.isButton)
            .accessibilityAction { if !disabled { action() } }
        .padding(.horizontal, 20)
    }
}

/// An f7-block of text: grey notes, red errors, the page's 20 pt inset.
private struct SPBlockText: View {
    var text: String
    var size: CGFloat = 14
    var color: Color = DP.grey
    var center = false
    var top: CGFloat = 35
    var body: some View {
        Text(text).font(.system(size: size)).lineSpacing(size * 0.4).foregroundStyle(color)
            .multilineTextAlignment(center ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: center ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DP.hInset).padding(.top, top)
    }
}

/// f7-block-title: 16 pt semibold, 10 pt above what it names.
private struct SPBlockTitle: View {
    var text: String
    var top: CGFloat = 35
    var body: some View {
        Text(text).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
            .padding(.horizontal, DP.hInset).padding(.top, top).padding(.bottom, 10)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row's text action on the right ("解除", "登出", "刪除") or its green marker ("這支").
private struct SPRowAction: View {
    var title: String
    var action: () -> Void
    var body: some View {
        Button(title, action: action).font(.system(size: 14)).foregroundStyle(Color(hex: 0xFF453A)).buttonStyle(.plain)
    }
}

private struct SPRowMarker: View {
    var text: String
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(DP.green) }
}

// MARK: - Scan to sign in (ScanLoginPage.vue)

/// A computer's sign-in request, as GET /auth/qr/:id shows it to a bound phone.
private struct QRRequest: Identifiable {
    let id: String
    let ip: String
    let ua: String
    let choices: [String]
    let sameNetwork: Bool
}

/// The request a scanned code names: this server's own sign-in link only, with ?qr= of
/// 24 URL-safe characters (qrLogin.js requestIdFrom).
func qrRequestId(from text: String, origin: String) -> String? {
    func originOf(_ s: String) -> String? {
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased(), !host.isEmpty else { return nil }
        let port = c.port
        let isDefault = port == nil || (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
        return isDefault ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port!)"
    }
    let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let mine = originOf(origin), let theirs = originOf(s), mine == theirs,
          let id = URLComponents(string: s)?.queryItems?.first(where: { $0.name == "qr" })?.value,
          id.wholeMatch(of: /[A-Za-z0-9_-]{24}/) != nil else { return nil }
    return id
}

struct ScanLoginView: View {
    @Environment(AppState.self) private var app
    @State private var loaded = false
    @State private var bound: LoginKey?
    @State private var name = ""
    @State private var password = ""
    @State private var code = ""
    @State private var busy = false
    @State private var error = ""
    @State private var scanning = false
    @State private var scannedId: String?
    @State private var request: QRRequest?
    @State private var confirm: ConfirmRequest?

    private var twoStep: Bool { app.user?.twoStep == true }
    private var defaultName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    private var unboundText: String { L.t("這支手機已被解除綁定，請重新綁定", "This phone was unbound; bind it again") }
    private var expiredText: String { L.t("這個 QR code 已過期，請重新整理電腦上的登入頁", "This QR code has expired; refresh the sign-in page on the computer") }
    private var cameraText: String { L.t("無法使用相機，請到系統設定允許 \(productName) 使用相機", "The camera is unavailable; allow \(productName) to use it in the system settings") }

    var body: some View {
        SPage(title: L.t("掃碼登入", "QR sign-in"), large: false) {
            if let b = bound { boundView(b) } else { bindView }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            bound = LoginKeyStore.load(app)
            if name.isEmpty { name = defaultName }
        }
        .fullScreenCover(isPresented: $scanning, onDismiss: {
            if let id = scannedId { scannedId = nil; Task { await open(id) } }
        }) {
            QRScannerScreen(cameraText: cameraText) { text in scanned(text) } close: { scanning = false }
        }
        .fullScreenCover(item: $request) { r in
            QRConfirmSheet(request: r, account: app.user?.displayName ?? "", busy: busy) { approve, c in
                Task { await decide(approve, c) }
            }
            .presentationBackground(.clear)
        }
        .confirmDialog($confirm)
    }

    // Not bound yet: what binding does, the form, the button.
    @ViewBuilder private var bindView: some View {
        intro(emoji: "📱", heading: L.t("把這支手機設為登入鑰匙", "Make this phone a login key")) {
            Text(L.t("綁定後，可以掃電腦上的 QR code 直接登入，不用輸入密碼。", "Once bound, scan the QR code on a computer to sign it in without a password."))
                .font(.system(size: 15)).foregroundStyle(DP.text)
            Text(L.t("在這支手機登出後，綁定會一起解除，要再綁定一次。", "Signing out on this phone unbinds it; bind it again after."))
                .font(.system(size: 13)).foregroundStyle(DP.grey)
        }
        SPFormCard {
            SPFormField(label: L.t("裝置名稱", "Device name"), text: $name, maxLength: 40)
            SPFormDivider()
            SPFormField(label: L.t("目前密碼", "Current password"), text: $password, secure: true, content: .password, submit: twoStep ? nil : { if canBind { Task { await bind() } } })
            if twoStep {
                SPFormDivider()
                SPFormField(label: codeLabel, text: $code, content: .oneTimeCode, submit: { if canBind { Task { await bind() } } })
            }
        }
        SPBigButton(title: L.t("綁定這支手機", "Bind this phone"), disabled: !canBind) { Task { await bind() } }
            .padding(.top, 35)
            .accessibilityIdentifier("scan.bind")
        SPBlockText(text: L.t("重新綁定會取代先前的綁定，先前用它核准登入的電腦會被登出", "Binding again replaces the earlier binding, and the computers it let in are signed out"), size: 13, center: true, top: 12)
        if !error.isEmpty { SPBlockText(text: error, size: 13, color: Color(hex: 0xFF453A), center: true, top: 10).accessibilityAddTraits(.isStaticText) }
    }

    private var canBind: Bool { !busy && !password.isEmpty && (!twoStep || !code.trimmingCharacters(in: .whitespaces).isEmpty) }

    // Bound: the key's name, the scan button, the unbind row.
    @ViewBuilder private func boundView(_ b: LoginKey) -> some View {
        intro(emoji: "🔑", heading: b.name ?? defaultName) {
            Text(L.t("這支手機是登入鑰匙。電腦打開 \(productName) 登入頁時，掃描上面的 QR code。", "This phone is a login key. When a computer opens the \(productName) sign-in page, scan its QR code."))
                .font(.system(size: 15)).foregroundStyle(DP.text)
        }
        SPBigButton(title: L.t("掃描", "Scan")) { Task { await openCamera() } }
            .padding(.top, 35)
            .accessibilityIdentifier("scan.scan")
        if !error.isEmpty { SPBlockText(text: error, size: 13, color: Color(hex: 0xFF453A), center: true, top: 12) }
        SSection(title: nil) {
            Button(action: unbind) {
                HStack(spacing: 0) {
                    F7("xmark_circle", size: 28).foregroundStyle(DP.red).padding(.trailing, 16)
                    Text(L.t("解除這支手機", "Unbind this phone")).font(.system(size: 17)).foregroundStyle(DP.text)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .dpCard(DP.radiusCard)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("scan.unbind")
        }
    }

    /// f7-block strong inset scan-intro: the emoji, the heading, the text, centred on a card.
    private func intro<C: View>(emoji: String, heading: String, @ViewBuilder _ text: () -> C) -> some View {
        // .scan-intro: lines 1.4, the heading 6 under the 40 emoji, paragraphs 15 apart.
        VStack(spacing: 0) {
            Text(emoji).font(.system(size: 40)).frame(minHeight: 56)
            Text(heading).font(.system(size: 17, weight: .bold)).foregroundStyle(DP.text).frame(minHeight: 23.8).padding(.top, 6)
            VStack(spacing: 15) { text() }.lineSpacing(4.5).padding(.top, 15)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(maxWidth: .infinity)
        .dpCard()
        .padding(.horizontal, 16)  // f7-block strong inset: 16 in, not a list's 25
        .padding(.top, 30)
    }

    private func bind() async {
        guard canBind else { return }
        busy = true; error = ""
        defer { busy = false }
        let n = name.trimmingCharacters(in: .whitespaces)
        var body: [String: Any] = ["name": n.isEmpty ? defaultName : n, "password": password]
        let c = code.trimmingCharacters(in: .whitespaces)
        if !c.isEmpty { body["code"] = c }
        struct Device: Decodable { let id: String; let secret: String; let name: String? }
        struct Reply: Decodable { let device: Device }
        do {
            let r: Reply = try await app.client.call("POST", "auth/devices", json: JSONBody(body))
            let key = LoginKey(id: r.device.id, secret: r.device.secret, name: r.device.name ?? body["name"] as? String)
            LoginKeyStore.save(key, app)
            password = ""; code = ""
            bound = key
            app.say(L.t("已綁定這支手機", "This phone is bound"))
        } catch let e as APIError {
            // Too many tries from here is said as that, not as the server's own words.
            error = e.code == "CODES_SPENT" ? codesSpentText : e.status == 429 ? tooManyText : e.code == "NEED_CODE" ? needCodeText : e.code == "WRONG_CODE" ? wrongCodeText : e.status == 400 ? wrongPasswordText : e.message
        } catch { self.error = errorText(error) }
    }

    private func unbind() {
        confirm = ConfirmRequest(title: L.t("解除這支手機", "Unbind this phone"), text: L.t("解除後，這支手機就不能再核准登入。", "Once unbound, this phone can no longer approve sign-ins."), action: L.t("好", "OK")) {
            Task {
                do {
                    if let k = bound {
                        do { try await app.client.call("DELETE", "auth/devices/\(k.id)") }
                        catch let e as APIError where e.status == 404 {}
                    }
                    LoginKeyStore.save(nil, app)
                    bound = nil
                } catch { self.error = errorText(error) }
            }
        }
    }

    private func openCamera() async {
        error = ""
        guard DataScannerViewController.isSupported else {
            error = L.t("這台裝置無法掃描 QR code", "This device cannot scan QR codes"); return
        }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard DataScannerViewController.isAvailable else { error = cameraText; return }
        scanning = true
    }

    private func scanned(_ text: String) {
        if let id = qrRequestId(from: text, origin: app.config.origin) { scannedId = id }
        else { error = L.t("這不是 \(productName) 的登入 QR code", "This is not a \(productName) sign-in QR code") }
        scanning = false
    }

    private func forgetKey() {
        LoginKeyStore.save(nil, app)
        bound = nil
        error = unboundText
    }

    private func open(_ id: String) async {
        guard let key = bound else { forgetKey(); return }
        do {
            let req = app.client.makeRequest("GET", "auth/qr/\(id)", headers: ["X-Device-Id": key.id, "X-Device-Secret": key.secret])
            let (d, _) = try await app.client.send(req)
            let v: JSONValue = try app.client.decode(d)
            request = QRRequest(id: id, ip: v["ip"]?.string ?? "", ua: v["ua"]?.string ?? "",
                                choices: v["choices"]?.array?.compactMap(\.string) ?? [], sameNetwork: v["sameNetwork"]?.bool ?? false)
        } catch let e as APIError {
            if e.code == "DEVICE_NOT_BOUND" { forgetKey(); return }
            error = e.status == 404 ? expiredText : e.message
        } catch { self.error = errorText(error) }
    }

    private func decide(_ approve: Bool, _ pick: String?) async {
        guard let r = request else { return }
        guard let key = bound else { request = nil; forgetKey(); return }
        busy = true
        defer { busy = false }
        var body: [String: Any] = ["approve": approve, "deviceId": key.id, "secret": key.secret]
        if let pick { body["code"] = pick }
        do {
            try await app.client.call("POST", "auth/qr/\(r.id)/decide", json: JSONBody(body))
            app.say(approve ? L.t("已核准登入", "Sign-in approved") : L.t("已拒絕", "Refused"))
            request = nil
        } catch let e as APIError {
            request = nil
            if e.code == "DEVICE_NOT_BOUND" { forgetKey(); return }
            error = e.code == "WRONG_ACCOUNT" ? L.t("那台電腦要登入的是另一個帳號，這次登入已被拒絕", "That computer is signing in a different account; this sign-in was refused")
                : e.code == "WRONG_CODE" ? L.t("數字不對，這次登入已被拒絕", "Wrong number; this sign-in was refused")
                : e.status == 404 ? expiredText : e.message
        } catch { request = nil; self.error = errorText(error) }
    }
}

/// The camera, full screen, until a code is read: the dimmed frame, ✕, and the hint.
private struct QRScannerScreen: View {
    var cameraText: String
    var found: (String) -> Void
    var close: () -> Void
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !failed {
                QRScannerView(found: found, failed: { failed = true }).ignoresSafeArea()
            }
            GeometryReader { geo in
                let center = CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.44)
                ZStack {
                    Rectangle().fill(Color.black.opacity(0.5))
                        .mask {
                            ZStack {
                                Rectangle()
                                RoundedRectangle(cornerRadius: 20).frame(width: 240, height: 240).position(center).blendMode(.destinationOut)
                            }
                            .compositingGroup()
                        }
                    RoundedRectangle(cornerRadius: 20).strokeBorder(Color.white, lineWidth: 3)
                        .frame(width: 240, height: 240).position(center)
                    if failed {
                        Text(cameraText).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                            .multilineTextAlignment(.center).frame(width: 220).position(center)
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                HStack {
                    Button(action: close) {
                        F7("xmark", size: 22).foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.t("關閉", "Close"))
                    .accessibilityIdentifier("scanner.close")
                    Spacer()
                }
                .padding(.leading, 16).padding(.top, 16)
                Spacer()
                VStack(spacing: 4) {
                    Text(L.t("對準電腦上的 QR code", "Point at the QR code on the computer")).font(.system(size: 17, weight: .semibold))
                    Text(L.t("只會登入你自己的帳號", "It signs in only your own account")).font(.system(size: 14)).opacity(0.7)
                }
                .foregroundStyle(.white).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 60)
            }
        }
        .statusBarHidden(false)
    }
}

/// VisionKit's scanner, QR codes only; the first code read is handed over once.
private struct QRScannerView: UIViewControllerRepresentable {
    var found: (String) -> Void
    var failed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found, failed: failed) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                                           isPinchToZoomEnabled: true, isGuidanceEnabled: false, isHighlightingEnabled: false)
        vc.delegate = context.coordinator
        let coordinator = context.coordinator
        Task { @MainActor in
            do { try vc.startScanning() } catch { coordinator.failed() }
        }
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        context.coordinator.found = found
        context.coordinator.failed = failed
    }

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void
        var failed: () -> Void
        private var done = false
        init(found: @escaping (String) -> Void, failed: @escaping () -> Void) { self.found = found; self.failed = failed }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let b) = item, let text = b.payloadStringValue, !text.isEmpty {
                    done = true
                    dataScanner.stopScanning()
                    found(text)
                    return
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            failed()
        }
    }
}

/// Who is asking, before anything is let in: the device, its network, the account, the
/// numbers to pick from, and refusing.
private struct QRConfirmSheet: View {
    let request: QRRequest
    let account: String
    let busy: Bool
    let decide: (Bool, String?) -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 0) {
                Text("💻").font(.system(size: 40))
                Text(L.t("要讓這台裝置登入嗎？", "Let this device sign in?")).font(.system(size: 17, weight: .bold)).foregroundStyle(DP.text).padding(.top, 6)
                VStack(spacing: 0) {
                    line(L.t("裝置", "Device"), describeAgent(request.ua))
                    SPFormDivider()
                    line(L.t("網路", "Network"), request.ip)
                    SPFormDivider()
                    line(L.t("帳號", "Account"), account)
                }
                .dpCard()
                .padding(.vertical, 14)
                if !request.sameNetwork {
                    Text(L.t("這台裝置和你的手機不在同一個網路。若不是你正在操作的電腦，請拒絕。", "This device is not on your phone's network. If it is not the computer you are using, refuse."))
                        .font(.system(size: 13)).foregroundStyle(DP.orange).padding(.bottom, 8)
                }
                Text(L.t("選電腦登入頁上顯示的數字來登入。看不到那個畫面，就不是你正在用的電腦，請拒絕。", "Pick the number shown on the computer's sign-in page. If you cannot see that screen, it is not your computer: refuse."))
                    .font(.system(size: 13)).foregroundStyle(DP.grey).padding(.bottom, 12)
                HStack(spacing: 12) {
                    ForEach(request.choices, id: \.self) { c in
                        Button { decide(true, c) } label: {
                            Text(c).font(.system(size: 26, weight: .bold)).tracking(1).foregroundStyle(DP.text)
                                .frame(width: 84, height: 64)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255).opacity(0.18)))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(red: 120 / 255, green: 120 / 255, blue: 128 / 255).opacity(0.35), lineWidth: 1))
                        }
                        .buttonStyle(.plain).disabled(busy).opacity(busy ? 0.5 : 1)
                        .accessibilityIdentifier("confirm.code.\(c)")
                    }
                }
                .padding(.bottom, 14)
                SPBigButton(title: L.t("不是我，拒絕", "Not me, refuse"), fill: false, tint: Color(hex: 0xFF453A), disabled: busy) { decide(false, nil) }
                    .padding(.horizontal, -20)
                    .accessibilityIdentifier("confirm.deny")
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 20)
            .frame(maxWidth: 480)
            .background(UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20).fill(DP.page).ignoresSafeArea(edges: .bottom))
        }
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 17)).foregroundStyle(DP.text)
            Spacer(minLength: 12)
            Text(value).font(.system(size: 17)).foregroundStyle(DP.rowText).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 16).frame(minHeight: 44)
    }
}

// MARK: - Devices (DevicesPage.vue)

private struct LoginKeyDevice: Decodable, Identifiable {
    let id: String
    let name: String?
    let createdAt: String?
    let lastUsedAt: String?
}

private struct SignedInSession: Decodable, Identifiable {
    let id: String
    let method: String?
    let userAgent: String?
    let createdAt: String?
    let lastSeen: String?
    let current: Bool?
}

struct DevicesView: View {
    @Environment(AppState.self) private var app
    @State private var devices: [LoginKeyDevice] = []
    @State private var sessions: [SignedInSession] = []
    @State private var mine: String?
    @State private var confirm: ConfirmRequest?

    var body: some View {
        SPage(title: L.t("裝置", "Devices"), large: false) {
            SSection(title: L.t("可核准登入的手機", "Phones that approve sign-ins"), first: true) {
                if devices.isEmpty {
                    Text(L.t("還沒有綁定的手機", "No phone bound yet")).font(.system(size: 13)).foregroundStyle(DP.grey)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, DP.hInset - 25)
                } else {
                    ForEach(devices) { d in
                        SRow(icon: "device_phone_portrait", title: d.name ?? "", footer: keyFooter(d)) {
                            if d.id == mine { SPRowMarker(text: L.t("這支", "This one")) }
                            else { SPRowAction(title: L.t("解除", "Unbind")) { removeKey(d) } }
                        }
                    }
                }
            }
            SSection(title: L.t("登入中的裝置", "Signed-in devices")) {
                ForEach(sessions) { s in
                    SRow(icon: isHandheld(s.userAgent ?? "") ? "device_phone_portrait" : "desktopcomputer", title: sessionTitle(s), footer: sessionFooter(s)) {
                        if s.current == true { SPRowMarker(text: L.t("目前這台", "This device")) }
                        else { SPRowAction(title: L.t("登出", "Sign out")) { signOut(s) } }
                    }
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .confirmDialog($confirm)
    }

    private func isHandheld(_ ua: String) -> Bool { ua.contains("iPhone") || ua.contains("Android") || ua.contains("iPad") }
    private func keyFooter(_ d: LoginKeyDevice) -> String {
        "\(shortDay(d.createdAt)) " + L.t("綁定", "bound") + (d.lastUsedAt.map { _ in " · " + L.t("上次使用", "last used") + " " + shortDay(d.lastUsedAt) } ?? "")
    }
    private func sessionTitle(_ s: SignedInSession) -> String {
        if let ua = s.userAgent, !ua.isEmpty { return describeAgent(ua) }
        return L.t("較早登入的裝置", "A device signed in earlier")
    }
    private func sessionFooter(_ s: SignedInSession) -> String {
        let how = s.method == "qr" ? L.t("掃碼登入", "QR sign-in") : s.method == "passkey" ? L.t("通行密鑰登入", "Passkey sign-in") : L.t("密碼登入", "Password")
        var out = how
        if let c = s.createdAt, !c.isEmpty { out += " · " + shortDay(c) }
        if let l = s.lastSeen, !l.isEmpty { out += " · " + L.t("最近", "last seen") + " " + shortDay(l) }
        return out
    }

    private func load() async {
        struct Reply: Decodable { let devices: [LoginKeyDevice]?; let sessions: [SignedInSession]? }
        do {
            let r: Reply = try await app.client.get("auth/devices")
            devices = r.devices ?? []; sessions = r.sessions ?? []
            mine = LoginKeyStore.load(app)?.id
        } catch { alert(errorText(error)) }
    }

    private func alert(_ text: String) { confirm = ConfirmRequest(title: productName, text: text) }

    private func removeKey(_ d: LoginKeyDevice) {
        confirm = ConfirmRequest(title: L.t("解除", "Unbind") + " " + (d.name ?? ""), text: L.t("解除後，那支手機就不能再核准登入。", "Once unbound, that phone can no longer approve sign-ins."), action: L.t("好", "OK")) {
            Task {
                do {
                    try await app.client.call("DELETE", "auth/devices/\(d.id)")
                    if LoginKeyStore.load(app)?.id == d.id { LoginKeyStore.save(nil, app) }
                } catch { alert(errorText(error)) }
                await load()
            }
        }
    }

    private func signOut(_ s: SignedInSession) {
        confirm = ConfirmRequest(title: L.t("登出", "Sign out") + " " + sessionTitle(s), text: L.t("那台裝置會被登出，要重新登入才能使用。", "That device will be signed out and must sign in again."), action: L.t("好", "OK")) {
            Task {
                do { try await app.client.call("DELETE", "auth/sessions/\(s.id)") } catch { alert(errorText(error)) }
                await load()
            }
        }
    }
}

// MARK: - Passkeys (PasskeysPage.vue)

private struct Passkey: Decodable, Identifiable {
    let id: String
    let name: String?
    let createdAt: String?
    let lastUsedAt: String?
}

struct PasskeysView: View {
    @Environment(AppState.self) private var app
    @State private var passkeys: [Passkey] = []
    @State private var confirm: ConfirmRequest?

    var body: some View {
        SPage(title: L.t("通行密鑰", "Passkeys"), large: false) {
            SPBlockText(text: L.t("通行密鑰存在你的裝置或密碼管理工具裡，登入時用 Face ID、Touch ID、Windows Hello 或裝置密碼確認，不必輸入密碼和驗證碼。", "A passkey is kept on your device or in your password manager. You sign in by confirming with Face ID, Touch ID, Windows Hello or the device's passcode, with no password and no code."), top: 30)
            SSection(title: L.t("已建立的通行密鑰", "Your passkeys")) {
                if passkeys.isEmpty {
                    Text(L.t("還沒有通行密鑰", "No passkeys yet")).font(.system(size: 13)).foregroundStyle(DP.grey)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, DP.hInset - 25)
                } else {
                    ForEach(passkeys) { p in
                        SRow(icon: "checkmark_shield", title: p.name ?? "", footer: footer(p)) {
                            SPRowAction(title: L.t("刪除", "Delete")) { remove(p) }
                        }
                    }
                }
            }
            // Making a passkey needs the app's associated domain, which it does not have yet.
            SPBlockText(text: L.t("App 版還不能建立通行密鑰，請在網頁版建立。", "The app cannot create passkeys yet; create one on the web."))
                .accessibilityIdentifier("passkeys.unavailable")
        }
        .task { await load() }
        .refreshable { await load() }
        .confirmDialog($confirm)
    }

    private func footer(_ p: Passkey) -> String {
        "\(shortDay(p.createdAt)) " + L.t("建立", "created") + (p.lastUsedAt.map { _ in " · " + L.t("上次使用", "last used") + " " + shortDay(p.lastUsedAt) } ?? "")
    }

    private func load() async {
        struct Reply: Decodable { let passkeys: [Passkey]? }
        do { let r: Reply = try await app.client.get("auth/passkeys"); passkeys = r.passkeys ?? [] }
        catch { confirm = ConfirmRequest(title: productName, text: errorText(error)) }
    }

    private func remove(_ p: Passkey) {
        confirm = ConfirmRequest(title: L.t("刪除", "Delete") + " " + (p.name ?? ""), text: L.t("刪除後，這把通行密鑰就不能再登入。裝置或密碼管理工具裡的那一份要另外自己刪。", "Once deleted, this passkey no longer signs in. Remove the copy on your device or in your password manager yourself."), action: L.t("好", "OK")) {
            Task {
                do { try await app.client.call("DELETE", "auth/passkeys/\(p.id)") }
                catch { confirm = ConfirmRequest(title: productName, text: errorText(error)) }
                await load()
            }
        }
    }
}

// MARK: - Two-step sign-in (TwoStepPage.vue)

private struct TwoStepStatus: Decodable { let enabled: Bool?; let recoveryLeft: Int? }
private struct TwoStepSetup: Decodable { let secret: String; let uri: String }

/// A QR code drawn here (CoreImage), as qrSvg draws one in the PWA: the secret never
/// leaves the device for a service.
func qrImage(_ text: String) -> UIImage? {
    let f = CIFilter.qrCodeGenerator()
    f.message = Data(text.utf8)
    f.correctionLevel = "M"
    guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
          let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
    return UIImage(cgImage: cg)
}

struct TwoStepView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var status: TwoStepStatus?
    @State private var setup: TwoStepSetup?
    @State private var codes: [String] = []
    @State private var password = ""
    @State private var code = ""
    @State private var message = ""
    @State private var busy = false
    @State private var confirm: ConfirmRequest?

    var body: some View {
        SPage(title: L.t("兩步驟驗證", "Two-step sign-in"), large: false) {
            if !codes.isEmpty { codesView }
            else if status?.enabled == true { onView }
            else if let setup { setupView(setup) }
            else if status != nil { offView }
        }
        .task { await load(app.thisSignIn) }
        .confirmDialog($confirm)
    }

    // Just turned on: the recovery codes, shown this once.
    @ViewBuilder private var codesView: some View {
        SPBlockTitle(text: L.t("備用碼", "Recovery codes"), top: 30)
        SPBlockText(text: L.t("兩步驟驗證已開啟。請把這 10 組備用碼存到安全的地方：手機不在身邊時，每組可以代替驗證碼登入一次。離開這一頁後就不會再顯示。", "Two-step sign-in is on. Keep these 10 recovery codes somewhere safe: without your phone, each signs you in once in place of a code. They are not shown again after you leave this page."), top: 0)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 10) {
            ForEach(codes, id: \.self) { c in Text(c).font(.system(size: 16, design: .monospaced)).foregroundStyle(DP.text) }
        }
        .textSelection(.enabled)
        .padding(16).dpCard().padding(.horizontal, 25).padding(.top, 35)
        SPBigButton(title: L.t("複製備用碼", "Copy the recovery codes"), fill: false) {
            // This device only, and gone after two minutes: no Universal Clipboard, no lingering copy.
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: codes.joined(separator: "\n")]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            app.say(L.t("已複製", "Copied"))
        }
        .padding(.top, 35)
        SPBigButton(title: L.t("我存好了", "I have saved them")) { codes = [] }
            .padding(.top, 20)
    }

    @ViewBuilder private var onView: some View {
        SPBlockText(text: L.t("已開啟。用密碼登入時，還要輸入驗證器 App 的 6 位數驗證碼。掃碼登入不受影響。", "On. Signing in with a password also asks for the 6-digit code from your authenticator app. QR sign-in is not affected.")
                  + " " + L.t("備用碼還剩 \(status?.recoveryLeft ?? 0) 組。", "Recovery codes left: \(status?.recoveryLeft ?? 0)."),
                  color: DP.text, top: 30)
        SPBlockTitle(text: L.t("關閉兩步驟驗證", "Turn off two-step sign-in"))
        SPFormCard {
            SPFormField(label: passwordLabel, text: $password, secure: true, content: .password)
            SPFormDivider()
            SPFormField(label: codeLabel, text: $code, content: .oneTimeCode, submit: { turnOff() })
        }
        .padding(.top, -25)
        errorBlock
        SPBigButton(title: L.t("關閉兩步驟驗證", "Turn off two-step sign-in"), fill: false, tint: Color(hex: 0xFF453A), disabled: busy || password.isEmpty || code.isEmpty) { turnOff() }
            .padding(.top, 35)
            .accessibilityIdentifier("twostep.off")
    }

    // The secret is waiting in the authenticator for its first code.
    @ViewBuilder private func setupView(_ s: TwoStepSetup) -> some View {
        SPBlockText(text: L.t("用驗證器 App（Google Authenticator、1Password、Microsoft Authenticator 等）掃描這個 QR code，再輸入 App 顯示的 6 位數驗證碼。", "Scan this QR code with an authenticator app (Google Authenticator, 1Password, Microsoft Authenticator and the like), then enter the 6-digit code it shows."), top: 30)
        Group {
            if let img = qrImage(s.uri) {
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                    .accessibilityLabel("QR code")
            }
        }
        .frame(width: 180, height: 180)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white))
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        // A phone cannot scan its own screen: the same address as a link, which the
        // authenticator app on this device opens.
        Button(L.t("在這台裝置開啟驗證器 App", "Open the authenticator app on this device")) {
            // Only the authenticator's own kind of address (otpauth://) is opened.
            if let u = URL(string: s.uri), u.scheme?.lowercased() == "otpauth" { openURL(u) }
        }
        .font(.system(size: 15)).foregroundStyle(DP.accent)
        .frame(maxWidth: .infinity).padding(.top, 12)
        VStack(spacing: 6) {
            Text(L.t("無法掃描時，手動輸入這組金鑰", "If you cannot scan it, enter this key by hand")).font(.system(size: 13)).foregroundStyle(DP.grey)
            Text(groupedSecret(s.secret)).font(.system(size: 15, design: .monospaced)).tracking(1).foregroundStyle(DP.text)
                .textSelection(.enabled)
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .padding(.horizontal, DP.hInset).padding(.top, 20)
        SPFormCard {
            SPFormField(label: L.t("驗證碼", "Code"), text: $code, content: .oneTimeCode, keyboard: .numberPad, maxLength: 7, submit: { turnOn() })
        }
        errorBlock
        SPBigButton(title: L.t("開啟兩步驟驗證", "Turn on two-step sign-in"), disabled: busy || code.isEmpty) { turnOn() }
            .padding(.top, 35)
            .accessibilityIdentifier("twostep.enable")
    }

    @ViewBuilder private var offView: some View {
        SPBlockText(text: L.t("開啟後，用密碼登入時還要輸入驗證器 App 的 6 位數驗證碼，密碼外洩也無法登入。掃碼登入不受影響。先輸入密碼開始設定。", "Once on, signing in with a password also asks for the 6-digit code from your authenticator app, so a leaked password alone does not sign anyone in. QR sign-in is not affected. Enter your password to start."), top: 30)
        SPFormCard {
            SPFormField(label: passwordLabel, text: $password, secure: true, content: .password, submit: { start() })
        }
        errorBlock
        SPBigButton(title: L.t("開始設定", "Start"), disabled: busy || password.isEmpty) { start() }
            .padding(.top, 35)
            .accessibilityIdentifier("twostep.start")
    }

    @ViewBuilder private var errorBlock: some View {
        if !message.isEmpty { SPBlockText(text: message, color: DP.red, top: 20) }
    }

    private func groupedSecret(_ s: String) -> String {
        stride(from: 0, to: s.count, by: 4).map { i -> String in
            let a = s.index(s.startIndex, offsetBy: i), b = s.index(a, offsetBy: 4, limitedBy: s.endIndex) ?? s.endIndex
            return String(s[a..<b])
        }.joined(separator: " ")
    }

    private func problem(_ e: Error) -> String {
        guard let e = e as? APIError else { return errorText(e) }
        if e.code == "CODES_SPENT" { return codesSpentText }
        if e.status == 429 { return tooManyText }
        if e.code == "WRONG_PASSWORD" { return wrongPasswordText }
        if e.code == "NEED_CODE" { return needCodeText }
        if e.code == "WRONG_CODE" { return wrongCodeText }
        if e.code == "SETUP_GONE" { return L.t("設定逾時，請重新開始", "The setup timed out; start again") }
        return e.message
    }

    /// All of what follows belongs to the sign-in it began in (`mine`): another server, person or
    /// sign-in meanwhile, and nothing more of it is sent, taken or said.
    private func load(_ mine: AppState.Asked) async {
        do {
            let s: TwoStepStatus = try await mine.seat.client.call("GET", "auth/two-step", still: app.still(mine))
            if app.holds(mine) { status = s }
        } catch { if app.holds(mine) { confirm = ConfirmRequest(title: productName, text: errorText(error)) } }
    }

    /// Whether two-step is on, as the server has it now, for the other pages (GET /auth/me → {user}).
    /// Only that is taken from the answer, never who is signed in or their role.
    private func refreshUser(_ mine: AppState.Asked) async {
        struct Reply: Decodable { let user: User? }
        let r: Reply? = try? await mine.seat.client.call("GET", "auth/me", still: app.still(mine))
        guard app.holds(mine), let u = r?.user, u.id == mine.seat.user, let on = u.twoStep else { return }
        app.user?.twoStep = on
    }

    /// The sign-in is the one of the press, not of when the work gets its turn.
    private func run(_ work: @escaping (AppState.Asked) async throws -> Void) {
        guard !busy else { return }
        let mine = app.thisSignIn
        busy = true; message = ""
        Task {
            defer { busy = false }
            do { try await work(mine) } catch {
                guard app.holds(mine) else { return }
                message = problem(error)
                if (error as? APIError)?.code == "SETUP_GONE" { setup = nil }
            }
        }
    }

    private func start() {
        guard !password.isEmpty else { return }
        run { mine in
            let s: TwoStepSetup = try await mine.seat.client.call("POST", "auth/two-step/setup", json: ["password": password], still: app.still(mine))
            guard app.holds(mine) else { return }
            setup = s; password = ""; code = ""
        }
    }

    private func turnOn() {
        guard !code.isEmpty else { return }
        run { mine in
            struct Reply: Decodable { let recoveryCodes: [String]? }
            let r: Reply = try await mine.seat.client.call("POST", "auth/two-step/enable", json: ["code": code], still: app.still(mine))
            guard app.holds(mine) else { return }
            codes = r.recoveryCodes ?? []; setup = nil; code = ""
            app.user?.twoStep = true
            await refreshUser(mine)
            await load(mine)
        }
    }

    private func turnOff() {
        guard !password.isEmpty, !code.isEmpty else { return }
        run { mine in
            try await mine.seat.client.call("POST", "auth/two-step/disable", json: ["password": password, "code": code], still: app.still(mine))
            guard app.holds(mine) else { return }
            password = ""; code = ""
            app.user?.twoStep = false
            await refreshUser(mine)
            await load(mine)
            if app.holds(mine) { app.say(L.t("兩步驟驗證已關閉", "Two-step sign-in is off")) }
        }
    }
}

// MARK: - Change password (ChangePasswordPage.vue)

struct ChangePasswordView: View {
    @Environment(AppState.self) private var app
    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var code = ""
    @State private var submitting = false
    @State private var message = ""
    @State private var success = false
    /// Two-step turned on from another device since this page loaded: the server asks.
    @State private var askCode = false

    private var needsCode: Bool { app.user?.twoStep == true || askCode }
    private var canSubmit: Bool {
        !oldPassword.isEmpty && !newPassword.isEmpty && !confirmPassword.isEmpty && (!needsCode || !code.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        SPage(title: L.t("修改密碼", "Change password"), large: false) {
            SPFormCard {
                SPFormField(label: L.t("目前密碼", "Current Password"), text: $oldPassword, secure: true, content: .password)
                SPFormDivider()
                SPFormField(label: L.t("新密碼", "New Password"), text: $newPassword, secure: true, content: .newPassword)
                SPFormDivider()
                SPFormField(label: L.t("確認新密碼", "Confirm New Password"), text: $confirmPassword, secure: true, content: .newPassword,
                          submit: needsCode ? nil : { Task { await submit() } })
                if needsCode {
                    SPFormDivider()
                    SPFormField(label: codeLabel, text: $code, content: .oneTimeCode, submit: { Task { await submit() } })
                        .accessibilityIdentifier("password.code")
                }
            }
            .padding(.top, -5)
            if !message.isEmpty { SPBlockText(text: message, size: 15, color: success ? DP.green : DP.red, top: 20) }
            SPBigButton(title: submitting ? L.t("更新中...", "Updating...") : L.t("更新密碼", "Update Password"), disabled: submitting || !canSubmit) { Task { await submit() } }
                .padding(.top, 35)
                .accessibilityIdentifier("password.submit")
        }
    }

    private func fail(_ text: String) { message = text; success = false }

    private func submit() async {
        guard canSubmit, !submitting else { return }
        message = ""; success = false
        // JavaScript counts UTF-16 units; so does this check.
        if newPassword.utf16.count < 8 { fail(L.t("新密碼至少需要 8 個字元。", "New password must be at least 8 characters.")); return }
        if newPassword != confirmPassword { fail(L.t("兩次輸入的新密碼不一致。", "New passwords do not match.")); return }
        submitting = true
        defer { submitting = false }
        var body: [String: Any] = ["oldPassword": oldPassword, "newPassword": newPassword]
        let c = code.trimmingCharacters(in: .whitespaces)
        if needsCode, !c.isEmpty { body["code"] = c }
        do {
            try await app.client.call("POST", "auth/change-password", json: JSONBody(body))
            code = ""; oldPassword = ""; newPassword = ""; confirmPassword = ""
            message = L.t("密碼已更新。", "Password updated."); success = true
            app.say(message)
        } catch let e as APIError {
            if e.code == "NEED_CODE" { askCode = true }
            // Changed meanwhile (another page, an admin's reset): the old password typed here is no longer it.
            fail(e.code == "NEED_CODE" ? needCodeText
                 : e.code == "CODES_SPENT" ? codesSpentText
                 : e.status == 429 ? tooManyText
                 : e.code == "WRONG_CODE" ? wrongCodeText
                 : e.code == "PASSWORD_CHANGED" ? L.t("密碼剛剛在別處被改過，沒有變更。請用目前的密碼再試一次。", "The password was changed elsewhere just now, so nothing was changed. Try again with the current password.")
                 : e.code == "CREDENTIAL_CLEANUP_INCOMPLETE" ? L.t("密碼已變更，但其他登入、通行密鑰或綁定的手機沒有全部移除，請到設定裡移除。", "The password was changed, but other sign-ins, passkeys or bound phones were not all removed. Remove them in Settings.")
                 : e.code == "PASSWORD_CHANGE_UNKNOWN" ? L.t("密碼可能已經變更，但沒有確定存好。下次登入請先用新密碼，不行再用舊密碼。", "The password may have been changed, but it is not certain it was saved. Next time, sign in with the new password first, and the old one if that fails.")
                 : e.message)
        } catch { fail(errorText(error)) }
    }
}
