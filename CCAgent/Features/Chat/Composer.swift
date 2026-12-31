import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// A file chosen for the next message: uploading, uploaded or failed.
@MainActor @Observable
final class DraftFile: Identifiable {
    let id = UUID()
    let name: String
    var progress: Double = 0
    var uploaded: UploadedFile?
    var error: String?
    var task: Task<Void, Never>?
    /// Kept until it is sent or taken away: a failed upload goes again, a tap previews it.
    var url: URL?
    /// A small picture of a photo, and the file's size, for its chip.
    var thumb: UIImage?
    var size: Int?
    init(name: String) { self.name = name }
}

/// What each chat's box held when it was left (agent-chat.js keeps a draft per chat): the
/// text, the reply, the files (still uploading if they were) and the picked @names. Kept
/// in memory while the app runs; emptied on sign-out or when another person signs in.
@MainActor final class ComposerDrafts {
    static let shared = ComposerDrafts()
    struct Saved { var text: String; var drafts: [DraftFile]; var reply: Message?; var picked: [MentionPick] }
    private var byKey: [String: Saved] = [:]
    func take(_ key: String) -> Saved? { byKey.removeValue(forKey: key) }
    func keep(_ key: String, _ s: Saved) {
        if s.text.isEmpty && s.drafts.isEmpty && s.reply == nil { byKey[key] = nil } else { byKey[key] = s }
    }
    func clear() {
        for s in byKey.values { for d in s.drafts { d.task?.cancel() } }
        byKey = [:]
    }
}

struct Composer: View {
    @Environment(AppState.self) private var app
    let model: ConversationModel
    @Binding var replyTo: Message?
    /// Where uploads go: an agent's "conversations/<id>/uploads".
    var uploadBase: String? = nil
    /// Send override (group rooms); nil sends to the agent.
    /// True once sent: a failed one leaves the text in the box. The picks come with their places
    /// in the text as sent (trimmed).
    var onSend: ((String, [UploadedFile], String?, [MentionPick]) async -> Bool)? = nil
    /// The box's grey words; the chat's own when nil.
    var placeholder: String? = nil
    /// The + for files (a group room has none: GroupRoomPage.vue leaves inner-start empty).
    var attach = true
    /// What "@" offers (mentionMenu.js): a group's members, @All first.
    var mentionOptions: [MentionOption] = []
    /// How the reply bar names the message (the chat's quote line).
    var quoteOf: ((Message) -> QuoteItem)? = nil
    /// Files dragged onto the chat (a screenshot, a photo, a file from another app): each
    /// becomes a draft, as one picked with + would.
    var dropped: Binding<[URL]> = .constant([])
    /// A group room: "@member /…" offers that member's own commands and skills, and a
    /// terminal one runs here (the member's id, the command, and the message it was written in
    /// with its picks, which the server checks it against) instead of being sent.
    var onMemberCommand: ((String, String, String, [MentionPick]) async -> Bool)? = nil
    /// A terminal command ran here: whether it opened a card in the chat instead (/login).
    var onCommandRan: ((Bool) -> Void)? = nil
    @State private var sending = false
    /// A tap on the reply line goes to the message.
    var onJump: ((String) -> Void)? = nil
    /// Esc with nothing to close interrupts the turn (agent-chat.js onEscape).
    var onEscape: (() -> Void)? = nil
    @State private var alertText: String?
    @State private var preview: PreviewFile?

    @State private var text = ""
    @State private var drafts: [DraftFile] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showCamera = false
    @State private var focused = false
    @State private var caret: Int?
    @State private var moveTo: Int?
    /// The draft Escape closed the menu on (mentionMenu.js and slashMenu.js dismissed).
    @State private var dismissed: String?
    /// The names picked from the menu, each tied to the place of its "@" (mentionMenu.js picked).
    @State private var picked: [MentionPick] = []
    /// The text last set from here with its picks already placed (a pick put in, a name taken out).
    @State private var placed: String?
    /// A group member's commands, read when "@member /" is typed.
    @State private var memberModels: [String: ConversationModel] = [:]
    @State private var menuActive = 0

