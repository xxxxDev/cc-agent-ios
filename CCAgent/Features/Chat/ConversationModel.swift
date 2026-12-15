import Foundation
import Observation

/// Messages on their way or not sent, per chat, while the app runs; emptied with the drafts.
@MainActor @Observable final class PendingSends {
    static let shared = PendingSends()
    var byId: [String: [ConversationModel.PendingSend]] = [:]
}

/// One agent's chat: the message window, sending, cards and long operations.
@MainActor @Observable
final class ConversationModel {
    let id: String
    var detail: AgentDetail?
    /// `version` counts its changes: what is made from them is made again only then.
    var messages: [Message] = [] { didSet { version &+= 1 } }
    @ObservationIgnored private(set) var version = 0
    var hasOlder = false
    var hasNewer = false
    var loadingOlder = false
    private(set) var loadingNewer = false
    /// The page showing: only then does a read mark what came as read.
    var onScreen = true
    var error: String?
    /// What went wrong with something just asked for (start, interrupt, a permission…): said in
    /// a dialog. A failed read is not: the next one follows by itself.
    var problem: String?
    var notice: String?
    /// A long operation in flight (start, restart, compact, rotate), with its label.
    var operation: String?
    /// The generation it began at: past it, the new session is on its way (agentActivity.js).
    private(set) var operationGeneration: Int?
    /// Kept outside the page: one that failed is still there on coming back (its words are nowhere else).
    var pending: [PendingSend] {
        get { PendingSends.shared.byId[id] ?? [] }
        set { PendingSends.shared.byId[id] = newValue.isEmpty ? nil : newValue }
    }
    var commands = SlashCommands()
    private var loadingCommands: Task<Void, Never>?
    var scrollTarget: String?
    private var opened = false

    struct PendingSend: Identifiable, Equatable {
        let id = UUID().uuidString
        let requestId: String
        let text: String
        let attachments: [UploadedFile]
        let replyTo: String?
        let mentions: [String]
        var failed: String?
    }

    init(id: String) { self.id = id }

    var agent: Agent? { detail?.agent }

    // MARK: loading

    func load(_ app: AppState, limit: Int = 30) async {
        var q: [String: String?] = ["limit": String(limit), "viewing": onScreen ? "1" : nil]
        if !opened { q["open"] = "1" }
        do {
            let d: AgentDetail = try await app.client.get("conversations/\(id)", query: q)
            opened = true
            apply(d, mergeNewest: true)
            error = nil
        } catch let e as APIError where e.isSignedOut { app.sessionEnded() }
        catch let e as APIError where e.code == "CATCHING" { notice = L.t("正在讀取對話紀錄…", "Reading the transcript…") }
        catch { self.error = msg(error) }
    }

    func jump(_ app: AppState, to messageId: String) async {
        // Already here: only scrolled to, so what is loaded stays (agent-chat.js showMessage).
        if messages.contains(where: { $0.id == messageId }) { scrollTarget = messageId; return }
        do {
            let d: AgentDetail = try await app.client.get("conversations/\(id)", query: ["limit": "30", "around": messageId, "viewing": "1"])
            detail = d
            messages = d.messages
            hasOlder = d.hasOlder
            hasNewer = d.hasNewer
            scrollTarget = messageId
        } catch { self.error = msg(error) }
    }

    /// Back to the newest, whatever was loaded (agent-chat.js toLatest).
    func toLatest(_ app: AppState) async {
        guard hasNewer else { await load(app); return }
        do {
            let d: AgentDetail = try await app.client.get("conversations/\(id)", query: ["limit": "30", "open": "1", "viewing": "1"])
            hasNewer = false
            messages = []
            apply(d, mergeNewest: false)
        } catch { fail(error) }
    }

