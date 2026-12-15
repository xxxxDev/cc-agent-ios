import SwiftUI

// MARK: checklists

/// The agent's checklists (ChecklistPanel.vue): a card per list with its count and progress
/// bar, folding at its title (the one changed last is open until the reader folds it); a tap
/// on an item's circle steps it on (待做 → 進行中 → 完成); a long press has 標成卡住 (with
/// what it waits for), 改字, 說明 and 刪除; a long press on the title renames or deletes the list.
struct ChecklistSheet: View {
    @Environment(AppState.self) private var app
    private var dismiss = PanelDismiss()
    let model: ConversationModel
    var lists: [Checklist]? = nil
    var save: ((JSONBody) async -> Void)? = nil
    @State private var newText: [String: String] = [:]
    @State private var opened: [String: Bool] = ChecklistSheet.readOpen()
    @State private var changing = false
    @State private var ask: Ask?
    @State private var askValue = ""
    @State private var deleting: Checklist?

    /// One text question (f7.dialog.prompt): its title and what the answer does.
    struct Ask: Identifiable { let id = UUID(); let title: String; let value: String; let then: (String) -> Void }

    private var shown: [Checklist] { lists ?? model.agent?.checklists ?? [] }
    private static let openKey = "cc-agent-checklist-open"
    private static func readOpen() -> [String: Bool] { (UserDefaults.standard.dictionary(forKey: openKey) as? [String: Bool]) ?? [:] }
    private var newest: String? { shown.max { ($0.updatedAt ?? "") < ($1.updatedAt ?? "") }?.id }
    private func isOpen(_ l: Checklist) -> Bool { opened[l.id] ?? (l.id == newest) }

