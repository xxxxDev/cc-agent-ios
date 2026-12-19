import SwiftUI
import GameController
import UniformTypeIdentifiers

/// One terminal (TerminalPane.vue on a phone): the slim status line with its reattach button,
/// the screen, the chat's box when chosen, and the row of keys a phone keyboard lacks with the
/// keyboard and box buttons, all on the terminal's own dark colour.
struct TerminalPane: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var phase
    /// "terminal/<agent>[/sh/<n>]" or "terminal/host/<machine>/<n>".
    let path: String
    var label: String? = nil
    var folder: String? = nil
    /// Claude's own terminal: Shift+Enter is a new line there.
    var claude = false
    var autofocus = true
    /// Where a file given here goes; nil takes none.
    var files: TerminalFileTarget? = nil

    @State private var screen: TerminalScreen
    @State private var socket: TerminalSocket
    @State private var composing = false
    @State private var keyPage: Int? = 0
    @State private var keyboard = KeyboardWatch.shared
    @FocusState private var draftFocused: Bool
    @State private var sender = TerminalFileSender()
    @State private var dropping: Int?
    @Environment(\.terminalDrag) private var pageDrag
    /// The box's words and attachments, in it until they are sent.
    @State private var box = TerminalDraft()

    init(client: APIClient, path: String, label: String? = nil, folder: String? = nil, claude: Bool = false, autofocus: Bool = true, files: TerminalFileTarget? = nil) {
        self.path = path; self.label = label; self.folder = folder; self.claude = claude; self.autofocus = autofocus; self.files = files
        _screen = State(initialValue: TerminalScreen(claude: claude))
        _socket = State(initialValue: TerminalSocket(client: client, path: path))
    }

    private var bg: Color { screen.background }
    private var connected: Bool { socket.ready }

    var body: some View {
        VStack(spacing: 0) {
            bar
            TerminalScreenView(screen: screen)
                .background(bg)
                .accessibilityIdentifier("terminal.screen")
                .overlay { if dropping != nil, pageDrag == nil { dropHint } }
                .overlay(alignment: .bottomTrailing) {
                    if !sender.sending.isEmpty {
                        Text(sender.sending).font(.system(size: 12)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(.black.opacity(0.6))).padding(14)
                    }
                }
            if composing { compose }
            // A keyboard of keys at hand (a Mac, or one joined to the iPad) has these keys:
            // the PWA on a computer shows no row.
            if !keyboard.hardware { keys }
        }
        .background(bg.ignoresSafeArea())
        .task { armDrops(files); await start() }
        .onChange(of: app.terminalThemeTick) { _, _ in Task { screen.applyTheme(await TerminalTheme.load(app)) } }
        // The drop target's closures hold this pane (and with it the screen): let go of them here.
        .onDisappear { socket.close(); unhook(); sender.leave(); box.dropCopies(); screen.drops.take = nil; screen.drops.count = { _ in } }
        .onChange(of: files, initial: true) { _, f in
            if case .agent = f { screen.takesFiles = true } else { screen.takesFiles = false }
            armDrops(f)
        }
        .alert("CC Agent", isPresented: Binding(get: { sender.problem != nil }, set: { if !$0 { sender.problem = nil } })) {
            Button(L.t("好", "OK"), role: .cancel) {}
        } message: { Text(sender.problem ?? "") }
        .confirmDialog(Bindable(sender).confirm)
        .onChange(of: phase) { _, p in
            if p == .background { socket.wentBackground() }
            else if p == .active { socket.cameForward(); screen.refresh() }
        }
    }

    /// The screen and its line each hold the other only weakly; out of sight neither holds the
    /// view's own state (unhook), so a closed terminal goes with its page.
    private func start() async {
        sender.back()
        screen.onInput = { [weak socket] d in socket?.send(d) }
        screen.onFiles = { urls in Task { await give(urls) } }
        screen.onFilesUnread = { [weak sender] in sender?.problem = L.t("無法放到終端機", "Could not put it in the terminal") }
        screen.onSize = { [weak socket] c, r in socket?.resize(cols: c, rows: r) }
        socket.onData = { [weak screen] d in screen?.write(d) }
        socket.onReset = { [weak screen] in screen?.reset() }
        socket.currentSize = { [weak screen] in screen?.size }
        socket.start()
        if autofocus { screen.focus() }
        screen.applyTheme(await TerminalTheme.load(app))
    }

    private func unhook() {
        screen.onInput = nil; screen.onFiles = nil; screen.onFilesUnread = nil; screen.onSize = nil
        socket.onData = nil; socket.onReset = nil; socket.currentSize = nil
    }

    // MARK: the status line

    /// TerminalPane.vue .terminal-bar: 13 pt, 6 by 16 in, the light, the tab's name and folder
    /// (or the state while the line is not up), then the reattach arrow.
    private var bar: some View {
        HStack(spacing: 6) {
            Circle().fill(connected ? DP.green : DP.grey).frame(width: 7, height: 7)
            if let label {
                Text(label).fontWeight(.semibold).foregroundStyle(.white.opacity(0.85)).lineLimit(1).layoutPriority(1)
                if !connected { Text(terminalStatusText(socket.status)).lineLimit(1) }
                else if let folder, folder != label { Text(folder).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head) }
            } else {
                Text(terminalStatusText(socket.status)).lineLimit(1)
            }
            Button { socket.connect(manual: true); screen.focus() } label: {
                F7("arrow_clockwise", size: 14).frame(width: 24, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.t("重新附接", "Reattach"))
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .foregroundStyle(.white.opacity(0.6))
        .padding(.horizontal, 16).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal.status")
    }

    // MARK: the chat's box over the keys

    private var canSend: Bool { connected && !box.uploading && (!box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !box.files.isEmpty) }
    /// The web view's drop target pointed at this pane (again when it is shown again: leaving
    /// lets go of it, see onDisappear); none while the pane takes no files.
    private func armDrops(_ f: TerminalFileTarget?) {
        screen.drops.count = { n in dropping = n; pageDrag?.wrappedValue = n }
        screen.drops.take = f == nil ? nil : { providers in
            // Bound as it is let go of: the file comes after, maybe on a line opened since.
            let at = TerminalLanding(socket: socket, composing: composing)
            ChatFileDrop.accept(providers) { urls in Task { await give(urls, landing: at) } }
        }
    }

    private var takesAttachments: Bool { if case .agent = files { return true } else { return false } }

    /// Files dropped or pasted on the terminal: up, then their paths typed in, or put in the box.
    /// Typed only on the line that was up when they were dropped (`landing`, taken then; a paste
    /// is taken as it comes): one opened since gets nothing.
    private func give(_ urls: [URL], landing: TerminalLanding? = nil) async {
        defer { TempCopy.remove(urls) }
        let at = landing ?? TerminalLanding(socket: socket, composing: composing)
        switch files {
        case .agent(let id):
            await sender.give(app, id, urls) { t in await type(t, on: at) }
        case .host(let id, let cwd):
            let t = await sender.toHost(app, id, cwd: cwd, urls)
            guard !t.isEmpty else { break }
            switch await type(t, on: at) {
            case .sent: break
            case .notSent: sender.problem = L.t("終端機尚未連線，路徑沒有打進去", "The terminal is not connected; the path was not typed")
            case .unsure: sender.problem = TerminalDraft.unsure
            }
        case nil: break
        }
    }

    private func type(_ text: String, on at: TerminalLanding) async -> TerminalDelivery {
        let insert: ((String) -> Void)? = at.intoBox ? { t in
            box.text += (box.text.isEmpty || box.text.last?.isWhitespace == true ? "" : " ") + t
            draftFocused = true
        } : nil
        return await TerminalInput.drop(text, insert: insert, screen: screen, socket: socket, on: at.line)
    }

    private var dropHint: some View {
        let host: Bool = { if case .host = files { return true } else { return false } }()
        return VStack(spacing: 6) {
            F7("arrow_down_doc", size: 28)
            Text(L.t("放到終端機", "Drop into the terminal")).font(.system(size: 17, weight: .semibold))
            Text(host ? L.t("上傳到終端機所在的資料夾，把路徑打進終端機，不會按 Enter", "Uploaded to the terminal's folder and its path typed in, without pressing Enter")
                      : L.t("把檔案路徑打進終端機，不會按 Enter", "The file's path is typed in without Enter"))
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
        }
        .foregroundStyle(.white).padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.black.opacity(0.6)))
        .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [8, 6])) }
        .padding(12).allowsHitTesting(false)
    }

    private var compose: some View {
        VStack(spacing: 6) {
            if !box.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { ForEach(box.files) { d in DraftChip(draft: d, waiting: true) { if !box.uploading { box.detach(d) } } } }.padding(.horizontal, 12)
                }
                .scrollIndicators(.hidden)
                .environment(\.colorScheme, .dark)
            }
            composeBox
        }
        .padding(.top, 8)
    }

    private var composeBox: some View {
        ComposerLayout(tall: draftFocused, start: 46) {
            UploadMenu(picked: { box.attach($0) }) { F7("plus", size: 24).foregroundStyle(.white.opacity(takesAttachments && !box.uploading ? 1 : 0.35)).frame(width: 40, height: 40).contentShape(Circle()) }
                .disabled(!takesAttachments || box.uploading)
                .accessibilityLabel(L.t("加入附件", "Add attachments")).accessibilityIdentifier("terminal.attach")
            TextField(L.t("訊息或指令", "Message or command"), text: Bindable(box).text, axis: .vertical)
                .font(.system(size: 17)).foregroundStyle(.white)
                .lineLimit(1...8)
                .focused($draftFocused)
                .textInputAutocapitalization(.never)
                .padding(.vertical, 9)
                .accessibilityIdentifier("terminal.compose")
            Button { sendDraft() } label: {
                Group {
                    if box.uploading { ProgressView().tint(.white) }
                    else { F7("arrow_up", size: canSend ? 20 : 28).foregroundStyle(canSend ? Color.black : Color.white.opacity(0.35)) }
                }
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(canSend ? Color.white : .clear))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel(L.t("送進終端機", "Send to the terminal"))
            .accessibilityIdentifier("terminal.send")
        }
        .padding(draftFocused ? 6 : 4)
        .frame(minHeight: 48)
        .nativeGlass(RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: Color(hex: 0x323232).opacity(0.5))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, draftFocused ? 8 : 12)
        .animation(.easeOut(duration: 0.22), value: draftFocused)
    }

    /// What is written goes in as one paste and Enter (TerminalDraft.send: with attachments,
    /// only when every one went up and the line is still up).
    private func sendDraft() {
        guard canSend else { return }
        let agent: String? = { if case .agent(let id) = files { return id } else { return nil } }()
        let plain = agent == nil || box.files.isEmpty
        Task {
            await box.send(app, sender, agent: agent, line: { socket.ready ? socket.line : nil },
                           deliver: { t, l in await TerminalInput.deliver(t, enter: true, screen: screen, socket: socket, on: l) })
            if plain { draftFocused = true }
        }
    }

    // MARK: the keys

    private struct Key: Identifiable { let label: String; let name: String; var text: String? = nil; var mod: String? = nil; var icon: String? = nil; let seq: String; var id: String { label } }
    private static let pages: [[Key]] = [
        [Key(label: "Esc", name: "Esc", text: "esc", seq: "\u{1b}"), Key(label: "Tab", name: "Tab", text: "tab", seq: "\t"),
         Key(label: "⇧Tab", name: "Shift+Tab", text: "tab", mod: "⇧", seq: "\u{1b}[Z"),
         Key(label: "↑", name: L.t("上", "Up"), icon: "chevron_up", seq: "\u{1b}[A"), Key(label: "↓", name: L.t("下", "Down"), icon: "chevron_down", seq: "\u{1b}[B"),
         Key(label: "←", name: L.t("左", "Left"), icon: "chevron_left", seq: "\u{1b}[D"), Key(label: "→", name: L.t("右", "Right"), icon: "chevron_right", seq: "\u{1b}[C"),
         Key(label: "^C", name: "Ctrl+C", text: "^C", seq: "\u{03}")],
        [Key(label: "Home", name: "Home", text: "home", seq: "\u{1b}[H"), Key(label: "End", name: "End", text: "end", seq: "\u{1b}[F"),
         Key(label: "PgUp", name: "Page Up", text: "pgup", seq: "\u{1b}[5~"), Key(label: "PgDn", name: "Page Down", text: "pgdn", seq: "\u{1b}[6~")],
    ]

    /// .terminal-keys: a 44 pt capsule of keys in pages swiped sideways with dots under them,
    /// then the round keyboard and box buttons; 8 by 12 in, and down in the home bar's band
    /// while the keyboard is away.
    private var keys: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(Self.pages.enumerated()), id: \.offset) { p, row in
                        HStack(spacing: 0) { ForEach(row) { k in keyButton(k) } }
                            .padding(.horizontal, 4)
                            .containerRelativeFrame(.horizontal)
                            .id(p)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $keyPage)
            .frame(height: 44)
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) {
                    ForEach(0..<Self.pages.count, id: \.self) { p in
                        Circle().fill(.white.opacity(p == (keyPage ?? 0) ? 0.5 : 0.16)).frame(width: 4, height: 4)
                    }
                }
                .padding(.bottom, 2).allowsHitTesting(false)
            }
            .background(Capsule().fill(.white.opacity(0.08)))
            .clipShape(Capsule())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L.t("終端機按鍵", "Terminal keys"))
            round(keyboard.up && screen.focused ? "keyboard_chevron_compact_down" : "keyboard", on: false,
                  label: keyboard.up && screen.focused ? L.t("收起鍵盤", "Hide keyboard") : L.t("叫出鍵盤", "Show keyboard")) {
                if keyboard.up && screen.focused { screen.blur() } else { draftFocused = false; screen.focus() }
            }
            .accessibilityIdentifier("terminal.keyboard")
            round(composing ? "square_pencil_fill" : "square_pencil", on: composing, label: L.t("用輸入框打字", "Type in a box")) {
                composing.toggle()
                if composing { draftFocused = true } else { draftFocused = false }
            }
            .accessibilityIdentifier("terminal.composeToggle")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, keyboard.up ? 8 : max(8, keyboard.homeBar - 8))
        .background(bg)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func keyButton(_ k: Key) -> some View {
        Button { socket.send(k.seq) } label: {
            Group {
                if let icon = k.icon { F7(icon, size: 15) }
                else {
                    HStack(spacing: 1) {
                        if let mod = k.mod { Text(mod).font(.system(size: 14, weight: .semibold)).offset(y: -1) }
                        Text(k.text ?? k.label).font(.system(size: 13, design: .monospaced))
                    }
                    .lineLimit(1).fixedSize()
                }
            }
            .foregroundStyle(.white.opacity(0.85))
            .frame(minWidth: 26, maxWidth: .infinity).frame(height: 32)
            .padding(.horizontal, 4)
            .contentShape(Capsule())
        }
        .buttonStyle(TerminalKeyStyle())
        .accessibilityLabel(k.name)
        .accessibilityIdentifier("terminal.key." + k.label)
    }

    private func round(_ icon: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            F7(icon, size: 18).foregroundStyle(.white.opacity(0.85))
                .frame(width: 44, height: 44)
                .background(Circle().fill(.white.opacity(on ? 0.2 : 0.08)))
        }
        .buttonStyle(TerminalKeyStyle(round: true))
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// .terminal-key:active: a lighter fill while held.
private struct TerminalKeyStyle: ButtonStyle {
    var round = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background {
            if configuration.isPressed { (round ? AnyShape(Circle()) : AnyShape(Capsule())).fill(.white.opacity(0.18)) }
        }
    }
}

