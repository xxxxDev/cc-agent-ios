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

/// Sends files up for one terminal. What went wrong is `problem`.
@MainActor @Observable
final class TerminalFileSender {
    var problem: String?
    var sending = ""
    var confirm: ConfirmRequest?
    private struct Path: Decodable { let path: String }

    /// The paths of the files that went up, and their ids.
    func toAgent(_ app: AppState, _ id: String, _ urls: [URL]) async -> (text: String, ids: [String]) {
        var urls = urls
        if urls.count > TerminalPaths.max { problem = L.t("最多 10 個附件", "Up to 10 attachments"); urls = Array(urls.prefix(TerminalPaths.max)) }
        var paths: [String] = [], ids: [String] = []
        let now = Date(), up = Uploader(client: app.client, base: "conversations/\(id)/uploads")
        for (i, u) in urls.enumerated() {
            do {
                let f = try await up.upload(file: u, name: TerminalPaths.pastedName(u.lastPathComponent, i, now))
                ids.append(f.id)
                let r: Path = try await app.client.call("POST", "conversations/\(id)/attachments/\(f.id)/terminal-path", json: [:])
                paths.append(r.path)
            } catch { problem = L.t("無法放到終端機", "Could not put it in the terminal") + ": " + message(error) }
        }
        return (TerminalPaths.typed(paths), ids)
    }

    /// Not typed in after all: the files go again rather than stay.
    /// `say` false: the upload's own problem is the one to tell.
    func forget(_ app: AppState, _ id: String, _ ids: [String], say: Bool = true) {
        if say { problem = L.t("終端機尚未連線，路徑沒有打進去", "The terminal is not connected; the path was not typed") }
        for f in ids { Task { _ = try? await app.client.call("DELETE", "conversations/\(id)/attachments/\(f)") as JSONValue } }
    }

    /// To the folder the machine's terminal is in.
    func toHost(_ app: AppState, _ id: String, cwd: String?, _ urls: [URL]) async -> String {
        defer { sending = "" }
        let host = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
        var paths: [String] = []
        do {
            let dir: String
            let at = (cwd ?? "").isEmpty ? "~" : cwd!
            if let r: Path = try? await app.client.get("hosts/\(host)/files", query: ["path": at]) { dir = r.path }
            else { dir = try await app.client.get("hosts/\(host)/files", query: ["path": ""], as: Path.self).path }
            let word = L.t("上傳中", "Uploading")
            for u in urls {
                let name = u.lastPathComponent
                sending = "\(word) \(name) → \(dir)"
                let a = try await Uploader(client: app.client, base: "host-uploads").upload(file: u, name: name) { f in
                    Task { @MainActor in if !self.sending.isEmpty { self.sending = "\(word) \(Int((f * 100).rounded()))% → \(dir)" } }
                }
                var overwrite = false
                var reply: JSONValue?
                while reply == nil {
                    do { reply = try await app.client.call("POST", "hosts/\(host)/receive", json: ["attachmentId": a.id, "toDir": dir, "overwrite": overwrite], as: JSONValue.self) }
                    catch {
                        guard (error as? APIError)?.status == 409, !overwrite else { throw error }
                        guard await askOverwrite(message(error)) else { break }
                        overwrite = true
                    }
                }
                guard let r = reply else { continue }
                if r["local"]?.bool != true, let job = r["id"]?.string { try await wait(app, job, word) }
                paths.append((dir.hasSuffix("/") ? dir : dir + "/") + (r["name"]?.string ?? name))
            }
        } catch { problem = message(error) }
        return TerminalPaths.typed(paths)
    }

    private func wait(_ app: AppState, _ job: String, _ word: String) async throws {
        for _ in 0..<1800 {
            let r = try await app.client.get("host-transfers", as: JSONValue.self)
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
            confirm = ConfirmRequest(title: L.t("覆蓋檔案", "Replace files"), text: text + L.t("。要蓋過去嗎？", ". Replace it?"), action: L.t("好", "OK"),
                                     ok: { [weak self] in self?.answer(true) }, cancel: { [weak self] in self?.answer(false) })
        }
    }
    private func answer(_ yes: Bool) { waiting?.resume(returning: yes); waiting = nil }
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
