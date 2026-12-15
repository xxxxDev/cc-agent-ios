import SwiftUI

struct Schedule: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var conversationId: String?
    @Lenient var agentTitle: String?
    @Lenient var agentPaused: Bool?
    @Lenient var agentArchived: Bool?
    @Lenient var name: String?
    @Lenient var prompt: String?
    @Lenient var reason: String?
    @Lenient var proposedBy: String?
    @Lenient var status: String?
    @Lenient var whenPaused: String?
    @Lenient var frequency: JSONValue?
    @Lenient var nextAt: String?
    @Lenient var lastRun: JSONValue?
    @Lenient var runs: [JSONValue]?
    @Lenient var failures: Int?
    @Lenient var kind: String?
    @Lenient var running: Bool?
    @Lenient var waiting: Bool?
    @Lenient var until: String?
    @Lenient var quiet: JSONValue?
    @Lenient var onResult: String?
    @Lenient var script: JSONValue?
    @Lenient var feed: JSONValue?
    @Lenient var check: JSONValue?

    var isPending: Bool { status == "pending" }
    var isOn: Bool { status == "active" }
}

struct ScheduleAgent: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var title: String?
}

struct ScheduleCheck: Codable, Sendable, Hashable, Identifiable {
    let id: String
    @Lenient var name: String?
    @Lenient var description: String?
    @Lenient var command: [String]?
    @Lenient var timeoutSeconds: Int?
}

/// schedules.js: how a schedule's frequency, times and limits read, and the frequency the
/// sheet edits.
enum Sched {
    static let weekOrder = [1, 2, 3, 4, 5, 6, 0]
    static let weekdays = [1, 2, 3, 4, 5]
    static let maxDates = 24
    static let maxDomains = 10
    private static let zhDays = ["日", "一", "二", "三", "四", "五", "六"]
    private static let enDays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    static func weekdayLabel(_ d: Int) -> String { (L.english ? enDays : zhDays)[d % 7] }
    private static func isWeekdays(_ days: [Int]) -> Bool { days.count == 5 && weekdays.allSatisfy(days.contains) }

    static func frequencyText(_ f: JSONValue?) -> String {
        guard let f else { return "" }
        let zh = !L.english
        let times = f["times"]?.array?.compactMap(\.string) ?? []
        let time = times.count > 1 ? times.joined(separator: zh ? "、" : ", ") : (f["time"]?.string ?? "")
        let days = f["days"]?.array?.compactMap(\.int) ?? []
        switch f["type"]?.string {
        case "daily": return zh ? "每天 \(time)" : "Daily \(time)"
        case "weekly" where isWeekdays(days): return zh ? "週一到週五 \(time)" : "Weekdays \(time)"
        case "weekly":
            let list = weekOrder.filter(days.contains)
            return zh ? "每週" + list.map { zhDays[$0] }.joined(separator: "、") + " \(time)" : "Every " + list.map { enDays[$0] }.joined(separator: ", ") + " \(time)"
        case "monthly": let d = f["day"]?.int ?? 1; return zh ? "每月 \(d) 日 \(time)" : "Monthly on day \(d) \(time)"
        case "interval": let h = f["hours"]?.int ?? 0; return zh ? "每 \(h) 小時" : "Every \(h) \(h == 1 ? "hour" : "hours")"
        case "dates":
            let year = Calendar.current.component(.year, from: Date())
            let list = (f["dates"]?.array?.compactMap(\.string) ?? []).map { d -> String in
                let p = d.split(separator: "-").compactMap { Int($0) }
                guard p.count == 3 else { return d }
                return (p[0] == year ? "" : "\(p[0])/") + "\(p[1])/\(p[2])"
            }
            return zh ? list.joined(separator: "、") + " \(time)" : list.joined(separator: ", ") + " at \(time)"
        default: return ""
        }
    }

