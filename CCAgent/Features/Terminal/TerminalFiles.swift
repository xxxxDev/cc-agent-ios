import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Where a file given to a terminal goes: an agent's chat (kept where the agent reads it), or
/// the folder a machine's terminal is in.
enum TerminalFileTarget: Equatable {
    case agent(String)
    case host(String, cwd: String?)
}

/// A file dropped or pasted on a terminal: its path typed at the prompt without Enter
/// (js/terminalDrop.js, ConversationPage.vue filesToTerminal, HostSsh.vue drop).
enum TerminalPaths {
    static let max = 10

    /// As macOS Terminal types a dropped file: what a shell would read otherwise is escaped.
    static func shell(_ p: String) -> String {
        var out = ""
        for u in p.unicodeScalars {
            let v = u.value
            let plain = (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v) || "_-./~+@%:,=".unicodeScalars.contains(u) || v >= 0x80
            if !plain { out += "\\" }
            out.unicodeScalars.append(u)
        }
        return out
    }

    /// Separated by spaces with one after the last; no line break, so nothing is sent.
    static func typed(_ paths: [String]) -> String {
        let list = paths.filter { $0.hasPrefix("/") && !$0.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } }
        return list.isEmpty ? "" : list.map(shell).joined(separator: " ") + " "
    }

    /// A pasted picture is "image.png" every time: named by when it was pasted.
    static func pastedName(_ name: String, _ i: Int, _ date: Date) -> String {
        guard name.range(of: "^image\\.\\w+$", options: [.regularExpression, .caseInsensitive]) != nil else { return name }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        return "pasted-" + f.string(from: date) + (i > 0 ? "-\(i + 1)" : "") + "." + (name as NSString).pathExtension
    }
}

/// The terminal's compose box: its words and files until they are sent, all of them with
/// Enter, or kept for another try.
@MainActor @Observable
final class TerminalDraft {
    var text = ""
    private(set) var files: [DraftFile] = []
    @ObservationIgnored private(set) var urls: [UUID: URL] = [:]
    private(set) var uploading = false

    func attach(_ picked: [URL]) {
        for u in picked {
            let d = DraftFile(name: u.lastPathComponent)
            d.size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? nil
            if UTType(filenameExtension: u.pathExtension)?.conforms(to: .image) == true {
                d.thumb = UIImage(contentsOfFile: u.path)?.preparingThumbnail(of: CGSize(width: 96, height: 96))
            }
            urls[d.id] = u
            files.append(d)
        }
    }
    func detach(_ d: DraftFile) {
        files.removeAll { $0.id == d.id }
        if let u = urls.removeValue(forKey: d.id) { TempCopy.remove([u]) }
    }
    /// The pane gone: the copies kept for the files go.
    func dropCopies() { TempCopy.remove(Array(urls.values)) }

    /// What is written goes in as one paste and Enter, on the line that was up when Send was
    /// pressed (`line`), and only there (`deliver`). With files for an agent (`agent`): up first
    /// on the server the send began on, their paths after the words, typed only when every one
    /// has its path. The words leave the box as the send begins (a second Send meanwhile finds
    /// nothing, and what is typed meanwhile stays); when nothing went in they come back in front
    /// of what was typed since, the files stay, and copies that went up are taken back on that
    /// same server. When the line went while they were going in, it is said, and nothing is sent
    /// again by itself. Without an agent the files stay and the words go.
    func send(_ app: AppState, _ sender: TerminalFileSender, agent: String?, line: () -> Int?, deliver: (String, Int) async -> TerminalDelivery) async {
        guard !uploading, let at = line() else { return }
        let raw = text, words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = agent, !files.isEmpty else {
            guard !words.isEmpty else { return }
            text = ""
            uploading = true
            defer { uploading = false }
            switch await deliver(raw, at) {
            case .sent: break
            case .notSent: putBack(raw)
            case .unsure: putBack(raw); sender.problem = Self.unsure
            }
            return
        }
        let sent = files
        let picked = sent.compactMap { urls[$0.id] }
        guard sent.count <= TerminalPaths.max else { sender.problem = L.t("最多 10 個附件", "Up to 10 attachments"); return }
        guard picked.count == sent.count else { sender.problem = L.t("無法放到終端機", "Could not put it in the terminal"); return }
        text = ""
        uploading = true
        defer { uploading = false }
        let r = await sender.toAgent(app, id, picked)
        guard r.whole, !r.text.isEmpty, line() == at else {
            if !r.ids.isEmpty { sender.forget(r.client, id, r.ids, say: sender.problem == nil) }
            putBack(words)
            return
        }
        switch await deliver((words.isEmpty ? "" : words + " ") + r.text, at) {
        case .sent:
            for d in sent { detach(d) }
        case .notSent:
            sender.forget(r.client, id, r.ids)
            putBack(words)
        case .unsure:
            // The paths may be in: the files they name stay on the server, the box keeps the words.
            for d in sent { detach(d) }
            putBack(words)
            sender.problem = Self.unsure
        }
    }
    private func putBack(_ words: String) { text = [words, text].filter { !$0.isEmpty }.joined(separator: " ") }
    static let unsure = L.t("終端機在送出時斷線，可能沒有送到，請看終端機畫面確認", "The terminal went offline while sending; it may not have arrived. Check the terminal.")
}