    private var base: String { uploadBase ?? "conversations/\(model.id)/uploads" }
    private var uploading: Bool { drafts.contains { $0.uploaded == nil && $0.error == nil } }
    /// An agent takes messages when ready, busy but not compacting, or asleep (agent-chat.js canSend).
    private var ready: Bool {
        guard onSend == nil else { return true }
        guard model.operation == nil, let a = model.agent else { return false }
        return a.phase == "ready" || (a.phase == "busy" && a.compacting != true) || a.dormant == true
    }
    private var canSend: Bool {
        !sending && !uploading && ready &&
        (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !drafts.isEmpty)
    }
    /// In a group, "@member /…": the member and the "@member " in front, read as the server reads
    /// it (MentionPicks.commandMember); in an agent's chat, the longest name first.
    private var slashTarget: (id: String, prefix: String)? {
        guard !mentionOptions.isEmpty, text.hasPrefix("@") else { return nil }
        if onSend != nil {
            let members = mentionOptions.filter { !$0.everyone && !$0.disabled }.map { (id: $0.id, title: $0.title) }
            return MentionPicks.commandMember(text, picks: picked, members: members)
        }
        for o in mentionOptions.filter({ !$0.everyone && !$0.disabled }).sorted(by: { $0.title.count > $1.title.count }) {
            let prefix = "@" + o.title + " "
            if text.hasPrefix(prefix), text.dropFirst(prefix.count).hasPrefix("/") { return (o.id, prefix) }
        }
        return nil
    }
    /// What the slash menu reads: the draft, or in a group the part after "@member ".
    private var slashText: String { slashTarget.map { String(text.dropFirst($0.prefix.count)) } ?? text }
    /// js/slashMenu.js: a draft that is only "/name" lists the commands and skills it starts.
    private var slashMatches: [CommandsReply.Item] {
        guard dismissed != text, text.contains("/"), onSend == nil || slashTarget != nil else { return [] }
        return slashModel.commands.matches(slashText)
    }
    private var slashModel: ConversationModel { slashTarget.flatMap { memberModels[$0.id] } ?? model }
    /// The member's commands, or this chat's, asked for again when they are old.
    private func loadSlash() async {
        guard let t = slashTarget else { if onSend == nil { await model.loadCommands(app) }; return }
        let m = memberModels[t.id] ?? ConversationModel(id: t.id)
        memberModels[t.id] = m
        await m.loadCommands(app)
    }

    /// On a phone with the on-screen keyboard up the box turns into a card: text on top,
    /// + and send under it (ChatComposer.vue conversation-keyboard, under 768). Wider, it
    /// takes that shape only once the text needs more than one line (composer-tall).
    private var tall: Bool { focused && keyboard.up && app.windowWidth < 768 }
    private var wideBox: Bool { app.windowWidth >= 768 }
    /// Asked once: the answer is looked up anew each time.
    private static let camera = UIImagePickerController.isSourceTypeAvailable(.camera)
    private var side: CGFloat { wideBox ? 16 : 12 }
    @State private var keyboard = KeyboardWatch.shared
    @State private var boxWidth: CGFloat = 0
    /// More than one line on a computer (ChatComposer.vue measureTall): a ruler against the one-row
    /// width, whichever layout shows, so that the two never take turns and the text view itself is
    /// not laid out at another width on every key.
    private var long: Bool { ComposerLayout.long(text, room: boxWidth - 44 - (attach ? 46 : 16)) }

    /// The draft before the caret; all of it when the caret is not known (mentionMenu.js before).
    private var before: String {
        guard let c = caret, c <= (text as NSString).length else { return text }
        return (text as NSString).substring(to: c)
    }
    /// mentionMenu.js query: the word being typed after an "@" up to the caret.
    private var mentionQuery: String? {
        guard !mentionOptions.isEmpty, let r = before.range(of: "(?:^|\\s)@([^\\s@]*)\\z", options: .regularExpression) else { return nil }
        return String(before[r]).trimmingCharacters(in: .whitespacesAndNewlines).dropFirst().lowercased()
    }
    /// The picked names still in their places: blue in the box, and named to the server.
    private var current: [MentionPick] { picked.filter { MentionPicks.holds(text, $0) } }
    private var highlights: [String] { current.map { "@" + $0.title } + (onSend != nil ? ["@All"] : []) }
    private var mentionMatches: [MentionOption] {
        guard let q = mentionQuery, dismissed != text else { return [] }
        if q.isEmpty { return Array(mentionOptions.prefix(60)) }
        let starts = mentionOptions.filter { $0.title.lowercased().hasPrefix(q) }
        let contains = mentionOptions.filter { o in !starts.contains(o) && o.title.lowercased().contains(q) }
        return Array((starts + contains).prefix(30))
    }
    private func pickSlash(_ c: CommandsReply.Item) {
        let next = (slashTarget?.prefix ?? "") + (c.kind == "option" ? c.fill ?? "" : "/" + c.name + (c.kind == "skill" || c.hint?.isEmpty == false ? " " : ""))
        // A command with options, or an option with more after it, opens the next level.
        let opens = c.kind == "option" ? c.then : c.hasOptions
        text = next
        moveTo = (next as NSString).length; caret = moveTo
        dismissed = opens ? nil : next
    }