    var body: some View {
        PanelStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if shown.isEmpty {
                            Text(L.t("還沒有清單。agent 整理出步驟、待辦或未驗證事項時會放在這裡，你也可以按右上角的＋自己建。", "No checklists yet. The agent puts steps, to-dos and things to verify here; you can add one with the + too."))
                                // .ck-empty: 18 down, 16 in, the text colour at 60%, lines 1.5.
                                .font(.system(size: 15)).foregroundStyle(DP.text).opacity(0.6).lineSpacing(4.5).padding(.horizontal, 4).padding(.top, 4)
                        }
                        ForEach(shown) { list in card(list).id(list.id) }
                        if !shown.isEmpty {
                            Text(L.t("點圓圈切換狀態：待做 → 進行中 → 完成；長按或按右鍵可標成卡住、改字、加說明或刪除。", "Tap the circle to move an item on: to do → doing → done. Long-press or right-click to mark it blocked, edit it, add a note or delete it."))
                                .font(.system(size: 12)).foregroundStyle(DP.text3).padding(.horizontal, 4)
                        }
                    }
                    .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 30)
                }
                // Opened at the end, where the newest list is (the phone's popup).
                .onAppear { if let last = shown.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
            }
            .background(DP.page.ignoresSafeArea())
            .sheetBar(L.t("待辦事項", "To-do list")) {
                Button { dismiss() } label: { F7("xmark") }.accessibilityLabel(L.t("關閉", "Close"))
            } trailing: {
                Button { prompt(L.t("新清單名稱", "New checklist name"), "") { t in if !t.isEmpty { change(["title": t]) } } } label: { F7("plus") }
                    .accessibilityLabel(L.t("新清單", "New list")).accessibilityIdentifier("checklist.new")
            }
            .problemDialog(model)
            .alert(ask?.title ?? "", isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } })) {
                TextField("", text: $askValue).accessibilityIdentifier("checklist.prompt")
                Button(L.t("取消", "Cancel"), role: .cancel) { ask = nil }
                Button(L.t("確定", "OK")) { let a = ask; ask = nil; a?.then(askValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            .alert(L.t("刪除清單", "Delete checklist"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button(L.t("取消", "Cancel"), role: .cancel) { deleting = nil }
                Button(L.t("好", "OK")) { if let l = deleting { change(["listId": l.id, "deleteList": true]) }; deleting = nil }
            } message: {
                Text(L.t("刪除「", "Delete “") + (deleting?.title ?? "") + L.t("」和裡面的所有項目？", "\u{201D} and all its items?"))
            }
        }
        .tint(DP.accent)
        .presentationDragIndicator(.visible)
    }

    private func card(_ list: Checklist) -> some View {
        let items = list.items ?? []
        let done = items.filter { $0.status == "done" }.count
        let open = isOpen(list)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                opened[list.id] = !open
                UserDefaults.standard.set(opened, forKey: Self.openKey)
            } label: {
                HStack(spacing: 8) {
                    Text(list.title ?? "").font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
                        .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                    Text(countText(items) + (open ? "" : " ›")).font(.system(size: 13)).foregroundStyle(DP.text2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? L.t("已展開", "open") : L.t("已收合", "folded"))
            .accessibilityIdentifier("checklist.list.\(list.id)")
            .contextMenu {
                Button(L.t("重新命名", "Rename")) { prompt(L.t("清單名稱", "Checklist name"), list.title ?? "") { t in if !t.isEmpty { change(["listId": list.id, "title": t]) } } }
                Button(L.t("刪除清單", "Delete checklist"), role: .destructive) { deleting = list }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.25))
                    Capsule().fill(DP.green).frame(width: items.isEmpty ? 0 : g.size.width * CGFloat(done) / CGFloat(items.count))
                }
            }
            .frame(height: 6).padding(.top, 10).padding(.bottom, 4)
            .animation(.easeOut(duration: 0.25), value: done)
            .accessibilityElement().accessibilityLabel(L.t("進度", "Progress")).accessibilityValue("\(done)/\(items.count)")
            if open {
                ForEach(items) { item in row(list, item) }
                HStack(spacing: 10) {
                    Circle().strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [3, 3])).foregroundStyle(Color.gray.opacity(0.6))
                        .frame(width: 22, height: 22).overlay(Text("＋").font(.system(size: 12, weight: .bold)).foregroundStyle(DP.text3))
                    TextField(L.t("新增項目…", "Add an item…"), text: Binding(get: { newText[list.id] ?? "" }, set: { newText[list.id] = String($0.prefix(300)) }))
                        .font(.system(size: 15)).submitLabel(.done)
                        .onSubmit {
                            let t = (newText[list.id] ?? "").trimmingCharacters(in: .whitespaces)
                            guard !t.isEmpty else { return }
                            // Cleared once it is in, as the PWA does.
                            change(["listId": list.id, "add": [["text": t]]]) { if (newText[list.id] ?? "").trimmingCharacters(in: .whitespaces) == t { newText[list.id] = "" } }
                        }
                        .accessibilityIdentifier("checklist.add.\(list.id)")
                }
                .padding(.top, 8).padding(.bottom, 2)
                .overlay(alignment: .top) { Rectangle().fill(Color.gray.opacity(0.18)).frame(height: 1) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DP.card))
    }

    private func row(_ list: Checklist, _ item: ChecklistItem) -> some View {
        let s = item.status ?? "todo"
        return HStack(alignment: .top, spacing: 10) {
            Button { step(list, item) } label: { StatusCircle(status: s) }
                .buttonStyle(.plain)
                .accessibilityLabel(ChecklistStatus.label(s) + L.t("，點一下切換狀態", ", tap to change"))
                .accessibilityIdentifier("checklist.step.\(item.id)")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text ?? "").font(.system(size: 15)).foregroundStyle(DP.text)
                    .strikethrough(s == "done").opacity(s == "done" ? 0.55 : 1)
                if let n = item.note, !n.isEmpty {
                    Text(n).font(.system(size: 13)).foregroundStyle(s == "blocked" ? DP.orange : DP.text2)
                }
                Text((item.by == "owner" ? L.t("你", "You") : "agent") + " · " + Self.when(item.updatedAt))
                    .font(.system(size: 12)).foregroundStyle(DP.text3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(Color.gray.opacity(0.18)).frame(height: 1) }
        .contentShape(Rectangle())
        .contextMenu {
            if s == "blocked" {
                Button(L.t("取消卡住", "Unblock")) { change(["listId": list.id, "update": [["id": item.id, "status": "todo"]]]) }
            } else {
                Button(L.t("標成卡住", "Mark blocked")) {
                    prompt(L.t("卡在什麼？", "Blocked on what?"), item.note ?? "") { n in change(["listId": list.id, "update": [["id": item.id, "status": "blocked", "note": n]]]) }
                }
            }
            Button(L.t("改字", "Edit")) { prompt(L.t("改字", "Edit"), item.text ?? "") { t in if !t.isEmpty { change(["listId": list.id, "update": [["id": item.id, "text": t]]]) } } }
            Button((item.note ?? "").isEmpty ? L.t("加說明", "Add note") : L.t("改說明", "Edit note")) {
                prompt(L.t("說明", "Note"), item.note ?? "") { n in change(["listId": list.id, "update": [["id": item.id, "note": n]]]) }
            }
            Button(L.t("刪除", "Remove"), role: .destructive) { change(["listId": list.id, "remove": [item.id]]) }
        }
    }

    private func countText(_ items: [ChecklistItem]) -> String {
        let n = items.count, d = items.filter { $0.status == "done" }.count, b = items.filter { $0.status == "blocked" }.count
        if n == 0 { return L.t("沒有項目", "No items") }
        if d == n { return L.t("全部完成", "All done") }
        return "\(d)/\(n) " + L.t("完成", "done") + (b > 0 ? " · " + L.t("卡住", "Blocked") + " \(b)" : "")
    }
    static func when(_ iso: String?) -> String {
        guard let t = ISO.date(iso) else { return "" }
        let m = Int((Date().timeIntervalSince(t) / 60).rounded())
        if m < 1 { return L.t("剛剛", "just now") }
        if m < 60 { return "\(m) " + L.t("分鐘前", "min ago") }
        let f = DateFormatter()
        f.dateFormat = Date().timeIntervalSince(t) < 86400 ? "HH:mm" : "M/d"
        return f.string(from: t)
    }

    private func prompt(_ title: String, _ value: String, then: @escaping (String) -> Void) {
        askValue = value
        // After a context menu closes: the alert waits for it to finish going away.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { ask = Ask(title: title, value: value, then: then) }
    }
    private func step(_ list: Checklist, _ item: ChecklistItem) {
        let next = ["todo": "doing", "doing": "done", "done": "todo", "blocked": "doing"][item.status ?? "todo"] ?? "doing"
        change(["listId": list.id, "update": [["id": item.id, "status": next]]])
    }
    /// One change at a time: a second tap waits for the first, so it steps from what the server has.
    private func change(_ body: JSONBody, then done: (() -> Void)? = nil) {
        guard !changing else { return }
        changing = true
        Task {
            let before = model.error
            if let save { await save(body) } else { model.error = nil; await model.checklist(app, body) }
            changing = false
            if save != nil || model.error == nil { done?() } else if model.error == nil { model.error = before }
        }
    }
}

