import SwiftUI
import UIKit

/// A file to preview (AttachmentPreview.vue `file`): a message's, or a draft still on the device.
struct PreviewFile: Identifiable, Equatable {
    var id: String
    var name: String
    var size: Int
    var conversationId = ""
    /// A file chosen but not sent yet, previewed from the device itself.
    var local: URL? = nil
    /// The other files of the same bubble, to step through.
    var group: [PreviewFile] = []

    init(id: String, name: String, size: Int, conversationId: String = "", local: URL? = nil) {
        self.id = id; self.name = name; self.size = size; self.conversationId = conversationId; self.local = local
    }
    init(_ f: Attachment, agentId: String) {
        self.init(id: f.id, name: f.name ?? f.id, size: f.size ?? 0, conversationId: f.conversationId ?? agentId)
    }

    enum Kind { case image, text, audio, video, other }
    private static let images = Set("png jpg jpeg gif webp avif bmp svg heic heif".split(separator: " ").map(String.init))
    private static let audios = Set("mp3 m4a aac wav ogg oga opus flac".split(separator: " ").map(String.init))
    private static let videos = Set("mp4 m4v mov webm ogv".split(separator: " ").map(String.init))
    private static let texts = Set("md markdown txt text log csv tsv json jsonl yaml yml diff patch toml ini conf cfg xml htm html css scss js mjs cjs jsx ts tsx vue py rb go rs java kt swift c h cpp hpp cs php sh zsh bash sql env gitignore dockerfile".split(separator: " ").map(String.init))
    /// What follows the last point of the name (".env" and ".gitignore" too).
    var ext: String { name.contains(".") ? (name.split(separator: ".", omittingEmptySubsequences: false).last.map { $0.lowercased() } ?? "") : "" }
    var kind: Kind {
        let e = ext
        return Self.images.contains(e) ? .image : Self.texts.contains(e) ? .text : Self.audios.contains(e) ? .audio : Self.videos.contains(e) ? .video : .other
    }
    var isMarkdown: Bool { ext == "md" || ext == "markdown" }
    var isDiff: Bool { ext == "diff" || ext == "patch" }
    /// Shown as the page it is, up to what the server shows as one.
    var isHTML: Bool { local == nil && (ext == "html" || ext == "htm") && size <= 8 * 1024 * 1024 }
    /// A large video plays as it arrives.
    var streams: Bool { kind == .video && local == nil && size > 200 * 1024 * 1024 }

    var siblings: [PreviewFile] { group.filter { $0.kind != .other } }
    var sizeText: String { size < 1024 ? "\(size) B" : String(format: "%.1f KB", Double(size) / 1024) }
    var path: String { "conversations/\(conversationId)/attachments/\(id)" }

    /// Where files read from the server are kept: Caches/attachments/<id>/<name>. One server
    /// and one account at a time, so it is emptied on sign-out and on a change of server.
    static var cacheRoot: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("attachments", isDirectory: true) }
    static func clearCache() { try? FileManager.default.removeItem(at: cacheRoot) }
    var cached: URL {
        func safe(_ s: String) -> String {
            let t = s.replacingOccurrences(of: "/", with: "_")
            return t.isEmpty || t == "." || t == ".." ? "file" : t
        }
        return Self.cacheRoot.appendingPathComponent(safe(id), isDirectory: true).appendingPathComponent(safe(name))
    }
    var onDevice: URL? { local ?? (FileManager.default.fileExists(atPath: cached.path) ? cached : nil) }

    static func == (a: PreviewFile, b: PreviewFile) -> Bool { a.id == b.id && a.conversationId == b.conversationId }

    var isHeic: Bool { ext == "heic" || ext == "heif" }
    /// What to draw: a HEIC as the server's JPEG, else the file itself (AttachmentPreview.vue).
    @MainActor func fetchToShow(_ app: AppState, progress: @escaping @MainActor (Int, Int) -> Void) async throws -> URL {
        if isHeic, onDevice == nil {
            let made = cached.deletingLastPathComponent().appendingPathComponent("picture/view.jpg")
            if FileManager.default.fileExists(atPath: made.path) { return made }
            do { try await app.client.download(path + "/picture", to: made); return made } catch { try Task.checkCancellation() }
        }
        return try await fetch(app, progress: progress)
    }

    /// The file on the device, fetched when it is not.
    @MainActor func fetch(_ app: AppState, progress: @escaping @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> URL {
        if let onDevice { return onDevice }
        try await app.client.download(path, to: cached, size: size) { got, total in Task { @MainActor in progress(got, total) } }
        return cached
    }
}