    /// A hardware keyboard (chatKeyboard.js, slashMenu.js, mentionMenu.js): the menus take
    /// ↑ ↓ Enter Tab and Escape; otherwise Enter sends. The on-screen keyboard's return never
    /// comes here and stays a new line.
    private func key(_ k: ComposerKey) -> Bool {
        let mentions = mentionMatches, slashes = mentions.isEmpty ? slashMatches : []
        let menu = mentions.isEmpty ? slashes.count : mentions.count
        if menu > 0 {
            let at = min(menuActive, menu - 1)
            switch k {
            case .down: menuActive = (at + 1) % menu; return true
            case .up: menuActive = (at + menu - 1) % menu; return true
            case .escape: dismissed = text; return true
            case .enter, .tab:
                // A greyed-out name is not picked, and Enter then sends as usual.
                if !mentions.isEmpty {
                    if !mentions[at].disabled { pickMention(mentions[at]); return true }
                } else {
                    let c = slashes[at]
                    pickSlash(c)
                    // One that takes nothing more goes at once, as in the terminal.
                    if k == .enter, c.kind == "option" ? !c.then : c.kind != "skill" && c.hint?.isEmpty != false { dismissed = nil; Task { await send() } }
                    return true
                }
            }
        }
        if k == .escape, replyTo != nil { replyTo = nil; return true }
        if k == .escape, let onEscape { onEscape(); return true }
        guard k == .enter, canSend else { return k == .enter }
        Task { await send() }
        return true
    }

    /// mentionMenu.js complete: the rest of the word after the caret goes too, and a space
    /// already there is used; the caret ends after the name and its space.
    private func pickMention(_ o: MentionOption) {
        let head = before
        guard !o.disabled, let r = head.range(of: "@([^\\s@]*)\\z", options: .regularExpression) else { return }
        let after = (text as NSString).substring(from: (head as NSString).length)
            .replacingOccurrences(of: "^[^\\s@]*", with: "", options: .regularExpression)
        let spaced = after.first.map { " \t\u{a0}".contains($0) } ?? false
        let named = head.replacingCharacters(in: r, with: "@" + o.title + (spaced ? "" : " "))
        // Picks before it stay, those after it move; this one is tied to where its name now is.
        // Everyone (a group's All) is kept as "all": the server tells it from a member named All.
        let at = (String(head[..<r.lowerBound]) as NSString).length
        let gone = (text as NSString).length - (after as NSString).length - at
        let next = MentionPicks.moved(picked, at: at, gone: gone, put: (named as NSString).length - at) + [MentionPick(id: o.everyone ? "all" : o.id, title: o.title, at: at)]
        moveTo = (named as NSString).length + (spaced ? 1 : 0)
        caret = moveTo
        placed = named + after
        text = named + after
        picked = next
        dismissed = nil
    }