/// The item's circle: empty to do, a blue ring with a dot doing, green ✓ done, orange ! blocked.
struct StatusCircle: View {
    let status: String
    var body: some View {
        ZStack {
            switch status {
            case "doing": Circle().strokeBorder(DP.blue, lineWidth: 2); Text("●").font(.system(size: 10, weight: .bold)).foregroundStyle(DP.blue)
            case "done": Circle().fill(DP.green); Text("✓").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
            case "blocked": Circle().fill(DP.orange); Text("!").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
            default: Circle().strokeBorder(Color.gray.opacity(0.6), lineWidth: 2)
            }
        }
        .frame(width: 22, height: 22).padding(.top, 1)
        .contentShape(Rectangle().inset(by: -8))
    }
}

enum ChecklistStatus {
    static func label(_ s: String?) -> String {
        switch s {
        case "doing": return L.t("進行中", "Doing")
        case "done": return L.t("完成", "Done")
        case "blocked": return L.t("卡住", "Blocked")
        default: return L.t("待辦", "To do")
        }
    }
    static func icon(_ s: String?) -> String {
        switch s {
        case "doing": return "circle.dotted.circle"
        case "done": return "checkmark.circle.fill"
        case "blocked": return "exclamationmark.octagon"
        default: return "circle"
        }
    }
    static func color(_ s: String?) -> Color {
        switch s {
        case "doing": return .blue
        case "done": return .green
        case "blocked": return .red
        default: return .secondary
        }
    }
}

// MARK: files