extension View {
    /// Opens `file` over whatever is on screen while it is set: the viewer, or for a file with
    /// nothing to show a small dialog with the name and a download.
    func attachmentPreview(_ file: Binding<PreviewFile?>) -> some View { modifier(PreviewPresenter(file: file)) }
}

private struct PreviewPresenter: ViewModifier {
    @Binding var file: PreviewFile?
    @Environment(AppState.self) private var app
    /// The dialog's file stays while its alert goes away.
    @State private var other: PreviewFile?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: Binding(get: { (file?.kind ?? .other) != .other }, set: { if !$0 { file = nil } })) {
                if let file { AttachmentViewer(file: file) { still { self.file = nil } }.environment(app).interactiveDismissDisabled() }
            }
            // The viewer appears and goes at once, as the web page's does.
            .transaction(value: file) { $0.disablesAnimations = true }
            .onChange(of: file) { _, f in if let f, f.kind == .other { other = f } }
            .alert(other?.name ?? "", isPresented: Binding(get: { file?.kind == .other }, set: { if !$0 { file = nil } }), presenting: other) { f in
                if f.local == nil { Button(L.t("下載檔案", "Download file")) { FileSaver.save(f, app) } }
                Button(L.t("關閉", "Close"), role: .cancel) {}
            } message: { Text($0.sizeText) }
    }
    private func still(_ change: () -> Void) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t, change)
    }
}

/// saveWithProgress.js: the file is fetched, a dialog saying how far it got, then the share
/// sheet (save to Files, AirDrop, open in another app).
@MainActor enum FileSaver {
    private static var busy = Set<String>()

    static func save(_ file: PreviewFile, _ app: AppState) {
        if let u = file.onDevice { presentShareSheet(u); return }
        guard busy.insert(file.id).inserted else { return }
        let a = UIAlertController(title: file.name, message: downloadText(0, file.size), preferredStyle: .alert)
        let bar = UIProgressView(progressViewStyle: .default)
        bar.translatesAutoresizingMaskIntoConstraints = false
        a.view.addSubview(bar)
        NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo: a.view.leadingAnchor, constant: 24), bar.trailingAnchor.constraint(equalTo: a.view.trailingAnchor, constant: -24), bar.bottomAnchor.constraint(equalTo: a.view.bottomAnchor, constant: -14)])
        topController()?.present(a, animated: true)
        Task {
            defer { busy.remove(file.id) }
            do {
                let u = try await file.fetch(app) { got, total in
                    a.message = downloadText(got, total)
                    bar.progress = total > 0 ? Float(got) / Float(total) : 0
                }
                await close(a); presentShareSheet(u)
            } catch {
                await close(a)
                let e = UIAlertController(title: file.name, message: (error as? APIError)?.message ?? error.localizedDescription, preferredStyle: .alert)
                e.addAction(UIAlertAction(title: L.t("好", "OK"), style: .cancel))
                topController()?.present(e, animated: true)
            }
        }
    }
    private static func close(_ a: UIAlertController) async {
        guard a.presentingViewController != nil else { return }
        await withCheckedContinuation { c in a.dismiss(animated: true) { c.resume() } }
    }
}

@MainActor func topController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController
    while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
    return top
}

/// The system share sheet for a file, over whatever is on top, as Safari does for the PWA's
/// download.
@MainActor func presentShareSheet(_ url: URL) {
    guard let top = topController() else { return }
    let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    sheet.popoverPresentationController?.sourceView = top.view
    sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
    top.present(sheet, animated: true)
}