    var body: some View {
        VStack(spacing: 8) {
            if !mentionMatches.isEmpty {
                MentionMenu(items: mentionMatches, active: min(menuActive, mentionMatches.count - 1), pick: pickMention)
            } else if !slashMatches.isEmpty {
                SlashMenu(items: slashMatches, active: min(menuActive, slashMatches.count - 1)) { c in pickSlash(c) }
            }
            if let r = replyTo { replyBar(r) }
            ComposerLayout(tall: tall || (wideBox && long), start: attach ? 46 : 16) {
                // The PWA's + opens a file input; on an iPhone Safari answers it with this
                // system menu, so the app shows the same one.
                if attach { Menu {
                    Button { showPhotos = true } label: { Label(L.t("照片圖庫", "Photo Library"), systemImage: "photo.on.rectangle") }
                    if Self.camera {
                        Button { showCamera = true } label: { Label(L.t("拍照或錄影", "Take Photo or Video"), systemImage: "camera") }
                    }
                    Button { showFiles = true } label: { Label(L.t("選擇檔案", "Choose File"), systemImage: "folder") }
                    // What was copied (a screenshot, a photo, a file): as Safari's paste into the box.
                    // Only the kind is checked here, which asks nothing; the paste itself is the system's ask.
                    if UIPasteboard.general.hasImages || UIPasteboard.general.contains(pasteboardTypes: [UTType.fileURL, .movie, .pdf, .data].map(\.identifier)) {
                        Button { pasteFiles() } label: { Label(L.t("貼上", "Paste"), systemImage: "doc.on.clipboard") }
                    }
                } label: {
                    F7("plus").foregroundStyle(DP.text)
                        .frame(width: 40, height: 40)
                        .pointerOpacity(1, 0.7)
                }
                // Safari's list keeps 照片圖庫 on top even when it opens upward.
                .menuOrder(.fixed)
                .accessibilityIdentifier("composer.plus")
                .disabled(drafts.count >= 10)
                .accessibilityLabel(L.t("加入附件", "Add attachments"))
                .modifier(RowIn(on: wideBox && long)) } else { Color.clear.frame(width: 0, height: 0) }
                VStack(alignment: .leading, spacing: 8) {
                    if !drafts.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack { ForEach(drafts) { d in DraftChip(draft: d) { remove(d) }.onTapGesture { show(d) }.accessibilityAddTraits(.isButton) } }
                        }
                        .padding(.top, 8)
                    }
                    ComposerField(text: $text, focused: $focused, caret: $caret, moveTo: $moveTo, names: highlights,
                                  placeholder: placeholder ?? L.t("輸入訊息…", "Type a message…"),
                                  menuOpen: !mentionMatches.isEmpty || !slashMatches.isEmpty, takesEscape: replyTo != nil || onEscape != nil, onPaste: attach ? { pasteFiles() } : nil, onKey: key)
                        .padding(.horizontal, -ComposerField.side)
                        .onChange(of: text) { was, t in
                            if t.isEmpty { picked = []; placed = nil; return }
                            let own = placed == t; placed = nil
                            if own { return }
                            let keep = MentionPicks.remap(picked, was: was, now: t, caret: caret).filter { MentionPicks.holds(t, $0) }
                            if keep != picked { picked = keep }
                        }
                        .onChange(of: (mentionMatches.map(\.id) + slashMatches.map(\.id)).joined(separator: "|")) { _, _ in menuActive = 0 }
                }
                Button { Task { await send() } } label: {
                    F7("arrow_up", size: canSend ? 20 : 28)
                        .foregroundStyle(canSend ? DP.onAccent : DP.text)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(canSend ? DP.accent : .clear))
                        .frame(width: 40, height: 40)
                        .pointerOpacity(1, canSend ? 0.7 : 1)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("composer.send")
                .accessibilityLabel(L.t("送出訊息", "Send message"))
                .disabled(!canSend)
                .modifier(RowIn(on: wideBox && long))
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .padding(tall ? 6 : 4)
            .padding(.vertical, wideBox && long ? 2 : 0)
            .frame(minHeight: 48)
            .nativeGlass(RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: DP.composer)
            // A computer's box keeps 16 at its sides and under it (ChatComposer.vue, 768 and up).
            .padding(.horizontal, tall ? 8 : side)
            .animation(.easeOut(duration: 0.22), value: tall)
        }
        .padding(.bottom, tall ? 8 : side)
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, matching: .any(of: [.images, .videos]))
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            for item in items { addPhoto(item) }
        }
        .onChange(of: slashText.hasPrefix("/") ? (slashTarget?.id ?? "-") : "") { _, now in if !now.isEmpty { Task { await loadSlash() } } }
        .onAppear {
            guard let s = ComposerDrafts.shared.take(base) else { return }
            // The words come back with the names picked in them, already in their places: not an edit
            // to place them by again. Words already in the box keep their own.
            if text.isEmpty, !s.text.isEmpty { placed = s.text; text = s.text; picked = s.picked }
            if drafts.isEmpty { drafts = s.drafts }
            if replyTo == nil { replyTo = s.reply }
        }
        .onDisappear { ComposerDrafts.shared.keep(base, .init(text: text, drafts: drafts, reply: replyTo, picked: picked)) }
        // Also what was given before the box was there (a report handed over while the terminal showed).
        .onChange(of: dropped.wrappedValue, initial: true) { _, urls in
            guard !urls.isEmpty else { return }
            dropped.wrappedValue = []
            for u in urls { add(url: u, name: u.lastPathComponent, temporary: true) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { for u in urls { addFile(u) } }
        }
        .alert("CC Agent", isPresented: Binding(get: { alertText != nil }, set: { if !$0 { alertText = nil } })) {
            Button(L.t("好", "OK"), role: .cancel) {}
        } message: { Text(alertText ?? "") }
        .attachmentPreview($preview)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { url in if let url { add(url: url, name: url.lastPathComponent, temporary: true) } }.ignoresSafeArea()
        }
    }

    /// A file not sent yet, from the device itself, with the others to step through.
    private func show(_ d: DraftFile) {
        func file(_ d: DraftFile) -> PreviewFile? { d.url.map { PreviewFile(id: d.id.uuidString, name: d.name, size: d.size ?? 0, local: $0) } }
        guard var p = file(d) else { return }
        p.group = drafts.compactMap(file)
        preview = p
    }

    /// ChatComposer.vue reply-draft: 回覆： who or picture, the first words, ✕. Measured in the
    /// home-screen PWA and on an iPhone: 51 high (6 + the ✕, which the messagebar
    /// makes as tall as its field, 39, + 6), corners 24, the icon and 回覆： in #0a84ff, a plain
    /// ✕ in the secondary colour, the box's glass, 9 above the message box.
    private func replyBar(_ r: Message) -> some View {
        let q = quoteOf?(r) ?? QuoteItem(id: r.id, text: r.text ?? "")
        let blue = Color(hex: 0x0A84FF)
        return HStack(spacing: 8) {
            F7("arrowshape_turn_up_left", size: 16).foregroundStyle(blue)
            HStack(spacing: 0) {
                Text(L.t("回覆：", "Replying to ")).fontWeight(.semibold).foregroundStyle(blue).fixedSize()
                if let a = q.avatar { AvatarView(path: a, size: 16, look: .cover(16 * 0.38)).padding(.trailing, 4) }
                NameFirst(gap: 4) {
                    Text(q.who).fontWeight(.semibold).foregroundStyle(DP.text)
                    Text(q.text).foregroundStyle(DP.text2)
                }
            }
            .font(.system(size: 14)).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onJump?(r.id) }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(L.t("跳到這則訊息", "Show this message"))
            .accessibilityIdentifier("composer.replyLine")
            Button { replyTo = nil } label: { F7("xmark", size: 16).foregroundStyle(DP.text2).frame(width: 39, height: 39).contentShape(Circle()).pointerTint(DP.text2.opacity(0.14)) }
                .buttonStyle(.plain).accessibilityLabel(L.t("取消回覆", "Cancel reply"))
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .nativeGlass(RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: DP.composer)
        .padding(.horizontal, side).padding(.bottom, 1)
    }

    // MARK: files

    private func addPhoto(_ item: PhotosPickerItem) {
        Task {
            if let movie = try? await item.loadTransferable(type: PickedFile.self) {
                return add(url: movie.url, name: movie.url.lastPathComponent, temporary: true)
            }
            // Still no file (a Live Photo handed over as its bundle): send its picture as JPEG.
            if let url = await PickedFile.still(item) { return add(url: url, name: url.lastPathComponent, temporary: true) }
            alertText = L.t("這個項目無法加入附件", "This item can't be attached")
        }
    }

    private func addFile(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let dest = tmp.appendingPathComponent(url.lastPathComponent)
        do { try FileManager.default.copyItem(at: url, to: dest); add(url: dest, name: url.lastPathComponent, temporary: true) }
        catch { alertText = url.lastPathComponent + ": " + error.localizedDescription }
    }

    private func add(url: URL, name: String, temporary: Bool) {
        func refuse(_ why: String) {
            alertText = why
            if temporary { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
        guard drafts.count < 10 else { return refuse(L.t("最多 10 個附件", "Up to 10 attachments")) }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size > 0, size <= app.uploadMaxBytes else {
            let most = ByteCountFormatter.string(fromByteCount: Int64(app.uploadMaxBytes), countStyle: .binary)
            return refuse(L.t("附件大小須為 1 byte 至 \(most)", "Each file must be between 1 byte and \(most)") + ": " + name)
        }
        let d = DraftFile(name: name)
        d.size = size
        d.url = url
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            d.thumb = UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 96, height: 96))
        }
        drafts.append(d)
        start(d)
    }

    private func start(_ d: DraftFile) {
        guard let url = d.url else { return }
        let up = Uploader(client: app.client, base: base), name = d.name
        d.error = nil; d.progress = 0
        d.task = Task {
            do { d.uploaded = try await up.upload(file: url, name: name) { p in Task { @MainActor in d.progress = p } } }
            catch is CancellationError {}
            catch { d.error = (error as? APIError)?.message ?? error.localizedDescription }
        }
    }

    /// Sent: the copies go.
    private func discard(_ list: [DraftFile]) {
        for d in list { if let u = d.url { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) } }
    }

    private func pasteFiles() {
        // Pictures as such (a screenshot copied from the markup screen comes as an image).
        if UIPasteboard.general.hasImages, let images = UIPasteboard.general.images, !images.isEmpty {
            var urls: [URL] = []
            for (i, img) in images.enumerated() {
                let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withYear, .withMonth, .withDay, .withTime]).replacingOccurrences(of: ":", with: "")
                // A folder each: a draft that goes takes its whole folder with it.
                if let d = img.pngData(), let u = TempCopy.write(d, name: "pasted-\(stamp)\(images.count > 1 ? "-\(i + 1)" : "").png") { urls.append(u) }
            }
            dropped.wrappedValue = urls
            return
        }
        let providers = UIPasteboard.general.itemProviders.filter { p in
            p.registeredTypeIdentifiers.contains { UTType($0).map { !$0.conforms(to: .text) || $0.conforms(to: .fileURL) } ?? false }
        }
        guard !providers.isEmpty else { return }
        nonisolated(unsafe) let items = providers
        Task { dropped.wrappedValue = await DroppedFiles.load(items) }
    }

    private func remove(_ d: DraftFile) {
        d.task?.cancel()
        if let f = d.uploaded {
            let c = app.client, id = model.id
            Task { _ = try? await c.send(c.makeRequest("DELETE", "conversations/\(id)/attachments/\(f.id)"), retries: 0) }
        }
        drafts.removeAll { $0.id == d.id }
        discard([d])
    }

    private struct Outgoing { let text: String; let files: [UploadedFile]; let reply: String?; let mentions: [String] }

    /// One at a time: a second Enter while the commands are still being read does nothing.
    private func send() async {
        guard canSend else { return }
        sending = true
        let out = await take()
        sending = false
        if let out { await model.send(app, text: out.text, attachments: out.files, replyTo: out.reply, mentions: out.mentions) }
    }

    /// What goes to the agent, taken out of the box; nil when it ran as a command, went to a
    /// group, or stays.
    private func take() async -> Outgoing? {
        // Whatever is waited for here, nothing goes once this server is left (the page may be gone,
        // this work is not).
        let seat = app.seat
        // A file whose upload failed goes again first; one that fails again keeps its mark and
        // the message stays in the box (attachmentDrafts.js upload).
        let failed = drafts.filter { $0.error != nil }
        if !failed.isEmpty {
            for d in failed { start(d) }
            for d in failed { await d.task?.value }
            guard app.holds(seat) else { return nil }
            if let e = failed.first(where: { d in d.error != nil && drafts.contains { $0.id == d.id } })?.error { alertText = e; return nil }
        }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let going = drafts.filter { $0.uploaded != nil }
        let files = going.compactMap(\.uploaded)
        guard !t.isEmpty || !files.isEmpty else { return nil }
        let reply = replyTo?.id
        let named = current.map(\.id)
        let picks = MentionPicks.forSend(current, draft: text)
        let typed = text
        func clear() {
            if text == typed { text = ""; picked = [] }
            if replyTo?.id == reply { replyTo = nil }
        }
        if let target = slashTarget, let run = onMemberCommand, files.isEmpty {
            let cmd = slashText.trimmingCharacters(in: .whitespacesAndNewlines)
            if SlashCommands.looksLike(cmd) {
                // Checked against a fresh list first (resolveTerminal awaits it).
                await loadSlash()
                guard app.holds(seat) else { return nil }
                if memberModels[target.id]?.commands.terminal(cmd) != nil {
                    if await run(target.id, cmd, t, picks), text == typed { text = ""; picked = [] }
                    return nil
                }
            }
        }
        if let onSend {
            if await onSend(t, files, reply, picks) { clear() }
            return nil
        }
        if app.user?.isAdmin == true, files.isEmpty, model.agent?.mode == "claude", SlashCommands.looksLike(t) {
            await model.loadCommands(app)
            guard app.holds(seat) else { return nil }
            if model.commands.terminal(t) != nil {
                if let card = await model.runCommand(app, t) {
                    if text == typed { text = ""; picked = [] }
                    onCommandRan?(card)
                }
                return nil
            }
        }
        // Only what goes: a file added meanwhile stays in the box.
        discard(going)
        drafts.removeAll { d in going.contains { $0.id == d.id } }
        clear()
        return Outgoing(text: t, files: files, reply: reply, mentions: named)
    }
}

