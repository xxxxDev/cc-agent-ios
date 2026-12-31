import Foundation

// The shapes the server's replies take. Every optional field is @Lenient: a
// missing, null or unexpected value becomes nil, so a server change to one field never
// fails a whole reply.

struct Checklist: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var title: String?
    @Lenient var items: [ChecklistItem]?
    @Lenient var updatedAt: String?
}

struct ChecklistItem: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var text: String?
    @Lenient var status: String?
    @Lenient var note: String?
    @Lenient var by: String?
    @Lenient var updatedAt: String?
}

struct PermissionRequest: Codable, Sendable, Hashable {
    @Lenient var request_id: String?
    @Lenient var generation: Int?
    @Lenient var tool_name: String?
    @Lenient var description: String?
    @Lenient var input_preview: String?
    @Lenient var expiresAt: Double?
}

struct TerminalPrompt: Codable, Sendable, Hashable {
    struct Option: Codable, Sendable, Hashable { @Lenient var label: String?; @Lenient var detail: String? }
    @Lenient var key: String?
    @Lenient var title: String?
    @Lenient var body: String?
    @Lenient var options: [Option]?
    @Lenient var selected: Int?
    @Lenient var hint: String?
}

/// An agent as the list and the conversation header see it (agentStore.js publicView).
struct Agent: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var title: String?
    @Lenient var description: String?
    @Lenient var preview: String?
    @Lenient var activeAt: String?
    @Lenient var createdAt: String?
    @Lenient var model: String?
    @Lenient var effort: String?
    @Lenient var provider: String?
    @Lenient var source: String?
    @Lenient var mode: String?
    @Lenient var phase: String?
    @Lenient var connected: Bool?
    @Lenient var catching: Bool?
    @Lenient var background: Int?
    @Lenient var compacting: Bool?
    @Lenient var compactPercent: Double?
    @Lenient var pendingRotation: Bool?
    @Lenient var unread: Int?
    @Lenient var avatar: String?
    @Lenient var listGroup: String?
    @Lenient var lastError: String?
    @Lenient var dormant: Bool?
    @Lenient var checklists: [Checklist]?
    @Lenient var permissions: [PermissionRequest]?
    @Lenient var terminalPrompt: TerminalPrompt?
    @Lenient var access: JSONValue?
    @Lenient var peerLink: JSONValue?
    @Lenient var threshold: Double?
    @Lenient var thresholdOwn: Bool?
    @Lenient var wrapUp: Bool?
    @Lenient var outsideChat: Bool?
    @Lenient var profileVersion: Int?
    @Lenient var sessionModel: String?
    @Lenient var sessionEffort: String?
    @Lenient var generation: Int?
    @Lenient var compactCount: Int?

    var name: String { (title?.isEmpty == false ? title : nil) ?? L.t("未命名", "Untitled") }
    var state: AgentState { AgentState(self) }
    var isStopped: Bool { phase == "stopped" || phase == "error" }
}

/// The state light, in the PWA's order (agentActivity.js, ChatListPage.vue:104-105).
enum AgentState: Sendable, Equatable {
    case rotating, compacting, starting, thinking, background, online, offline, stopped, error, waiting

    init(_ a: Agent) {
        let phase = a.phase ?? ""
        if phase == "error" { self = .error; return }
        if phase == "stopped" { self = .stopped; return }
        if a.pendingRotation == true || phase == "handing-off" { self = .rotating; return }
        if a.compacting == true { self = .compacting; return }
        if phase == "starting" || (phase == "ready" && a.connected != true) { self = .starting; return }
        if phase == "awaiting-workspace" || phase == "awaiting-confirmation" { self = .waiting; return }
        if a.connected == true {
            if phase == "busy" { self = .thinking; return }
            if (a.background ?? 0) > 0 { self = .background; return }
            self = .online; return
        }
        self = .offline
    }

    var label: String {
        switch self {
        case .rotating: return L.t("換新對話中", "Handing off")
        case .compacting: return L.t("壓縮中", "Compacting")
        case .starting: return L.t("啟動中", "Starting")
        case .thinking: return L.t("思考中", "Thinking")
        case .background: return L.t("背景工作中", "Working in background")
        case .online: return L.t("在線", "Online")
        case .offline: return L.t("離線", "Offline")
        case .stopped: return L.t("已暫停", "Paused")
        case .error: return L.t("錯誤", "Error")
        case .waiting: return L.t("等待確認", "Needs confirmation")
        }
    }

    var spinning: Bool { [.rotating, .compacting, .starting, .thinking, .background].contains(self) }
}

