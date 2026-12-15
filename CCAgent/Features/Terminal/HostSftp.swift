import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The Terminal tab's SFTP view on a phone (HostSftp.vue, its `narrow` layout): one side at
// a time, this computer or the machine, switched above; a row's actions on a long press or
// a swipe; files sent across, to the device and from it, with their progress underneath.
// Server side: server/hostRoutes.js (/hosts/:id/files, /transfers, /receive,
// /fetch, /host-transfers, /host-uploads, /hosts/local/file).

/// One side of the view: this computer (`local`) or the machine (`remote`).
enum SftpSide: String, Hashable, Sendable { case local, remote
    var other: SftpSide { self == .local ? .remote : .local }
}

/// One line of a folder's listing (hostTerminal.js localList / parseLs).
struct SftpEntry: Hashable, Identifiable {
    var id: String { name }
    let name: String
    let dir: Bool
    let link: Bool
    let size: Double?
    /// ISO time for this computer's files, `ls -la`'s own words for a machine's.
    let modified: String
    let mode: String

    init?(_ v: JSONValue) {
        guard let n = v["name"]?.string, !n.isEmpty else { return nil }
        name = n
        dir = v["dir"]?.bool ?? false
        link = v["link"]?.bool ?? false
        size = v["size"]?.double
        modified = v["modified"]?.string ?? ""
        mode = v["mode"]?.string ?? ""
    }
}

/// One side's folder as last read.
struct SftpPane {
    var path = ""
    var display = ""
    var parent: String?
    var entries: [SftpEntry] = []
    var loading = false
    var error = ""
    /// Folders this side has been in: back pops the last, forward undoes a back.
    var back: [String] = []
    var forward: [String] = []
    var selected: Set<String> = []
    var turn = 0
}

/// A transfer as the list shows it: the server's (publicTransfer), or one the device runs.
struct SftpTransfer: Identifiable, Hashable {
    let id: String
    var hostId = ""
    var direction: String
    var name: String
    var count: Int
    /// nil while the size is not known (a file coming down to the device).
    var percent: Int?
    var state: String
    var error: String
    var fromDevice = false
    var toDevice = false
    var ready = false
    /// Run by the app itself (an upload in parts, a download to the device): no cancel.
    var device = false

    init(id: String, direction: String, name: String, percent: Int?, fromDevice: Bool, toDevice: Bool) {
        self.id = id; self.direction = direction; self.name = name; self.count = 1; self.percent = percent
        self.state = "running"; self.error = ""; self.fromDevice = fromDevice; self.toDevice = toDevice; self.device = true
    }

    init?(_ v: JSONValue) {
        guard let i = v["id"]?.string else { return nil }
        id = i
        hostId = v["hostId"]?.string ?? ""
        direction = v["direction"]?.string ?? "upload"
        name = v["name"]?.string ?? ""
        count = v["count"]?.int ?? 1
        percent = v["percent"]?.int ?? 0
        state = v["state"]?.string ?? "running"
        error = v["error"]?.string ?? ""
        fromDevice = v["fromDevice"]?.bool ?? false
        toDevice = v["toDevice"]?.bool ?? false
        ready = v["ready"]?.bool ?? false
    }
}

/// A file fetched for the device, handed to the share sheet; its folder goes when it closes.
struct SftpShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - text