/// Whether the keyboard is up, and the home bar's height while it is not.
@MainActor @Observable
final class KeyboardWatch {
    static let shared = KeyboardWatch()
    private static var attached: Bool {
        return ProcessInfo.processInfo.isiOSAppOnMac || GCKeyboard.coalesced != nil
    }
    private(set) var up = false
    /// On a Mac none comes up, but input methods report theirs as they compose: pages keep their
    /// height whatever those say.
    static let ignored: SafeAreaRegions = ProcessInfo.processInfo.isiOSAppOnMac ? .keyboard : []
    /// A keyboard with real keys: a Mac, or one connected to the iPad.
    private(set) var hardware = KeyboardWatch.attached
    var homeBar: CGFloat {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first?.safeAreaInsets.bottom ?? 0
    }
    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] n in
            let h = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height ?? 0
            MainActor.assumeIsolated { self?.up = h > 120 && !ProcessInfo.processInfo.isiOSAppOnMac }
        }
        for name in [NSNotification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hardware = KeyboardWatch.attached }
            }
        }
        nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.up = false }
        }
    }
}

/// This computer's terminal theme (js/terminalTheme.js), asked for once; nil for CC Agent's own.
@MainActor enum TerminalTheme {
    private static var cached: JSONValue??
    static func load(_ app: AppState) async -> JSONValue? {
        let prefs = try? await app.client.get("preferences", as: JSONValue.self)
        if prefs?["terminalTheme"]?.string == "cc-agent" { return nil }
        if let c = cached { return c }
        let r = try? await app.client.get("preferences/terminal-theme", as: JSONValue.self)
        let t = r?["theme"].flatMap { $0 == .null ? nil : $0 }
        if r != nil { cached = .some(t) }
        return t
    }
}