/// The chat's files (FilesPanel.vue): every file sent either way, newest first; a row opens
/// it, 到這則訊息 goes to its bubble, an admin deletes one for good after a confirm. A
/// deleted one stays listed, greyed. The list is read again when a new file arrives.
struct FilesSheet: View {
    @Environment(\.closePanel) private var closePanel
    @Environment(AppState.self) private var app
    private var dismiss = PanelDismiss()
    let agentId: String
    var title: String = "agent"
    /// An archived chat's files are not deleted from here (FilesPanel.vue canDelete).
    var archived = false
    /// Changes when the chat gets a bubble or a file (FilesPanel.vue shown).
    var changeKey: String = ""
    var jump: ((String) -> Void)? = nil
    @State private var files: [FileItem] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var preview: PreviewFile?
    @State private var deleting: FileItem?
    @State private var problem: String?
    /// 60 at a time, the next ones as the end comes near (FilesPanel.vue).
    @State private var shown = 60

    private struct Reply: Decodable { @Lenient var files: [FileItem]? }

    var body: some View {
        PanelStack {
            // FilesPanel.vue's look: one rounded list, a 44 still or the kind's
            // icon, the name over "size · who · when", and the row's 到這則訊息, 下載 and 刪除.
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let error { empty(error) }
                    else if !loaded && files.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 18) }
                    else if files.isEmpty { empty(L.t("這個對話還沒有檔案。你或 agent 傳的檔案都會列在這裡。", "No files in this conversation yet. Files you or the agent send are listed here.")) }
                    else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(files.prefix(shown).enumerated()), id: \.element.id) { i, f in
                                fileRow(f)
                                    .overlay(alignment: .top) { if i > 0 { Rectangle().fill(Color.gray.opacity(0.18)).frame(height: 1) } }
                                    .onAppear { if i == min(shown, files.count) - 1, shown < files.count { shown += 60 } }
                            }
                        }
                        .padding(.vertical, 2).padding(.leading, 12).padding(.trailing, 6)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DP.card))
                        .padding(.top, 6).padding(.horizontal, 12).padding(.bottom, 16)
                    }
                }
                .padding(.vertical, 8)
            }
            .background(DP.page.ignoresSafeArea())
            .attachmentPreview($preview)
            .sheetBar(L.t("檔案清單", "File list")) { Button { dismiss() } label: { F7("xmark") }.accessibilityLabel(L.t("關閉", "Close")) }
            .task(id: changeKey) { await load() }
            .alert("CC Agent", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button(L.t("好", "OK"), role: .cancel) {} } message: { Text(problem ?? "") }
            .alert(L.t("刪除檔案", "Delete file"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button(L.t("取消", "Cancel"), role: .cancel) { deleting = nil }
                Button(L.t("好", "OK")) { if let f = deleting { Task { await remove(f) } }; deleting = nil }
            } message: {
                Text(L.t("會永久刪除這個檔案，無法復原。對話裡的訊息會顯示它已刪除。", "This deletes the file for good and cannot be undone. Its message will show it was deleted.") + "\n" + (deleting?.name ?? ""))
            }
        }
        .tint(DP.accent)
    }

    private func empty(_ t: String) -> some View {
        Text(t).font(.system(size: 15)).lineSpacing(4).foregroundStyle(DP.text).opacity(0.6)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 18).padding(.horizontal, 16)
    }

    private func fileRow(_ f: FileItem) -> some View {
        let gone = f.removed == true
        let a = Attachment(id: f.id, name: f.name, size: f.size, removed: f.removed, conversationId: agentId)
        return HStack(spacing: 10) {
            Button { open(f) } label: {
                HStack(spacing: 10) {
                    FileThumb(file: a, agentId: agentId).opacity(gone ? 0.45 : 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.name ?? "").font(.system(size: 15)).foregroundStyle(DP.text)
                            .strikethrough(gone).opacity(gone ? 0.5 : 1).lineSpacing(2)
                            .multilineTextAlignment(.leading)
                        Text(meta(f)).font(.system(size: 12)).foregroundStyle(DP.text).opacity(0.55)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(gone)
            .accessibilityLabel(L.t("預覽", "Preview") + " " + (f.name ?? ""))
            if !gone {
                HStack(spacing: 0) {
                    if let mid = f.messageId, jump != nil {
                        act("bubble_left", L.t("到這則訊息", "Go to the message"), f) { if closePanel == nil { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { jump?(mid) } } else { jump?(mid) } }
                            .accessibilityIdentifier("files.jump.\(f.id)")
                    }
                    act("arrow_down_circle", L.t("下載", "Download"), f) { FileSaver.save(PreviewFile(a, agentId: agentId), app) }
                    if canDelete(f) {
                        act("trash", L.t("刪除檔案", "Delete file"), f, tint: Color(hex: 0xFF453A)) { deleting = f }
                            .accessibilityIdentifier("files.delete.\(f.id)")
                    }
                }
            }
        }
        .padding(.vertical, 9)
    }

    private func act(_ icon: String, _ label: String, _ f: FileItem, tint: Color = DP.accent, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { F7(icon, size: 21).foregroundStyle(tint).frame(width: 34, height: 34).contentShape(Circle()).pointerTint(Color(white: 0.5).opacity(0.15)) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label + " " + (f.name ?? ""))
    }

    /// The file's preview, with the list's other files to step through.
    private func open(_ f: FileItem) {
        func file(_ f: FileItem) -> PreviewFile { PreviewFile(id: f.id, name: f.name ?? f.id, size: f.size ?? 0, conversationId: agentId) }
        var p = file(f)
        p.group = files.filter { $0.removed != true }.map(file)
        preview = p
    }

    private func canDelete(_ f: FileItem) -> Bool { app.user?.isAdmin == true && !archived && f.removed != true }

    /// FilesPanel.vue: (已刪除 ·) size · who · when (the time today, else month/day).
    private func meta(_ f: FileItem) -> String {
        let who: String
        switch f.from {
        case "you": who = L.t("你", "You")
        case "outside": who = L.t("外部對話", "Outside chat")
        case "peer": who = L.t("另一台電腦", "Another machine")
        default: who = title
        }
        var when = ""
        if let d = ISO.date(f.at) {
            let c = Calendar.current, df = DateFormatter()
            df.locale = Locale(identifier: L.isZH ? "zh-TW" : "en-US")
            if c.isDateInToday(d) { df.dateFormat = "HH:mm" }
            else { df.dateFormat = c.component(.year, from: d) == c.component(.year, from: .now) ? "M/d" : "y/M/d" }
            when = df.string(from: d)
        }
        return [gone(f) ? L.t("已刪除", "Deleted") : nil, (f.size ?? 0).byteText, who, when.isEmpty ? nil : when].compactMap { $0 }.joined(separator: " · ")
    }
    private func gone(_ f: FileItem) -> Bool { f.removed == true }

    private func load() async {
        do { let r: Reply = try await app.client.get("conversations/\(agentId)/files"); files = r.files ?? []; error = nil }
        catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
        loaded = true
    }

    private func remove(_ f: FileItem) async {
        do { _ = try await app.client.send(app.client.makeRequest("DELETE", "conversations/\(agentId)/files/\(f.id)")); await load(); app.changeTick += 1 }
        catch { problem = (error as? APIError)?.message ?? error.localizedDescription }
    }
}

/// FileThumb.vue: a picture's or a video's still (44, rounded 8), else the kind's icon.
struct FileThumb: View {
    @Environment(AppState.self) private var app
    let file: Attachment
    let agentId: String
    var body: some View {
        let n = (file.name ?? "").lowercased()
        let still = file.removed != true && (file.isImage || file.isVideo) && !n.hasSuffix(".svg")
        Group {
            if still {
                // The server's still, then (a picture) the file itself, then the kind's icon (FileThumb.vue).
                AuthImage(url: app.client.url("conversations/\(agentId)/attachments/\(file.id)/thumb"), fallback: file.isPicture ? app.client.url("conversations/\(agentId)/attachments/\(file.id)") : nil) { icon(n) }
                    .frame(width: 44, height: 44)
                    .background(DP.text.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                icon(n).frame(width: 44, height: 44)
            }
        }
        .accessibilityHidden(true)
    }
    private func icon(_ n: String) -> some View {
        let ext = (n as NSString).pathExtension
        let name: String
        if file.isImage { name = "photo" }
        else if ["mp3", "m4a", "aac", "wav", "ogg", "oga", "opus", "flac"].contains(ext) { name = "music_note" }
        else if ["mp4", "m4v", "mov", "webm", "ogv"].contains(ext) { name = "film" }
        else if ["zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "tar"].contains(ext) { name = "archivebox" }
        else if ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "csv", "json", "html", "htm"].contains(ext) { name = "doc_text" }
        else { name = "doc" }
        return F7(name, size: 22).foregroundStyle(DP.text2)
    }
}