enum SftpText {
    /// ct() with {names} filled in.
    static func fmt(_ zh: String, _ en: String, _ vars: [String: String]) -> String {
        var s = L.t(zh, en)
        for (k, v) in vars { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
        return s
    }

    /// hostText.js hostMessage: the server's Chinese sentence in the app's language, the whole
    /// of it or a known head with its own tail (file names).
    static let english: [String: String] = [
        "找不到這個檔案或資料夾": "File or folder not found",
        "資料夾要先壓縮才能下載": "Compress a folder before downloading it",
        "這是捷徑（符號連結），請改下載它指到的檔案": "This is a link (symbolic link); download the file it points to",
        "這是捷徑（符號連結），請改它指到的檔案": "This is a link; change the file it points to",
        "已經有同名的檔案": "A file of that name is already there",
        "同時最多 4 個傳輸，等前面的傳完": "At most 4 transfers at once; wait for one to finish",
        "另一邊已經有同名的檔案：": "The other side already has a file of that name: ",
        "這個資料夾不能這樣改": "This folder cannot be changed this way",
        "權限要寫成三或四位數字，例如 644": "Permissions are three or four digits, such as 644",
        "SFTP 逾時": "SFTP timed out",
        "名稱不正確": "The name is not valid",
        "這台電腦的磁碟空間不夠放這個檔案": "Not enough free disk space on this computer for this file",
        "找不到這個傳輸": "Transfer not found",
        "沒有權限打開這個資料夾": "No permission to open this folder",
        "找不到這個資料夾": "Folder not found",
        "這不是資料夾": "This is not a folder",
        "路徑要從 / 開始": "The path must start with /",
        "一次最多 50 個": "At most 50 at a time",
        "清單太長": "The list is too long",
    ]
    static func host(_ m: String) -> String {
        if let en = english[m] { return L.t(m, en) }
        if let i = m.firstIndex(of: "：") {
            let head = String(m[...i])
            if let en = english[head] { return L.t(head, en) + m[m.index(after: i)...] }
        }
        return m
    }

    static func size(_ n: Double?) -> String {
        guard var n, n.isFinite else { return "" }
        if n < 1024 { return "\(Int(n)) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var i = -1
        repeat { n /= 1024; i += 1 } while n >= 1024 && i < units.count - 1
        return (n >= 10 ? String(Int(n.rounded())) : String(format: "%.1f", n)) + " " + units[i]
    }

    /// An ISO time as M/D HH:MM (the year too when not this one); ls's own words as they are.
    static func when(_ m: String) -> String {
        guard !m.isEmpty else { return "" }
        guard m.range(of: #"^\d{4}-"#, options: .regularExpression) != nil else { return m }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d = iso.date(from: m) ?? ISO8601DateFormatter().date(from: m) else { return m }
        let cal = Calendar.current, c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        let year = c.year == cal.component(.year, from: Date()) ? "" : "\(c.year ?? 0)/"
        return year + String(format: "%d/%d %02d:%02d", c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }
}

// MARK: - model

@MainActor @Observable
final class SftpModel {
    var hostId = ""
    var hostName = ""
    var client: APIClient?
    var local = SftpPane()
    var remote = SftpPane()
    var transfers: [SftpTransfer] = []
    var deviceJobs: [SftpTransfer] = []
    var confirm: ConfirmRequest?
    var prompt: PromptRequest?
    var share: SftpShareFile?
    @ObservationIgnored private var watching: Set<String> = []
    @ObservationIgnored private var taking: Set<String> = []
    @ObservationIgnored private var poll: Task<Void, Never>?

    var solo: Bool { hostId == "local" }
    func idOf(_ s: SftpSide) -> String { s == .local ? "local" : hostId }
    func pane(_ s: SftpSide) -> SftpPane { s == .local ? local : remote }
    func edit(_ s: SftpSide, _ f: (inout SftpPane) -> Void) { if s == .local { f(&local) } else { f(&remote) } }
    var shownTransfers: [SftpTransfer] { Array((deviceJobs + transfers).prefix(4)) }

    func start(client: APIClient, hostId: String, hostName: String) {
        // Turning to another machine lets the server sign out of the one shown before.
        if hostId != self.hostId { release() }
        self.client = client; self.hostId = hostId; self.hostName = hostName
        poll?.cancel(); watching = []; taking = []
        local = SftpPane(); remote = SftpPane(); transfers = []
        Task { await load(.local, at: "~") }
        if !solo { Task { await load(.remote, at: "") } }
        Task { await refreshTransfers() }
    }
    func stop() { poll?.cancel(); poll = nil }
    isolated deinit { release() }
    /// The view closing lets the server sign out of the machine it showed when nothing else uses
    /// that connection, so its light goes grey at once (HostSftp.vue release, hostTerminal.js).
    private func release() {
        guard let client, !hostId.isEmpty, hostId != "local" else { return }
        let id = hostId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? hostId
        Task { _ = try? await client.call("POST", "hosts/\(id)/release") }
    }

    // MARK: requests

    /// The path as a query value with + and & escaped too (URLComponents leaves + as it is,
    /// which the server reads as a space).
    private func request(_ method: String, _ path: String, query: [String: String] = [:], json: JSONBody? = nil) -> URLRequest {
        guard let client else { return URLRequest(url: URL(string: "about:blank")!) }
        let body = json?.data ?? (method == "GET" || method == "DELETE" ? nil : Data("{}".utf8))
        var r = client.makeRequest(method, path, body: body)
        if !query.isEmpty, let u = r.url, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "+&=?#")
            c.percentEncodedQuery = query.sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
                .joined(separator: "&")
            r.url = c.url
        }
        return r
    }

    private func json(_ method: String, _ path: String, query: [String: String] = [:], body: JSONBody? = nil) async throws -> JSONValue {
        guard let client else { throw APIError(status: 0, message: "No client", code: nil, retryAfter: nil, body: nil) }
        let (d, _) = try await client.send(request(method, path, query: query, json: body))
        return try client.decode(d)
    }

    private func hostPath(_ s: SftpSide, _ tail: String) -> String { "hosts/\(idOf(s))/\(tail)" }

    // MARK: folders

    func join(_ dir: String, _ name: String) -> String { dir.hasSuffix("/") ? dir + name : dir + "/" + name }

    /// HostSftp.vue load(): only the last of quick taps is shown; a move other than a refresh
    /// goes on the way back (or forward).
    func load(_ s: SftpSide, at: String? = nil, move: String = "go") async {
        var turn = 0, from = ""
        edit(s) { p in p.loading = true; p.error = ""; p.turn += 1; turn = p.turn; from = p.path }
        do {
            let r = try await json("GET", hostPath(s, "files"), query: ["path": at ?? from])
            guard pane(s).turn == turn else { return }
            let path = r["path"]?.string ?? ""
            let entries = (r["entries"]?.array ?? []).compactMap(SftpEntry.init).sorted {
                $0.dir != $1.dir ? $0.dir : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            edit(s) { p in
                if !from.isEmpty, path != from {
                    if move == "back" { _ = p.back.popLast(); p.forward.append(from) }
                    else if move == "forward" { _ = p.forward.popLast(); p.back.append(from) }
                    else { if p.back.last != from { p.back.append(from) }; p.forward = [] }
                }
                p.path = path; p.display = r["display"]?.string ?? path
                p.parent = r["parent"]?.string; p.entries = entries; p.selected = []; p.loading = false
            }
        } catch {
            guard pane(s).turn == turn else { return }
            edit(s) { p in
                p.error = SftpText.host(errorText(error)).isEmpty ? L.t("讀取失敗", "Could not read it") : SftpText.host(errorText(error))
                // A folder gone since it was visited is dropped from the way back or forward.
                if move == "back" { _ = p.back.popLast() } else if move == "forward" { _ = p.forward.popLast() }
                p.loading = false
            }
        }
    }

    func up(_ s: SftpSide) { if let p = pane(s).parent { Task { await load(s, at: p) } } }
    func step(_ s: SftpSide, _ by: Int) {
        let p = pane(s), list = by < 0 ? p.back : p.forward
        guard let to = list.last, !p.loading else { return }
        Task { await load(s, at: to, move: by < 0 ? "back" : "forward") }
    }
    func open(_ s: SftpSide, _ e: SftpEntry) { if e.dir { Task { await load(s, at: join(pane(s).path, e.name)) } } }
    func toggle(_ s: SftpSide, _ e: SftpEntry) { edit(s) { p in if p.selected.contains(e.name) { p.selected.remove(e.name) } else { p.selected.insert(e.name) } } }

    /// A tap on a phone: with several ticked it ticks; a folder opens; a file is picked alone.
    func tapped(_ s: SftpSide, _ e: SftpEntry) {
        if pane(s).selected.count > 1 { return toggle(s, e) }
        if e.dir { return open(s, e) }
        edit(s) { $0.selected = [e.name] }
    }

    /// The names an action is for: all ticked ones when this row is one of them.
    func picked(_ s: SftpSide, _ e: SftpEntry) -> [String] {
        let sel = pane(s).selected
        return sel.contains(e.name) ? pane(s).entries.map(\.name).filter { sel.contains($0) } : [e.name]
    }

    private func alert(_ e: Error) { confirm = ConfirmRequest(title: SftpText.host(errorText(e))) }

    private func op(_ s: SftpSide, _ body: [String: Any]) async {
        do { _ = try await json("POST", hostPath(s, "files"), body: JSONBody(body)) } catch { alert(error) }
        await load(s)
    }

    func mkdir(_ s: SftpSide) {
        prompt = PromptRequest(title: L.t("新增資料夾", "New folder"), text: L.t("資料夾名稱", "Folder name")) { [weak self] name in
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !n.isEmpty else { return }
            let at = self.pane(s).path
            Task { await self.op(s, ["op": "mkdir", "path": at, "name": n]) }
        }
    }

    func rename(_ s: SftpSide, _ e: SftpEntry) {
        let full = join(pane(s).path, e.name)
        prompt = PromptRequest(title: L.t("重新命名", "Rename"), text: L.t("新的名稱", "New name"), value: e.name) { [weak self] name in
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !n.isEmpty, n != e.name else { return }
            Task { await self.op(s, ["op": "rename", "path": full, "name": n]) }
        }
    }

    func chmod(_ s: SftpSide, _ e: SftpEntry) {
        let full = join(pane(s).path, e.name)
        let now = e.mode.range(of: #"^[0-7]+$"#, options: .regularExpression) != nil ? String(e.mode.suffix(3)) : ""
        prompt = PromptRequest(title: L.t("修改權限", "Permissions"), text: L.t("權限（例如 644、755）", "Permissions (such as 644 or 755)"), value: now, keyboard: .numberPad) { [weak self] mode in
            let m = mode.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !m.isEmpty else { return }
            Task { await self.op(s, ["op": "chmod", "path": full, "mode": m]) }
        }
    }

    func delete(_ s: SftpSide, _ e: SftpEntry) {
        let names = picked(s, e), dir = pane(s).path
        let what = names.count == 1 ? names[0] : SftpText.fmt("{n} 個項目", "{n} items", ["n": String(names.count)])
        confirm = ConfirmRequest(title: L.t("刪除", "Delete"), text: SftpText.fmt("刪除 {what}？刪掉就救不回來。", "Delete {what}? It cannot be brought back.", ["what": what]),
                                 action: L.t("好", "OK")) { [weak self] in
            guard let self else { return }
            Task {
                for n in names { do { _ = try await self.json("POST", self.hostPath(s, "files"), body: JSONBody(["op": "delete", "path": self.join(dir, n)])) } catch { self.alert(error) } }
                await self.load(s)
            }
        }
    }

    /// f7.dialog.confirm for a name already on the other side: true to replace it.
    private func askOverwrite(_ e: Error) async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            confirm = ConfirmRequest(title: L.t("覆蓋檔案", "Replace files"),
                                     text: SftpText.fmt("{message}。要蓋過去嗎？", "{message}. Replace it?", ["message": SftpText.host(errorText(e))]),
                                     action: L.t("好", "OK"), ok: { done.resume(returning: true) }, cancel: { done.resume(returning: false) })
        }
    }

    // MARK: transfers

    /// Files across to the other side's folder (or a folder in it).
    func send(from s: SftpSide, names: [String], toDir: String? = nil) {
        guard !names.isEmpty, !solo else { return }
        let items = names.map { join(pane(s).path, $0) }
        let to = toDir ?? pane(s.other).path
        Task {
            var overwrite = false
            while true {
                do {
                    _ = try await json("POST", "hosts/\(hostId)/transfers", body: JSONBody(["direction": s == .local ? "upload" : "download", "items": items, "toDir": to, "overwrite": overwrite]))
                    break
                } catch {
                    if (error as? APIError)?.status == 409, !overwrite, await askOverwrite(error) { overwrite = true; continue }
                    if (error as? APIError)?.status != 409 || overwrite { alert(error) }
                    return
                }
            }
            await refreshTransfers()
        }
    }

    func refreshTransfers() async {
        poll?.cancel()
        guard let r = try? await json("GET", "host-transfers") else { return }
        let mine = (r["transfers"]?.array ?? []).compactMap(SftpTransfer.init).filter { $0.hostId == hostId }
        for t in mine where watching.contains(t.id) && t.state == "done" {
            watching.remove(t.id)
            Task { await load(t.direction == "upload" ? .remote : .local) }
        }
        for t in mine where t.state == "running" { watching.insert(t.id) }
        transfers = mine
        for t in mine where t.toDevice && t.ready && taking.contains(t.id) {
            taking.remove(t.id)
            Task { await toDevice("host-transfers/\(t.id)/file", query: [:], name: t.name) }
        }
        if mine.contains(where: { $0.state == "running" }) {
            poll = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
                await self?.refreshTransfers()
            }
        }
    }

    func cancel(_ t: SftpTransfer) {
        Task {
            _ = try? await json("DELETE", "host-transfers/\(t.id)")
            await refreshTransfers()
        }
    }

    private func job(_ id: String, _ f: (inout SftpTransfer) -> Void) {
        if let i = deviceJobs.firstIndex(where: { $0.id == id }) { f(&deviceJobs[i]) }
    }
    private func dropJob(_ id: String, after seconds: Double) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.deviceJobs.removeAll { $0.id == id }
        }
    }

    // MARK: the device in the admin's hand

    /// Files picked on the phone: each goes up in parts (host-uploads), then to the folder.
    func fromDevice(_ s: SftpSide, urls: [URL], toDir dir: String? = nil) {
        guard let client else { return }
        let toDir = dir ?? pane(s).path, target = idOf(s)
        for url in urls {
            let ok = url.startAccessingSecurityScopedResource()
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sftp-up-" + UUID().uuidString, isDirectory: true)
            let dest = tmp.appendingPathComponent(url.lastPathComponent)
            var copied = false
            do {
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url, to: dest)
                copied = true
            } catch {}
            if ok { url.stopAccessingSecurityScopedResource() }
            let id = "device-" + UUID().uuidString
            var j = SftpTransfer(id: id, direction: "upload", name: url.lastPathComponent, percent: 0, fromDevice: true, toDevice: false)
            if !copied { j.state = "failed"; j.error = L.t("讀取失敗", "Could not read it") }
            deviceJobs = Array(([j] + deviceJobs).prefix(6))
            guard copied else { continue }
            Task {
                defer { try? FileManager.default.removeItem(at: tmp) }
                do {
                    let up = Uploader(client: client, base: "host-uploads")
                    let a = try await up.upload(file: dest, name: url.lastPathComponent) { f in
                        Task { @MainActor in self.job(id) { $0.percent = min(99, Int((f * 100).rounded())) } }
                    }
                    var overwrite = false
                    var r: JSONValue = .null
                    while true {
                        do {
                            r = try await json("POST", "hosts/\(target)/receive", body: JSONBody(["attachmentId": a.id, "toDir": toDir, "overwrite": overwrite]))
                            break
                        } catch {
                            guard (error as? APIError)?.status == 409, !overwrite else { throw error }
                            guard await askOverwrite(error) else { job(id) { $0.state = "cancelled" }; return }
                            overwrite = true
                        }
                    }
                    job(id) { $0.percent = 100; $0.state = "done" }
                    let here = r["local"]?.bool == true
                    if here { await load(.local) } else { await refreshTransfers() }
                    dropJob(id, after: here ? 4 : 1.5)
                } catch {
                    job(id) { $0.state = "failed"; $0.error = errorText(error) }
                }
            }
        }
    }

    /// A file to the device: this computer's straight away; a machine's fetched first (its
    /// progress in the list), then taken once its transfer is ready.
    func download(_ s: SftpSide, _ e: SftpEntry) {
        let full = join(pane(s).path, e.name)
        if s == .local { Task { await toDevice("hosts/local/file", query: ["path": full], name: e.name) }; return }
        Task {
            do {
                let t = try await json("POST", "hosts/\(hostId)/fetch", body: ["path": full])
                if let id = t["id"]?.string { taking.insert(id) }
                await refreshTransfers()
            } catch { alert(error) }
        }
    }

    /// Downloads the file to a folder of its own, then opens the share sheet on it.
    private func toDevice(_ path: String, query: [String: String], name: String) async {
        guard let client else { return }
        let id = "device-" + UUID().uuidString
        deviceJobs = Array(([SftpTransfer(id: id, direction: "download", name: name, percent: nil, fromDevice: false, toDevice: true)] + deviceJobs).prefix(6))
        do {
            // The host's name for it, as TempCopy takes one: "." and ".." would name a folder above.
            let safe = name.replacingOccurrences(of: "/", with: "_")
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("sftp-down-" + UUID().uuidString, isDirectory: true).appendingPathComponent(safe.isEmpty || safe == "." || safe == ".." ? "file" : safe)
            try await client.download(path, query: query, to: dest) { n, all in
                guard all > 0 else { return }
                Task { @MainActor in self.job(id) { $0.percent = min(99, n * 100 / all) } }
            }
            job(id) { $0.percent = 100; $0.state = "done" }
            dropJob(id, after: 1.5)
            share = SftpShareFile(url: dest)
        } catch let e as APIError {
            job(id) { $0.state = "failed"; $0.error = e.message }
        } catch {
            job(id) { $0.state = "failed"; $0.error = APIError.network(error).message }
        }
    }

    /// The share sheet closed: its file's folder goes.
    func shareClosed() {
        if let f = share { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
        share = nil
    }
}