/// Places +, the field and send: one row (4 pt gaps, the text 2 pt after +), or with
/// the keyboard up the field across the top (12 pt in) and the two buttons under it.
/// One layout keeps the field the same view, so it keeps the keyboard.
struct ComposerLayout: Layout {
    var tall: Bool
    /// Where the field starts: after the + (46), or 16 in when there is none.
    var start: CGFloat = 46
    static func long(_ text: String, room: CGFloat) -> Bool {
        var t = text
        if t.hasSuffix("\n") { t.removeLast() }
        guard room > 0, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if t.contains("\n") { return true }
        return (t as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 17)]).width > room - 2
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 380
        let fh = fieldHeight(w, subviews)
        return CGSize(width: w, height: tall ? fh + 40 : max(40, fh))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let fw = fieldWidth(b.width)
        let fh = fieldHeight(b.width, subviews)
        if tall {
            subviews[1].place(at: CGPoint(x: b.minX + 12, y: b.minY), proposal: ProposedViewSize(width: fw, height: fh))
            subviews[0].place(at: CGPoint(x: b.minX, y: b.maxY - 40), proposal: ProposedViewSize(width: 40, height: 40))
            subviews[2].place(at: CGPoint(x: b.maxX - 40, y: b.maxY - 40), proposal: ProposedViewSize(width: 40, height: 40))
        } else {
            subviews[0].place(at: CGPoint(x: b.minX, y: b.maxY - 40), proposal: ProposedViewSize(width: 40, height: 40))
            subviews[1].place(at: CGPoint(x: b.minX + start, y: b.maxY - fh), proposal: ProposedViewSize(width: fw, height: fh))
            subviews[2].place(at: CGPoint(x: b.maxX - 40, y: b.maxY - 40), proposal: ProposedViewSize(width: 40, height: 40))
        }
    }
    private func fieldWidth(_ w: CGFloat) -> CGFloat { tall ? w - 24 : w - 40 - start - 4 }
    private func fieldHeight(_ w: CGFloat, _ s: Subviews) -> CGFloat {
        guard s.count == 3 else { return 40 }
        return s[1].sizeThatFits(ProposedViewSize(width: fieldWidth(w), height: nil)).height
    }
}