    /// 9/26 09:00 in the reader's own time.
    static func shortTime(_ iso: String?) -> String {
        guard let d = ISO.date(iso) else { return "" }
        let c = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: d)
        return "\(c.month!)/\(c.day!) " + String(format: "%02d:%02d", c.hour!, c.minute!)
    }

    static func untilText(_ until: String?) -> String {
        guard let u = until, validDate(u) else { return "" }
        let p = u.split(separator: "-").compactMap { Int($0) }
        return L.t("到 \(p[1])/\(p[2])", "until \(p[1])/\(p[2])")
    }

    static func validDate(_ v: String) -> Bool { v.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil && dayFormat.date(from: v) != nil }
    static func validTime(_ v: String) -> Bool { v.range(of: #"^([01]\d|2[0-3]):[0-5]\d$"#, options: .regularExpression) != nil }
    static func timeoutFor(_ v: String) -> Int? { guard let n = Int(v.trimmingCharacters(in: .whitespaces)), (5...600).contains(n) else { return nil }; return n }

    static let dayFormat: DateFormatter = { let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()
    static let timeFormat: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"; return f }()

    /// Host names typed one per line or separated by commas; `bad` lists what is not one.
    static func parseDomains(_ text: String) -> (domains: [String], bad: [String]) {
        var seen: [String] = []
        for d in text.components(separatedBy: CharacterSet(charactersIn: " \t\n,，、;")).map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !d.isEmpty && !seen.contains(d) { seen.append(d) }
        let ok = #"^(\*\.)?([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#
        return (seen, seen.filter { $0.range(of: ok, options: .regularExpression) == nil })
    }

    static let interpreters = ["python": "Python", "node": "Node.js", "sh": "sh", "bash": "bash", "zsh": "zsh"]
    static func shortHash(_ h: String?) -> String { guard let h, !h.isEmpty else { return "" }; return String(h.prefix(12)) + "…" }

    static let kindIcons = ["script": "chevron_left_slash_chevron_right", "check": "checkmark_shield", "feed": "dot_radiowaves_left_right"]
    static func kindIcon(_ s: Schedule) -> String { kindIcons[s.kind ?? ""] ?? "bubble_left" }
    static func kindName(_ kind: String?) -> String {
        switch kind {
        case "script": return L.t("後台腳本", "Background script")
        case "check": return L.t("內建檢查", "Built-in check")
        case "feed": return L.t("RSS 訂閱", "RSS feed")
        default: return ""
        }
    }
    static func host(_ url: String?) -> String { URL(string: url ?? "")?.host ?? "" }
    static func kindLine(_ s: Schedule) -> String {
        let what = s.kind == "check" ? (s.check?["name"]?.string ?? s.check?["id"]?.string ?? "") : s.kind == "feed" ? (s.feed?["title"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? host(s.feed?["url"]?.string)) : ""
        return [kindName(s.kind), what, s.onResult == "agent" ? L.t("交給 Agent", "Hand to the agent") : L.t("推播給你", "Notify you")].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    static func quietText(_ q: JSONValue?) -> String { L.t("安靜時段", "Quiet hours") + " " + (q?["from"]?.string ?? "") + "–" + (q?["to"]?.string ?? "") }

    static func outcome(_ o: String?) -> String {
        switch o {
        case "sent": return L.t("已送給 Agent", "Sent to the agent")
        case "notified": return L.t("已推播", "Notified")
        case "nothing": return L.t("沒有新結果", "Nothing new")
        case "skipped": return L.t("已跳過", "Skipped")
        case "failed": return L.t("失敗", "Failed")
        default: return o ?? ""
        }
    }
    static func outcomeColor(_ o: String?) -> Color? {
        switch o { case "failed": return Color(hex: 0xFF453A); case "skipped": return DP.orange; default: return nil }
    }

    /// Seconds as the sheet shows them: one decimal under ten.
    static func seconds(_ v: Double) -> String {
        let text = v < 10 && v.rounded() != v ? String(format: "%.1f", v) : String(Int(v.rounded()))
        return L.t("\(text) 秒", "\(text)s")
    }
}

/// A frequency the sheet edits: every field present whatever the type, so switching the
/// type keeps what was typed for the others ('weekdays' is the sheet's own preset).
struct EditableFrequency: Equatable {
    var type = "daily"
    var times = ["09:00"]
    var days = [1]
    var day = 1
    var hours = "6"
    var dates = [""]

    init(_ f: JSONValue? = nil) {
        guard let f else { return }
        let days = f["days"]?.array?.compactMap(\.int) ?? []
        let t = f["type"]?.string ?? "daily"
        type = t == "weekly" && days.count == 5 && Sched.weekdays.allSatisfy(days.contains) ? "weekdays" : (["daily", "weekly", "monthly", "interval", "dates"].contains(t) ? t : "daily")
        let one = f["time"]?.string.flatMap { Sched.validTime($0) ? $0 : nil } ?? "09:00"
        let list = f["times"]?.array?.compactMap(\.string) ?? []
        times = list.count > 1 ? list : [one]
        if !days.isEmpty { self.days = days }
        day = f["day"]?.int ?? 1
        hours = String(f["hours"]?.int ?? 6)
        let d = f["dates"]?.array?.compactMap(\.string) ?? []
        if !d.isEmpty { dates = d }
    }

    /// Only the fields the chosen type has, as the server takes them; nil when not complete.
    var value: [String: Any]? {
        let valid = !times.isEmpty && times.allSatisfy(Sched.validTime)
        let sorted = valid ? Array(Set(times)).sorted() : []
        var at: [String: Any] = [:]
        if let first = sorted.first { at["time"] = first; if sorted.count > 1 { at["times"] = sorted } }
        if type == "interval" {
            guard let h = Int(hours), (1...168).contains(h) else { return nil }
            return ["type": "interval", "hours": h]
        }
        guard !sorted.isEmpty else { return nil }
        switch type {
        case "daily": return at.merging(["type": "daily"]) { a, _ in a }
        case "weekdays": return at.merging(["type": "weekly", "days": Sched.weekdays]) { a, _ in a }
        case "weekly":
            let d = days.sorted()
            return d.isEmpty ? nil : at.merging(["type": "weekly", "days": d]) { a, _ in a }
        case "monthly": return (1...31).contains(day) ? at.merging(["type": "monthly", "day": day]) { a, _ in a } : nil
        case "dates":
            let list = dates.filter { !$0.isEmpty }
            guard !list.isEmpty, list.count <= Sched.maxDates, list.allSatisfy(Sched.validDate) else { return nil }
            return at.merging(["type": "dates", "dates": Array(Set(list)).sorted()]) { a, _ in a }
        default: return nil
        }
    }
}