// MARK: - view

/// The SFTP body of a host page: this computer and the machine, one at a time.
/// `hostId` "local" is this computer alone (one side, nothing to send across).
struct HostSftpView: View {
    let hostId: String
    let hostName: String
    /// This computer's own name, for the 本機（…） title; empty shows 本機 alone.
    var localName: String = ""

    @Environment(AppState.self) private var app
    @State private var model = SftpModel()
    @State private var side: SftpSide = .remote
    @State private var openSwipe: String?
    @State private var dropOn: SftpSide?
    /// Beside the list of machines (a computer): both sides at once; a phone has one.
    @Environment(\.closeDetail) private var closeDetail
    private var both: Bool { closeDetail != nil && !model.solo }

    private var shown: SftpSide { model.solo ? .local : side }
    private static let line = Color.mode(0xFFFFFF, 0x111111, alpha: 0.06, 0.08)
    private static let folder = Color(hex: 0x5AC8FA)

    var body: some View {
        @Bindable var m = model
        VStack(spacing: 10) {
            if both {
                HStack(spacing: 10) { paneView(.local); paneView(.remote) }
            } else {
                if !model.solo { switcher }
                paneView(shown)
            }
            if !model.shownTransfers.isEmpty { transferList }
        }
        .task(id: hostId) { model.start(client: app.client, hostId: hostId, hostName: hostName) }
        .onDisappear { model.stop() }
        .onChange(of: hostName) { _, n in model.hostName = n }
        .sheet(isPresented: Binding(get: { m.share != nil }, set: { if !$0 { model.shareClosed() } })) {
            if let f = m.share { SftpShareSheet(url: f.url) { model.shareClosed() }.presentationDetents([.medium, .large]).ignoresSafeArea() }
        }
        .confirmDialog($m.confirm)
        .promptDialog($m.prompt)
    }