struct Attachment: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var name: String?
    @Lenient var size: Int?
    @Lenient var removed: Bool?
    @Lenient var conversationId: String?

    var ext: String { ((name ?? "") as NSString).pathExtension.lowercased() }
    var isImage: Bool { ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "avif", "svg"].contains(ext) }
    var isVideo: Bool { ["mp4", "m4v", "mov", "webm"].contains(ext) }
    /// Drawn from the JPEG the server makes of it (/picture), else from the file itself (pictureFiles.js).
    var isHeic: Bool { ext == "heic" || ext == "heif" }
    /// What a message shows above its files (pictureFiles.js PICTURE).
    var isPicture: Bool { ["png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "svg", "heic", "heif"].contains(ext) }
}

struct Mention: Codable, Sendable, Hashable { @Lenient var id: String?; @Lenient var title: String?; @Lenient var group: Bool? }

struct Message: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var role: String?
    @Lenient var text: String?
    @Lenient var at: String?
    @Lenient var generation: Int?
    @Lenient var requestId: String?
    @Lenient var delivery: String?
    @Lenient var notice: String?
    @Lenient var attachments: [Attachment]?
    @Lenient var replyTo: String?
    @Lenient var replyPreview: String?
    @Lenient var mentions: [Mention]?
    @Lenient var via: String?
    @Lenient var footnote: String?
    @Lenient var final: Bool?
    @Lenient var failed: Bool?
    @Lenient var login: String?
    /// A login card's: the messages that did not finish and can be sent again.
    @Lenient var retryOf: [String]?
    @Lenient var compact: JSONValue?
    @Lenient var external: JSONValue?
    @Lenient var peer: JSONValue?
    @Lenient var agentMessage: JSONValue?
    @Lenient var schedule: JSONValue?
    @Lenient var group: JSONValue?
    @Lenient var outbound: JSONValue?
    @Lenient var peerOut: JSONValue?
    @Lenient var relay: JSONValue?
    @Lenient var turn: JSONValue?
    @Lenient var reports: JSONValue?
    @Lenient var more: Int?
    @Lenient var limitResume: Bool?
    @Lenient var apiError: String?
    @Lenient var wrapUp: Bool?
    /// CC Agent's reminder that sent messages are still unanswered (message ids).
    @Lenient var relayWait: JSONValue?
    // Group rooms
    @Lenient var agentId: String?
    @Lenient var agentTitle: String?
    @Lenient var to: String?
    @Lenient var toTitle: String?
    @Lenient var deliveries: JSONValue?
    @Lenient var targets: [String]?
    @Lenient var inReplyTo: String?
    @Lenient var answeredIn: String?
    @Lenient var speaker: JSONValue?
    @Lenient var imported: Bool?
    @Lenient var loginNotice: Bool?
    /// An agent in a group called on the owner with @owner (its @你 tag).
    @Lenient var mentionsOwner: Bool?

    var files: [Attachment] { attachments ?? [] }
    var isUser: Bool { role == "user" }
}

/// GET /conversations/:id: the list fields plus the message window and detail.
struct AgentDetail: Decodable, Sendable {
    var agent: Agent
    var messages: [Message]
    var hasOlder: Bool
    var hasNewer: Bool
    /// The server said there is nothing before these and nothing after them (agentStore.js
    /// messageWindow): this is every message of the chat. Either one not said (left out, null,
    /// not a yes or no) is not taken for it.
    var complete: Bool
    var messageTotal: Int?
    var memory: String?
    var usage: JSONValue?
    var progress: JSONValue?
    var contextUsage: JSONValue?
    var runs: JSONValue?
    var raw: JSONValue

    init(from decoder: Decoder) throws {
        agent = try Agent(from: decoder)
        let c = try decoder.container(keyedBy: K.self)
        messages = (try? c.decodeIfPresent([Message].self, forKey: .messages)) ?? []
        let older = try? c.decodeIfPresent(Bool.self, forKey: .hasOlder)
        let newer = try? c.decodeIfPresent(Bool.self, forKey: .hasNewer)
        hasOlder = older ?? false
        hasNewer = newer ?? false
        complete = older == false && newer == false
        messageTotal = try? c.decodeIfPresent(Int.self, forKey: .messageTotal)
        memory = try? c.decodeIfPresent(String.self, forKey: .memory)
        usage = try? c.decodeIfPresent(JSONValue.self, forKey: .usage)
        progress = try? c.decodeIfPresent(JSONValue.self, forKey: .progress)
        contextUsage = try? c.decodeIfPresent(JSONValue.self, forKey: .contextUsage)
        runs = try? c.decodeIfPresent(JSONValue.self, forKey: .runs)
        raw = try JSONValue(from: decoder)
    }
    enum K: String, CodingKey { case messages, hasOlder, hasNewer, messageTotal, memory, usage, progress, contextUsage, runs }
}

struct ConversationsReply: Decodable { @Lenient var conversations: [Agent]? }

struct ListGroup: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var name: String?
    @Lenient var source: String?
    init(id: String, name: String? = nil, source: String? = nil) { self.id = id; self.name = name; self.source = source }
}

struct AgentListPrefs: Codable, Sendable {
    @Lenient var uploadMaxBytes: Int?
    @Lenient var autoSort: Bool?
    @Lenient var groupsTab: Bool?
    @Lenient var adminTab: Bool?
    @Lenient var agentAvatars: Bool?
    @Lenient var groups: [ListGroup]?
    @Lenient var pins: [String]?
    @Lenient var phoneNavOrder: [String]?
    @Lenient var phoneNavCount: Int?
    @Lenient var navOrder: [String]?
    @Lenient var navHidden: [String]?
}