/// + and send as they go to a row of their own (composer-row-in).
private struct RowIn: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var away = false
    func body(content: Content) -> some View {
        content.opacity(away ? 0 : 1).offset(y: away ? -6 : 0)
            .onChange(of: on) { _, now in
                guard now, !still else { return }
                away = true
                withAnimation(.easeOut(duration: 0.22)) { away = false }
            }
    }
}

/// The menus' most: min(52vh, 420px); with the on-screen keyboard up 52 % of what is left.
@MainActor private var menuCap: CGFloat { KeyboardWatch.shared.up ? 338.5 : 420 }

/// SlashMenu.vue: a card over the composer, each row /name [hint], its kind, what it does.
struct SlashMenu: View {
    let items: [CommandsReply.Item]
    /// The row a keyboard's arrows are on (slashMenu.js active).
    var active = 0
    var pick: (CommandsReply.Item) -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, c in
                    Button { pick(c) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(c.label ?? "/" + c.name).font(.system(size: 14, weight: .semibold, design: .monospaced)).foregroundStyle(DP.text)
                                    .frame(minHeight: 19.6)
                                if let h = c.hint, !h.isEmpty {
                                    Text(h).font(.system(size: 12, design: .monospaced)).foregroundStyle(DP.text2).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(c.kind == "skill" ? L.t("技能", "Skill") : c.kind == "option" ? L.t("選項", "option") : L.t("終端機", "Terminal"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(c.kind == "skill" ? DP.green : DP.text2)
                                    .padding(.horizontal, 7).padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 8).fill((c.kind == "skill" ? DP.green : DP.text2).opacity(0.12)))
                            }
                            if let d = c.description, !d.isEmpty {
                                Text(d).font(.system(size: 12)).foregroundStyle(DP.text2).lineLimit(1)
                                    .frame(minHeight: 16.8)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(i == active ? DP.text.opacity(0.12) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(CGFloat(items.count) * 54.4 + 12, menuCap))
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(DP.menu))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
        .frame(maxWidth: 560).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .accessibilityLabel(L.t("斜線指令", "Slash commands"))
    }
}