    /// A window of this many at most: every message held costs a little at each change, so the far
    /// end of what is being read is let go of and comes again when it is scrolled to.
    static let held = 90
    /// A page is put in a few at a time: thirty long ones at once hold the finger up.
    private static let step = 3
    /// Newer messages have just been put at the end: what is read does not move.
    var growing: Bool { grown > 0 }
    private var grown = 0
    /// When a page was last put in: the list moves what is read for a moment after that.
    @ObservationIgnored private var put = Date.distantPast
    /// Where a message is in the window, with the window's height; without a list nothing is asked.
    @ObservationIgnored var place: ((String) -> (frame: CGRect, window: CGFloat)?)?

    /// One page at a time, at either end: what is put in joins what is there.
    private var busy: Bool { loadingOlder || loadingNewer }

    func loadOlder(_ app: AppState) async {
        guard hasOlder, !busy, let first = messages.first else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let d: AgentDetail = try await app.client.get("conversations/\(id)", query: ["limit": "30", "before": first.id])
            let known = Set(messages.map(\.id))
            var page = d.messages.filter { !known.contains($0.id) }, head = first.id
            while !page.isEmpty {
                // Another window meanwhile (a jump, back to the latest).
                guard messages.first?.id == head else { return }
                messages.insert(contentsOf: page.suffix(Self.step), at: 0)
                page.removeLast(min(Self.step, page.count))
                head = messages[0].id
                put = Date()
                // The first wait is over once these are laid out, the second lets the finger in between.
                for _ in 0..<3 where !page.isEmpty { try? await Task.sleep(for: .milliseconds(12)) }
            }
            guard messages.first?.id == head else { return }
            hasOlder = d.hasOlder
            settle()
        } catch { self.error = msg(error) }
    }

    /// Back at the bottom the pages read further up are let go of.
    func trim() {
        guard messages.count > Self.held, !hasNewer, !busy, scrollTarget == nil else { return }
        messages.removeFirst(messages.count - 60)
        hasOlder = true
    }

    /// Not more than `held`: the end further from what is read goes, if it is a screen away at least.
    func letGo() {
        let over = messages.count - Self.held
        guard over > 0, !busy, scrollTarget == nil, Date().timeIntervalSince(put) > 0.55 else { return }
        guard let place, let top = place(messages[over - 1].id), let end = place(messages[Self.held].id) else { return }
        let far = max(top.window, 800), above = -top.frame.maxY, below = end.frame.minY - end.window
        if below >= above, below > far {
            messages.removeLast(over)
            hasNewer = true
        } else if above > far {
            messages.removeFirst(over)
            hasOlder = true
        }
    }

    /// Once the list stands still; a later scroll asks again.
    private func settle() {
        Task { try? await Task.sleep(for: .milliseconds(600)); letGo() }
    }

    func loadNewer(_ app: AppState) async {
        guard hasNewer, !busy, let last = messages.last else { return }
        loadingNewer = true
        defer { loadingNewer = false }
        do {
            let d: AgentDetail = try await app.client.get("conversations/\(id)", query: ["limit": "30", "after": last.id])
            guard hasNewer, messages.last?.id == last.id else { return }
            let known = Set(messages.map(\.id))
            var page = d.messages.filter { !known.contains($0.id) }, end = last.id
            grown += 1
            defer { Task { try? await Task.sleep(for: .milliseconds(600)); grown -= 1 } }
            while !page.isEmpty {
                guard hasNewer, messages.last?.id == end else { return }
                messages += page.prefix(Self.step)
                page.removeFirst(min(Self.step, page.count))
                end = messages[messages.count - 1].id
                put = Date()
                for _ in 0..<3 where !page.isEmpty { try? await Task.sleep(for: .milliseconds(12)) }
            }
            guard messages.last?.id == end else { return }
            hasNewer = d.hasNewer
            settle()
        } catch { self.error = msg(error) }
    }

    /// Keep older pages the reader already loaded; replace the newest window.
    func apply(_ d: AgentDetail, mergeNewest: Bool) {
        detail = d
        let sent = Set(d.messages.compactMap(\.requestId))
        if pending.contains(where: { sent.contains($0.requestId) }) { pending.removeAll { sent.contains($0.requestId) } }
        if hasNewer && mergeNewest { return } // reading an old window: leave it
        if let firstNew = d.messages.first, let at = messages.firstIndex(where: { $0.id == firstNew.id }) {
            // Read again and the same: nothing is drawn again.
            if !messages[at...].elementsEqual(d.messages) { messages.replaceSubrange(at..., with: d.messages) }
        } else if messages.isEmpty || !d.hasOlder {
            messages = d.messages
            hasOlder = d.hasOlder
        } else {
            // The new window does not reach what we hold: start again from it.
            messages = d.messages
            hasOlder = d.hasOlder
        }
    }

    func applyAgentReply(_ app: AppState, _ v: JSONValue) {
        if let data = try? JSONEncoder().encode(v), let d = try? JSONDecoder().decode(AgentDetail.self, from: data) {
            apply(d, mergeNewest: true)
        }
    }

    // MARK: sending

    func send(_ app: AppState, text: String, attachments: [UploadedFile], replyTo: String?, mentions: [String]) async {
        let p = PendingSend(requestId: UUID().uuidString.lowercased(), text: text, attachments: attachments, replyTo: replyTo, mentions: mentions)
        pending.append(p)
        await deliver(app, p)
    }

    func retry(_ app: AppState, _ p: PendingSend) async {
        guard let i = pending.firstIndex(of: p) else { return }
        pending[i].failed = nil
        await deliver(app, pending[i])
    }

    func discard(_ p: PendingSend) { pending.removeAll { $0.id == p.id } }

    private func deliver(_ app: AppState, _ p: PendingSend) async {
        var body: [String: Any] = ["text": p.text, "requestId": p.requestId]
        if !p.attachments.isEmpty { body["attachmentIds"] = p.attachments.map(\.id) }
        if let r = p.replyTo { body["replyTo"] = r }
        if !p.mentions.isEmpty { body["mentions"] = p.mentions }
        do {
            _ = try await app.client.call("POST", "conversations/\(id)/messages", json: JSONBody(body))
            await toLatest(app)
        } catch {
            if let i = pending.firstIndex(where: { $0.id == p.id }) { pending[i].failed = msg(error) }
        }
    }

    // MARK: actions

    /// A short action whose reply is the full view.
    func action(_ app: AppState, _ name: String, _ body: JSONBody = [:]) async {
        do {
            let v = try await app.client.call("POST", "conversations/\(id)/\(name)", json: body)
            applyAgentReply(app, v)
            if let w = v["warning"]?.string { notice = w }
        } catch { fail(error) }
    }

    func interrupt(_ app: AppState) async { await action(app, "interrupt") }

    /// Start, restart, compact or hand over, then wait until ready (agentOperation.js settleOperation).
    func operate(_ app: AppState, _ kind: String, body: JSONBody = [:]) async {
        guard operation == nil else { return }
        operation = kind
        operationGeneration = agent?.generation
        defer { operation = nil; operationGeneration = nil }
        let until = Date().addingTimeInterval(120)
        do {
            var v = try await app.client.call("POST", "conversations/\(id)/\(kind)", json: body)
            while true {
                applyAgentReply(app, v)
                let a = detail?.agent
                if let ph = a?.phase, ["error", "stopped", "awaiting-workspace", "awaiting-confirmation"].contains(ph) {
                    throw APIError(status: 0, message: (a?.lastError?.isEmpty == false ? a!.lastError! : L.t("Agent 尚未就緒，請稍後重新確認。", "The agent is not ready. Please try again shortly.")), code: nil, retryAfter: nil, body: nil)
                }
                if a?.phase == "ready", a?.connected == true, a?.pendingRotation != true, a?.compacting != true {
                    if let e = a?.lastError, !e.isEmpty { notice = e }
                    break
                }
                if Date() > until { throw APIError(status: 0, message: L.t("操作等待逾時，請查看此 Agent 狀態後再操作。", "Operation wait timed out. Check this agent before trying again."), code: nil, retryAfter: nil, body: nil) }
                try await Task.sleep(for: .milliseconds(700))
                v = try await app.client.get("conversations/\(id)", query: ["limit": "30"], as: JSONValue.self, timeout: 15)
            }
            await load(app)
        } catch { fail(error) }
    }

    /// Asked for and answered at once: the counts come with the answer, whatever the agent is
    /// doing (agent-chat.js importHistory).
    func importHistory(_ app: AppState) async {
        do {
            let v = try await app.client.call("POST", "conversations/\(id)/import-history")
            applyAgentReply(app, v)
            let added = v["imported"]?["added"]?.int ?? 0, removed = v["imported"]?["removed"]?.int ?? 0
            let parts = [added > 0 ? L.t("已補上 session 裡的對話", "Earlier turns added") + "（\(added)）" : nil, removed > 0 ? L.t("已移除不是對話的內容", "Start-up notes removed") + "（\(removed)）" : nil].compactMap { $0 }
            app.say(parts.isEmpty ? L.t("沒有可補的對話", "Nothing to add") : parts.joined(separator: "，"))
            await load(app)
        } catch { fail(error) }
    }

    func stop(_ app: AppState) async { await action(app, "stop"); await load(app) }

    func answerPermission(_ app: AppState, _ p: PermissionRequest, allow: Bool) async {
        await action(app, "permission", ["request_id": p.request_id ?? "", "generation": p.generation ?? 0, "behavior": allow ? "allow" : "deny"])
    }

    func chooseTerminal(_ app: AppState, key: String, index: Int?) async {
        if let index { await action(app, "terminal-choice", ["key": key, "index": index]) }
        else { await action(app, "terminal-choice", ["key": key, "cancel": true]) }
    }

    func peerDraft(_ app: AppState, messageId: String, send: Bool) async {
        do { _ = try await app.client.call("POST", "conversations/\(id)/peer-draft/\(messageId)", json: ["send": send]); await load(app) }
        catch { fail(error) }
    }

    /// nil when it did not run; else whether it opens a card in the chat (/login) rather than the terminal.
    func runCommand(_ app: AppState, _ command: String) async -> Bool? {
        do {
            let v = try await app.client.call("POST", "conversations/\(id)/command", json: ["command": command])
            applyAgentReply(app, v)
            await toLatest(app)
            let card = v["command"]?["card"]
            return card.map { $0.bool ?? !$0.isNull } ?? false
        } catch { fail(error); return nil }
    }

    func loadCommands(_ app: AppState) async {
        if commands.fresh { return }
        if let t = loadingCommands { await t.value; return }
        let t = Task {
            if let r: CommandsReply = try? await app.client.get("conversations/\(id)/commands") { commands = SlashCommands(items: r.all, lists: r.lists, at: Date()) }
        }
        loadingCommands = t
        await t.value
        loadingCommands = nil
    }

    func checklist(_ app: AppState, _ body: JSONBody) async { await action(app, "checklist", body) }
    func fail(_ e: Error) {
        if (e as? APIError)?.isSignedOut == true || e is CancellationError { return }
        error = msg(e); problem = msg(e)
    }

    func sendDiagnostics(_ app: AppState, text: String) async -> Bool {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        do {
            _ = try await app.client.call("POST", "diagnostic-reports", json: ["conversationId": id, "text": text, "build": "ios-" + build])
            notice = L.t("已送出診斷報告", "Diagnostic report sent")
            return true
        } catch { self.error = msg(error); return false }
    }

    func msg(_ e: Error) -> String { (e as? APIError)?.message ?? e.localizedDescription }
}