    // MARK: pieces

    /// 本機 / the machine (f7-segmented strong), across the view.
    private var switcher: some View {
        HStack(spacing: 0) {
            ForEach([(SftpSide.local, L.t("本機", "Local")), (SftpSide.remote, hostName)], id: \.0) { v in
                Button { withAnimation(.snappy) { side = v.0; openSwipe = nil } } label: {
                    Text(v.1).font(.system(size: 15, weight: side == v.0 ? .semibold : .regular))
                        .foregroundStyle(DP.text).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(Capsule().fill(side == v.0 ? DP.tabHighlight : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.borderless)
                .accessibilityAddTraits(side == v.0 ? .isSelected : [])
                .accessibilityIdentifier("sftp.side." + v.0.rawValue)
            }
        }
        .padding(3)
        .background(Capsule().fill(DP.card))
        .padding(.horizontal, 4)
    }

    private func paneView(_ s: SftpSide) -> some View {
        let p = model.pane(s)
        return VStack(alignment: .leading, spacing: 0) {
            header(s)
            crumbs(s, p)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if p.loading && p.entries.isEmpty {
                        ProgressView().padding(.vertical, 24).frame(maxWidth: .infinity)
                    } else {
                        if !p.error.isEmpty { note(p.error, color: DP.red) }
                        else if p.entries.isEmpty { note(L.t("這個資料夾是空的", "This folder is empty"), color: DP.grey) }
                        ForEach(p.entries) { e in row(s, e, selected: p.selected.contains(e.name)) }
                    }
                }
            }
            .refreshable { await model.load(s) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .dpCard(18)
        .overlay { if dropOn == s { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(DP.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4])).allowsHitTesting(false) } }
        .onDrop(of: dropTypes(), isTargeted: Binding(get: { dropOn == s }, set: { on in if on { dropOn = s } else if dropOn == s { dropOn = nil } })) { dropped(s, folder: nil, $0) }
    }