/// A file waiting to go (ChatComposer.vue attachment draft): its picture or kind, the name,
/// the size or the upload's progress, and ✕.
struct DraftChip: View {
    let draft: DraftFile
    /// Goes up only when sent: no progress until then.
    var waiting = false
    var remove: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let t = draft.thumb { Image(uiImage: t).resizable().scaledToFill() }
                else { F7("doc", size: 18).foregroundStyle(DP.text2) }
            }
            .frame(width: 36, height: 36)
            .background(DP.text.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.name).font(.system(size: 13, weight: .medium)).foregroundStyle(DP.text).lineLimit(1).frame(maxWidth: 140, alignment: .leading)
                if let e = draft.error {
                    Text(e).font(.system(size: 11)).foregroundStyle(DP.red).lineLimit(1).frame(maxWidth: 140, alignment: .leading)
                } else if draft.uploaded == nil && !waiting {
                    ProgressView(value: draft.progress).frame(width: 80)
                } else if let n = draft.size {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)).font(.system(size: 11)).foregroundStyle(DP.text2)
                }
            }
            Button(action: remove) { Image(systemName: "xmark.circle.fill").foregroundStyle(DP.text3) }
                .buttonStyle(.plain).accessibilityLabel(L.t("移除附件", "Remove attachment"))
        }
        .padding(.leading, 5).padding(.trailing, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DP.text.opacity(0.08)))
        .help(draft.error ?? "")
    }
}

/// A picked photo or video, copied to a temporary folder with its own name.
/// The first type the item has wins: a photo as its still picture (before any movie, so a
/// Live Photo sends its HEIC or JPEG, never its clip or its .pvt bundle, a folder),
/// a video as its movie.
struct PickedFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try copy($0.file) }
        FileRepresentation(importedContentType: .movie) { try copy($0.file) }
        FileRepresentation(importedContentType: .item) { try copy($0.file) }
    }
    /// The picture of a photo, written as JPEG in a temporary folder.
    static func still(_ item: PhotosPickerItem) async -> URL? {
        guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data),
              let jpeg = img.jpegData(compressionQuality: 0.9) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let dest = dir.appendingPathComponent("photo-\(f.string(from: Date())).jpg")
        return (try? jpeg.write(to: dest)) != nil ? dest : nil
    }
    private static func copy(_ file: URL) throws -> PickedFile {
        // A bundle is a folder: the server takes files only.
        if (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: dest)
        return PickedFile(url: dest)
    }
}