/// Where files dropped on a terminal go, fixed when they are dropped: the line up then (nil when
/// none was) and whether the box was open (their paths go in it then). Files that arrive later
/// still go there: to a line opened since, nothing is typed.
struct TerminalLanding: Equatable {
    let line: Int?
    let intoBox: Bool
    @MainActor init(socket: TerminalSocket, composing: Bool) {
        line = socket.ready ? socket.line : nil
        intoBox = composing
    }
}

/// Text typed into a terminal from the app's own box: made as the page would paste it, then sent
/// on the line asked for, with Enter after it, through the same line.
@MainActor
enum TerminalInput {
    static func deliver(_ text: String, enter: Bool, screen: TerminalScreen, socket: TerminalSocket, on line: Int) async -> TerminalDelivery {
        guard socket.ready, socket.line == line, let d = await screen.pasteData(text) else { return .notSent }
        return await socket.deliver(enter ? [d, "\r"] : [d], on: line)
    }

    /// Paths of dropped files: put in the box while one is being written (`insert`, given when
    /// the box is open); else typed, without Enter, on the line that was up when they were
    /// dropped (`line`, nil when none was), and only there.
    static func drop(_ text: String, insert: ((String) -> Void)?, screen: TerminalScreen, socket: TerminalSocket, on line: Int?) async -> TerminalDelivery {
        if let insert { insert(text); return .sent }
        guard let line else { return .notSent }
        return await deliver(text, enter: false, screen: screen, socket: socket, on: line)
    }
}

/// Sends files up for one terminal. What went wrong is `problem`.
@MainActor @Observable
final class TerminalFileSender {
    var problem: String?
    var sending = ""
    /// The overwrite question: gone without an answer (its button runs before the alert clears
    /// this), it is No, so the drop waiting on it ends.
    var confirm: ConfirmRequest? { didSet { if confirm == nil, oldValue != nil { answer(false) } } }
    private struct Path: Decodable { let path: String }

    /// The paths of the files that went up, and their ids; `whole` only when every file given
    /// went up and has its path in the text (a send with Enter goes only then). Every request,
    /// the clean-up after included, goes to the server it began on (`client`): another one
    /// chosen meanwhile, and nothing more goes up and it is not whole.
    /// `used`: the ids whose paths are in `text` (the others went up and are in no path).
    func toAgent(_ app: AppState, _ id: String, _ urls: [URL]) async -> (text: String, ids: [String], whole: Bool, client: APIClient, used: [String]) {
        var urls = urls, whole = true
        if urls.count > TerminalPaths.max { problem = L.t("最多 10 個附件", "Up to 10 attachments"); urls = Array(urls.prefix(TerminalPaths.max)); whole = false }
        var paths: [String] = [], ids: [String] = [], used: [String] = []
        let c = app.client
        let now = Date(), up = Uploader(client: c, base: "conversations/\(id)/uploads")
        for (i, u) in urls.enumerated() {
            guard c === app.client else { whole = false; break }
            do {
                let f = try await up.upload(file: u, name: TerminalPaths.pastedName(u.lastPathComponent, i, now))
                ids.append(f.id)
                let r: Path = try await c.call("POST", "conversations/\(id)/attachments/\(f.id)/terminal-path", json: [:])
                paths.append(r.path)
                if !TerminalPaths.typed([r.path]).isEmpty { used.append(f.id) }
            } catch { whole = false; problem = L.t("無法放到終端機", "Could not put it in the terminal") + ": " + message(error) }
        }
        if c !== app.client { whole = false }
        // A path the prompt could not take (not absolute, a control character) is left out of the text.
        if paths.contains(where: { TerminalPaths.typed([$0]).isEmpty }) {
            whole = false
            if problem == nil { problem = L.t("無法放到終端機", "Could not put it in the terminal") }
        }
        return (TerminalPaths.typed(paths), ids, whole, c, used)
    }