struct SearchHit: Codable, Sendable, Hashable, Identifiable {
    @Lenient var conversationId: String?
    @Lenient var title: String?
    @Lenient var messageId: String?
    @Lenient var role: String?
    @Lenient var at: String?
    @Lenient var snippet: String?
    @Lenient var relay: JSONValue?
    var id: String { (conversationId ?? "") + ":" + (messageId ?? "") }
}

struct SearchReply: Decodable { @Lenient var results: [SearchHit]?; @Lenient var total: Int? }

struct CommandsReply: Decodable {
    struct Item: Codable, Sendable, Hashable, Identifiable {
        let name: String
        @Lenient var description: String?
        @Lenient var hint: String?
        @Lenient var label: String?
        @Lenient var aliases: [String]?
        /// Its options, a level of {value, description} with next, then or values for more (slashMenu.js).
        @Lenient var options: JSONValue?
        var kind = "terminal"
        /// An option: what the draft becomes, and whether more comes after it.
        var fill: String?
        var then = false
        var id: String { kind + ":" + name }
        enum CodingKeys: String, CodingKey { case name, description, hint, label, aliases, options }
        var names: [String] { [name] + (aliases ?? []) }
        var hasOptions: Bool { !(options?.array ?? []).isEmpty }
    }
    @Lenient var terminal: [Item]?
    @Lenient var skills: [Item]?
    @Lenient var lists: JSONValue?
    var all: [Item] { (terminal ?? []) + (skills ?? []).map { var i = $0; i.kind = "skill"; return i } }
}

struct FileItem: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var name: String?
    @Lenient var size: Int?
    @Lenient var messageId: String?
    @Lenient var from: String?
    @Lenient var at: String?
    @Lenient var removed: Bool?
}

/// Dates come as ISO 8601 strings, with or without fractions.
enum ISO {
    nonisolated(unsafe) static let frac: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    nonisolated(unsafe) static let plain = ISO8601DateFormatter()
    static func date(_ s: String?) -> Date? { guard let s else { return nil }; return frac.date(from: s) ?? plain.date(from: s) }

    static func short(_ s: String?) -> String {
        guard let d = date(s) else { return "" }
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale(identifier: L.english ? "en_US" : "zh_TW")
        if cal.isDateInToday(d) { f.dateFormat = "HH:mm" }
        else if cal.isDate(d, equalTo: Date(), toGranularity: .year) { f.dateFormat = L.english ? "MMM d" : "M/d" }
        else { f.dateFormat = "yyyy/M/d" }
        return f.string(from: d)
    }

    /// GroupsPage.vue when(): today the 2-digit clock (下午01:04), else month/day.
    static func listTime(_ s: String?) -> String {
        guard let d = date(s) else { return "" }
        if Calendar.current.isDateInToday(d) { return bubble(s) }
        let f = DateFormatter()
        f.locale = Locale(identifier: L.english ? "en_US" : "zh_TW")
        f.dateFormat = "M/d"
        return f.string(from: d)
    }

    /// bubbleTime.js: today the time alone, then 昨天 and the time, then the date as well.
    static func bubble(_ s: String?) -> String {
        guard let d = date(s) else { return "" }
        let cal = Calendar.current
        let clock = DateFormatter()
        clock.locale = Locale(identifier: L.english ? "en_US" : "zh_TW")
        // Intl's 2-digit hour: 下午01:04, 中午12:46, 01:04 PM.
        clock.dateFormat = L.english ? "hh:mm a" : "Bhh:mm"
        // Intl writes 下午01:04 with no space; DateFormatter puts one (a narrow no-break space) after the period.
        let c = L.english ? clock.string(from: d) : clock.string(from: d).filter { !$0.isWhitespace }
        if cal.isDateInToday(d) { return c }
        if cal.isDateInYesterday(d) { return L.t("昨天", "Yesterday") + " " + c }
        let f = DateFormatter()
        f.dateFormat = cal.isDate(d, equalTo: Date(), toGranularity: .year) ? "M/d" : "yyyy/M/d"
        return f.string(from: d) + " " + c
    }

    static func full(_ s: String?) -> String {
        guard let d = date(s) else { return s ?? "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: L.english ? "en_US" : "zh_TW")
        f.dateFormat = "yyyy/M/d HH:mm"
        return f.string(from: d)
    }
}

extension Int {
    /// As the PWA writes a size (FilesPanel.vue): bytes, then KB and MB of 1024 with one decimal.
    var byteText: String {
        let n = Double(self)
        if self < 1024 { return "\(self) B" }
        if n < 1024 * 1024 { return String(format: "%.1f KB", n / 1024) }
        return String(format: "%.1f MB", n / 1024 / 1024)
    }
}