    private func header(_ s: SftpSide) -> some View {
        let title = s == .local ? (localName.isEmpty ? L.t("本機", "Local") : SftpText.fmt("本機（{name}）", "Local ({name})", ["name": localName])) : hostName
        return HStack(spacing: 8) {
            F7(s == .local ? "device_laptop" : "desktopcomputer", size: 19)
            Text(title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            HStack(spacing: 14) {
                UploadMenu(picked: { urls in upload(s, urls) }) { F7("arrow_up_doc", size: 19).foregroundStyle(DP.text).frame(minWidth: 28, minHeight: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel(L.t("從這台裝置上傳", "Upload from this device"))
                tool("folder_badge_plus", L.t("新增資料夾", "New folder")) { model.mkdir(s) }
                tool("arrow_clockwise", L.t("重新整理", "Refresh")) { Task { await model.load(s) } }
            }
        }
        .font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
    }

    /// Picked or dropped files (temporary copies): fromDevice takes its own.
    private func upload(_ s: SftpSide, _ urls: [URL], folder: String? = nil) {
        model.fromDevice(s, urls: urls, toDir: folder.map { model.join(model.pane(s).path, $0) })
        TempCopy.remove(urls)
    }

    /// Rows dragged from the other side, or files from the device, onto a side or a folder in it.
    private static let rowType = "dev.ccagent.sftp-row"
    private func dropped(_ s: SftpSide, folder: String?, _ providers: [NSItemProvider]) -> Bool {
        if let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(Self.rowType) }) {
            p.loadDataRepresentation(forTypeIdentifier: Self.rowType) { d, _ in
                guard let d, let raw = String(data: d, encoding: .utf8), let from = SftpSide(rawValue: raw) else { return }
                Task { @MainActor in
                    guard from != s else { return }
                    let sel = model.pane(from).selected
                    model.send(from: from, names: model.pane(from).entries.map(\.name).filter { sel.contains($0) }, toDir: folder.map { model.join(model.pane(s).path, $0) })
                }
            }
            return true
        }
        nonisolated(unsafe) let items = providers
        Task { let urls = await DroppedFiles.load(items); if !urls.isEmpty { upload(s, urls, folder: folder) } }
        return true
    }
    private func dropTypes() -> [UTType] { [.item, UTType(Self.rowType) ?? UTType(exportedAs: Self.rowType)] }

    private func tool(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { F7(icon, size: 19).foregroundStyle(DP.text).frame(minWidth: 28, minHeight: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }

    private func crumbs(_ s: SftpSide, _ p: SftpPane) -> some View {
        HStack(spacing: 2) {
            stepButton("chevron_left", L.t("上一頁", "Back"), on: !p.back.isEmpty) { model.step(s, -1) }
            stepButton("chevron_right", L.t("下一頁", "Forward"), on: !p.forward.isEmpty) { model.step(s, 1) }
            stepButton("arrow_up", L.t("上一層", "Up"), on: p.parent != nil) { model.up(s) }
            Text(p.display.isEmpty ? "…" : p.display).lineLimit(1).truncationMode(.tail)
                .padding(.leading, 6)
                .accessibilityLabel(p.path)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13)).foregroundStyle(DP.rowText)
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func stepButton(_ icon: String, _ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { F7(icon, size: 16).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(!on).opacity(on ? 1 : 0.3).accessibilityLabel(label)
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(color).multilineTextAlignment(.center)
            .padding(.horizontal, 14).padding(.vertical, 24).frame(maxWidth: .infinity)
    }

    private func row(_ s: SftpSide, _ e: SftpEntry, selected: Bool) -> some View {
        let key = s.rawValue + "/" + e.name
        let face = HStack(spacing: 8) {
            Button { model.toggle(s, e) } label: {
                F7(selected ? "checkmark_circle_fill" : "circle", size: 22)
                    .foregroundStyle(selected ? DP.green : DP.text2)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.t("選取", "Select") + " " + e.name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            F7(e.dir ? "folder_fill" : e.link ? "link" : "doc", size: 17)
                .foregroundStyle(e.dir ? Self.folder : DP.grey)
            Text(e.name).font(.system(size: 14)).foregroundStyle(DP.text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text((e.dir ? "" : SftpText.size(e.size) + " · ") + SftpText.when(e.modified))
                .font(.system(size: 12)).foregroundStyle(DP.grey).lineLimit(1).fixedSize()
        }
        .padding(.leading, 10).padding(.trailing, 14).padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(selected ? DP.selected : Color.clear)
        .overlay(alignment: .top) { Self.line.frame(height: 1) }
        .contentShape(Rectangle())

        return SwipeRow(id: key, open: $openSwipe, buttons: swipeButtons(s, e)) {
            face
                .onTapGesture {
                    if app.glassMenu != nil { return }
                    if openSwipe != nil { withAnimation(.snappy) { openSwipe = nil }; return }
                    model.tapped(s, e)
                }
        }
        .modifier(SftpRowDrag(on: both, start: {
            if !model.pane(s).selected.contains(e.name) { model.edit(s) { $0.selected = [e.name] } }
            let p = NSItemProvider()
            let raw = Data(s.rawValue.utf8)
            p.registerDataRepresentation(forTypeIdentifier: Self.rowType, visibility: .ownProcess) { $0(raw, nil); return nil }
            return p
        }, folder: e.dir ? { providers in dropped(s, folder: e.name, providers) } : nil, types: dropTypes()))
        .gesture(LongPressAt { at in
            openSwipe = nil
            if !model.pane(s).selected.contains(e.name) { model.edit(s) { $0.selected = [e.name] } }
            app.glassMenu = GlassMenuState(at: at, items: menuItems(s, e))
        })
        .accessibilityActions { ForEach(menuItems(s, e)) { it in Button(it.label, action: it.action) } }
    }

    /// rowActions: the long press's, less those about the whole folder.
    private func swipeButtons(_ s: SftpSide, _ e: SftpEntry) -> [SwipeButton] {
        var b: [SwipeButton] = []
        if !model.solo { b.append(SwipeButton(icon: s == .local ? "arrow_right" : "arrow_left", color: DP.grey, label: across(s)) { act(s, e) { model.send(from: s, names: model.picked(s, e)) } }) }
        if e.dir { b.append(SwipeButton(icon: "folder", color: DP.grey, label: L.t("打開", "Open")) { model.open(s, e) }) }
        else { b.append(SwipeButton(icon: "arrow_down_doc", color: DP.grey, label: L.t("下載到這台裝置", "Download to this device")) { model.download(s, e) }) }
        b.append(SwipeButton(icon: "pencil", color: DP.grey, label: L.t("重新命名", "Rename")) { model.rename(s, e) })
        if !e.link { b.append(SwipeButton(icon: "lock", color: DP.grey, label: L.t("修改權限", "Permissions")) { model.chmod(s, e) }) }
        b.append(SwipeButton(icon: "trash", color: DP.red, label: L.t("刪除", "Delete")) { act(s, e) { model.delete(s, e) } })
        return b
    }

    /// A swiped row's action is for that row alone (HostSftp.vue swiped()).
    private func act(_ s: SftpSide, _ e: SftpEntry, _ f: () -> Void) {
        model.edit(s) { $0.selected = [e.name] }
        f()
    }

    private func across(_ s: SftpSide) -> String {
        s == .local ? SftpText.fmt("傳到 {name}", "Send to {name}", ["name": hostName]) : L.t("傳到本機", "Send to this computer")
    }

    /// menuItems for a row: for every ticked row when this one is ticked.
    private func menuItems(_ s: SftpSide, _ e: SftpEntry) -> [GlassMenuItem] {
        var m: [GlassMenuItem] = []
        if !model.solo { m.append(GlassMenuItem(icon: s == .local ? "arrow_right" : "arrow_left", label: across(s)) { model.send(from: s, names: model.picked(s, e)) }) }
        if e.dir { m.append(GlassMenuItem(icon: "folder", label: L.t("打開", "Open")) { model.open(s, e) }) }
        else { m.append(GlassMenuItem(icon: "arrow_down_doc", label: L.t("下載到這台裝置", "Download to this device")) { model.download(s, e) }) }
        m.append(GlassMenuItem(icon: "pencil", label: L.t("重新命名", "Rename")) { model.rename(s, e) })
        m.append(GlassMenuItem(icon: "trash", label: L.t("刪除", "Delete"), danger: true) { model.delete(s, e) })
        m.append(GlassMenuItem(icon: "arrow_clockwise", label: L.t("重新整理", "Refresh")) { Task { await model.load(s) } })
        m.append(GlassMenuItem(icon: "folder_badge_plus", label: L.t("新增資料夾", "New folder")) { model.mkdir(s) })
        if !e.link { m.append(GlassMenuItem(icon: "lock", label: L.t("修改權限", "Permissions")) { model.chmod(s, e) }) }
        return m
    }

    // MARK: transfers

    private var transferList: some View {
        VStack(spacing: 6) {
            ForEach(model.shownTransfers) { t in transferRow(t) }
        }
    }

    private func transferRow(_ t: SftpTransfer) -> some View {
        let what = t.fromDevice ? L.t("從這台裝置上傳", "Upload from this device")
            : t.toDevice ? L.t("下載到這台裝置", "Download to this device")
            : t.direction == "upload" ? L.t("上傳", "Upload") : L.t("下載", "Download")
        let name = t.name.isEmpty ? SftpText.fmt("{n} 個項目", "{n} items", ["n": String(t.count)]) : t.name
        let state: String = switch t.state {
        case "running": t.percent.map { "\($0)%" } ?? ""
        case "done": L.t("完成", "Done")
        case "cancelled": L.t("已取消", "Cancelled")
        default: t.error.isEmpty ? L.t("失敗", "Failed") : SftpText.host(t.error)
        }
        return HStack(spacing: 10) {
            F7(t.direction == "upload" ? "arrow_up_circle" : "arrow_down_circle", size: 18).foregroundStyle(DP.text)
            Text(what + " " + name).foregroundStyle(DP.text).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 150, alignment: .leading)
            if t.state == "running" {
                if let pc = t.percent {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(DP.ringSoft)
                            Capsule().fill(DP.text).frame(width: g.size.width * CGFloat(min(100, max(0, pc))) / 100)
                        }
                    }
                    .frame(height: 6)
                    .animation(.easeOut(duration: 0.3), value: pc)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
            } else {
                Spacer(minLength: 0)
            }
            if !state.isEmpty {
                Text(state).foregroundStyle(t.state == "failed" ? DP.red : DP.grey).lineLimit(1).truncationMode(.tail)
            }
            if t.state == "running" && !t.device {
                Button { model.cancel(t) } label: { F7("xmark_circle", size: 18).foregroundStyle(DP.text) }
                    .buttonStyle(.plain).accessibilityLabel(L.t("取消", "Cancel"))
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 14).padding(.vertical, 9)
        .dpCard(14)
        .accessibilityElement(children: .combine)
    }
}

/// The system share sheet on one file (save to Files, AirDrop, open in another app).
private struct SftpShareSheet: UIViewControllerRepresentable {
    let url: URL
    var finished: () -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in finished() }
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// A row dragged to the other side with a pointer (a finger's long press is the menu), and a
/// folder that takes what is dropped on it.
private struct SftpRowDrag: ViewModifier {
    let on: Bool
    let start: () -> NSItemProvider
    let folder: (([NSItemProvider]) -> Bool)?
    let types: [UTType]
    @State private var over = false

    func body(content: Content) -> some View {
        let dragged = Group {
            if on && ProcessInfo.processInfo.isiOSAppOnMac { content.onDrag(start) } else { content }
        }
        if let folder {
            dragged.background(over ? DP.accent.opacity(0.18) : .clear).onDrop(of: types, isTargeted: $over, perform: folder)
        } else { dragged }
    }
}