    /// Files dropped or pasted on an agent's terminal: up, then their paths typed (`type`, which
    /// says how that went), only on the server they went up to. Every copy not named in what was
    /// typed is taken back on that server: all of them when nothing was typed; when it is not
    /// known whether the paths went in, the ones they name stay and it is said.
    func give(_ app: AppState, _ id: String, _ urls: [URL], type: (String) async -> TerminalDelivery) async {
        let r = await toAgent(app, id, urls)
        let went: TerminalDelivery = !r.text.isEmpty && r.client === app.client ? await type(r.text) : .notSent
        let unused = went == .notSent ? r.ids : r.ids.filter { !r.used.contains($0) }
        if went == .unsure { problem = TerminalDraft.unsure }
        if !unused.isEmpty { forget(r.client, id, unused, say: problem == nil) }
    }

    /// Not typed in after all: the files go again rather than stay, on the server they went up
    /// to (`client`, as toAgent gave it), never on one chosen since.
    /// `say` false: the upload's own problem is the one to tell.
    func forget(_ client: APIClient, _ id: String, _ ids: [String], say: Bool = true) {
        if say { problem = L.t("終端機尚未連線，路徑沒有打進去", "The terminal is not connected; the path was not typed") }
        for f in ids { Task { _ = try? await client.call("DELETE", "conversations/\(id)/attachments/\(f)") as JSONValue } }
    }

    /// To the folder the machine's terminal is in.
    func toHost(_ app: AppState, _ id: String, cwd: String?, _ urls: [URL]) async -> String {
        defer { sending = "" }
        // One path segment, encoded once: the client's URL builder encodes what is left (a "%"
        // put in here would go as "%25", and "c-…" would reach the server as "c%2D…").
        let host = id.urlPath, c = app.client
        var paths: [String] = []
        do {
            let dir: String
            let at = (cwd ?? "").isEmpty ? "~" : cwd!
            if let r: Path = try? await c.get("hosts/\(host)/files", query: ["path": at]) { dir = r.path }
            else { dir = try await c.get("hosts/\(host)/files", query: ["path": ""], as: Path.self).path }
            let word = L.t("上傳中", "Uploading")
            for u in urls {
                let name = u.lastPathComponent
                sending = "\(word) \(name) → \(dir)"
                let a = try await Uploader(client: c, base: "host-uploads").upload(file: u, name: name) { f in
                    Task { @MainActor in if !self.sending.isEmpty { self.sending = "\(word) \(Int((f * 100).rounded()))% → \(dir)" } }
                }
                var overwrite = false
                var reply: JSONValue?
                while reply == nil {
                    do { reply = try await c.call("POST", "hosts/\(host)/receive", json: ["attachmentId": a.id, "toDir": dir, "overwrite": overwrite], as: JSONValue.self) }
                    catch {
                        guard (error as? APIError)?.status == 409, !overwrite else { throw error }
                        guard await askOverwrite(message(error)) else { break }
                        overwrite = true
                    }
                }
                guard let r = reply else { continue }
                if r["local"]?.bool != true, let job = r["id"]?.string { try await wait(c, job, word) }
                paths.append((dir.hasSuffix("/") ? dir : dir + "/") + (r["name"]?.string ?? name))
            }
        } catch { problem = message(error) }
        // Another server meanwhile: its paths are not typed into this terminal.
        return c === app.client ? TerminalPaths.typed(paths) : ""
    }