/// The system camera; a photo is saved as JPEG in a temporary folder.
struct CameraPicker: UIViewControllerRepresentable {
    var done: (URL?) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var out: URL?
            if let movie = info[.mediaURL] as? URL {
                let dest = dir.appendingPathComponent("video-\(Self.stamp()).\(movie.pathExtension)")
                if (try? FileManager.default.copyItem(at: movie, to: dest)) != nil { out = dest }
            } else if let img = info[.originalImage] as? UIImage, let d = img.jpegData(compressionQuality: 0.9) {
                let dest = dir.appendingPathComponent("photo-\(Self.stamp()).jpg")
                if (try? d.write(to: dest)) != nil { out = dest }
            }
            parent.done(out)
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.done(nil); parent.dismiss() }
        static func stamp() -> String { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date()) }
    }
}

/// One choice in the "@" menu (MentionMenu.vue).
struct MentionOption: Identifiable, Hashable {
    let id: String
    let title: String
    var avatar: String? = nil
    var note: String? = nil
    var section: String? = nil
    var disabled = false
    var everyone = false
    var group = false
}

/// MentionMenu.vue: the slash menu's card, at most 420 wide, with sections, a picture, the
/// name and a note at the right of each row.
struct MentionMenu: View {
    let items: [MentionOption]
    var active = 0
    var pick: (MentionOption) -> Void
    private let sectionHeight: CGFloat = 26.4, rowHeight: CGFloat = 42
    private func opens(_ i: Int) -> Bool { items[i].section != nil && (i == 0 || items[i].section != items[i - 1].section) }
    private var height: CGFloat {
        CGFloat(items.count) * rowHeight + CGFloat(items.indices.filter { opens($0) }.count) * sectionHeight + 12
    }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, o in
                        if opens(i) {
                            Text((o.section ?? "").uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.22)
                                .foregroundStyle(DP.text2).lineLimit(1)
                                .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 3)
                                .frame(maxWidth: .infinity, minHeight: sectionHeight, maxHeight: sectionHeight, alignment: .leading)
                        }
                        row(i, o).id(o.id)
                    }
                }
                .padding(6)
            }
            .onChange(of: active) { _, n in if items.indices.contains(n) { proxy.scrollTo(items[n].id) } }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, menuCap))
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(DP.menu))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
        .frame(maxWidth: 420).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .accessibilityLabel(L.t("提及 agent", "Mention an agent"))
    }

    private func row(_ i: Int, _ o: MentionOption) -> some View {
        Button { pick(o) } label: {
            HStack(spacing: 10) {
                if o.everyone || o.group {
                    F7("person_3_fill", size: 15).foregroundStyle(Color(hex: 0x0A84FF))
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color(hex: 0x0A84FF).opacity(0.2)))
                } else {
                    AvatarView(path: o.avatar, size: 26, look: .cover(7))
                }
                Text(o.title).font(.system(size: 15, weight: .medium)).foregroundStyle(DP.text).lineLimit(1)
                Spacer(minLength: 0)
                if let n = o.note {
                    Text(n).font(.system(size: 11)).foregroundStyle(DP.text2).lineLimit(1).fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 8).fill(DP.text2.opacity(0.12)))
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(i == active ? DP.text.opacity(0.12) : .clear))
            .opacity(o.disabled ? 0.45 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(o.disabled)
    }
}


/// What a drag brought in, written to temporary files (each in its own folder, which the
/// upload removes when done).
enum DroppedFiles {
    static func load(_ providers: [NSItemProvider]) async -> [URL] {
        var out: [URL] = []
        for p in providers {
            if let u = await file(p) { out.append(u) }
        }
        return out
    }

    private static func file(_ p: NSItemProvider) async -> URL? {
        let types = p.registeredTypeIdentifiers.compactMap { UTType($0) }
        guard let type = types.first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }) ?? types.first(where: { $0.conforms(to: .data) }) else { return nil }
        return await withCheckedContinuation { (c: CheckedContinuation<URL?, Never>) in
            _ = p.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else { c.resume(returning: nil); return }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var name = p.suggestedName ?? url.deletingPathExtension().lastPathComponent
                if name.isEmpty { name = "file" }
                let ext = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "") : url.pathExtension
                if !ext.isEmpty, (name as NSString).pathExtension.lowercased() != ext.lowercased() { name += "." + ext }
                let dest = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
                do { try FileManager.default.copyItem(at: url, to: dest); c.resume(returning: dest) } catch { c.resume(returning: nil) }
            }
        }
    }
}