    private func wait(_ c: APIClient, _ job: String, _ word: String) async throws {
        for _ in 0..<1800 {
            let r = try await c.get("host-transfers", as: JSONValue.self)
            let t = r["transfers"]?.array?.first { $0["id"]?.string == job }
            if t?["state"]?.string == "done" { return }
            if t?["state"]?.string != "running" {
                throw APIError(status: 0, message: t?["error"]?.string ?? L.t("失敗", "Failed"), code: nil, retryAfter: nil, body: nil)
            }
            sending = "\(word) \(t?["percent"]?.int ?? 0)%"
            try await Task.sleep(for: .milliseconds(800))
        }
        throw APIError(status: 0, message: L.t("失敗", "Failed"), code: nil, retryAfter: nil, body: nil)
    }

    /// Asked one at a time: a second drop waits for the first question's answer.
    private var waiting: CheckedContinuation<Bool, Never>?
    private var gone = false
    private func askOverwrite(_ text: String) async -> Bool {
        while waiting != nil, !gone { try? await Task.sleep(for: .milliseconds(150)) }
        if gone { return false }
        return await withCheckedContinuation { c in
            waiting = c
            let r = ConfirmRequest(title: L.t("覆蓋檔案", "Replace files"), text: text + L.t("。要蓋過去嗎？", ". Replace it?"), action: L.t("好", "OK"))
            let id = r.id
            var q = r
            // Each button answers its own question only: a late call of an old one finds it gone.
            q.ok = { [weak self] in self?.answer(true, for: id) }
            q.cancel = { [weak self] in self?.answer(false, for: id) }
            asking = id
            confirm = q
        }
    }
    @ObservationIgnored private var asking: UUID?
    private func answer(_ yes: Bool, for id: UUID? = nil) {
        if let id, id != asking { return }
        asking = nil
        waiting?.resume(returning: yes); waiting = nil
    }
    /// The terminal is left: a question still open is No.
    func leave() { gone = true; confirm = nil; answer(false) }
    func back() { gone = false }

    private func message(_ e: Error) -> String { hostMessage((e as? APIError)?.message ?? e.localizedDescription) }
}

/// Files waiting to go up, each in a temporary folder of its own under its own name.
enum TempCopy {
    private static func place(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let n = name.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(n.isEmpty || n == "." || n == ".." ? "file" : n)
    }
    static func write(_ data: Data, name: String) -> URL? {
        guard let u = try? place(name), (try? data.write(to: u)) != nil else { return nil }
        return u
    }
    /// A file picked in the system's file picker.
    static func copy(_ url: URL) -> URL? {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let u = try? place(url.lastPathComponent), (try? FileManager.default.copyItem(at: url, to: u)) != nil else { return nil }
        return u
    }
    static func remove(_ urls: [URL]) { for u in urls { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) } }
}

/// The system's menu an upload button answers with on an iPhone: photos, the camera, files.
/// Picked ones come as temporary copies (TempCopy.remove them after).
struct UploadMenu<Label: View>: View {
    var picked: ([URL]) -> Void
    @ViewBuilder var label: () -> Label
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var refused = 0

    var body: some View {
        Menu {
            Button { showPhotos = true } label: { SwiftUI.Label(L.t("照片圖庫", "Photo Library"), systemImage: "photo.on.rectangle") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: { SwiftUI.Label(L.t("拍照或錄影", "Take Photo or Video"), systemImage: "camera") }
            }
            Button { showFiles = true } label: { SwiftUI.Label(L.t("選擇檔案", "Choose File"), systemImage: "folder") }
        } label: { label() }
        .photosPicker(isPresented: $showPhotos, selection: $photos, matching: .any(of: [.images, .videos]))
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task {
                var urls: [URL] = []
                for i in items { if let f = try? await i.loadTransferable(type: PickedFile.self) { urls.append(f.url) } else if let u = await PickedFile.still(i) { urls.append(u) } }
                refused = items.count - urls.count
                if !urls.isEmpty { picked(urls) }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { let u = urls.compactMap(TempCopy.copy); if !u.isEmpty { picked(u) } }
        }
        .fullScreenCover(isPresented: $showCamera) { CameraPicker { u in if let u { picked([u]) } }.ignoresSafeArea() }
        // The same note as the chat's when a picked item can't be attached.
        .alert(L.t("這個項目無法加入附件", "This item can't be attached"), isPresented: Binding(get: { refused > 0 }, set: { if !$0 { refused = 0 } })) {
            Button(L.t("好", "OK"), role: .cancel) {}
        }
    }
}
