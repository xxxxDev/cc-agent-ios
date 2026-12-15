import SwiftUI

/// What was said, found by the server (MessageSearchResults.vue): asked 250 ms after typing
/// stops; one character of Chinese says something, one Latin letter matches everything.
@MainActor @Observable final class MessageSearch {
    private(set) var hits: [SearchHit] = []
    private(set) var total = 0
    private(set) var loading = false
    private(set) var error: String?
    private(set) var active = false
    private var task: Task<Void, Never>?

    static func says(_ q: String) -> Bool { q.utf16.count >= 2 || q.unicodeScalars.contains { $0.value > 0x7F } }

    func run(_ query: String, _ find: @escaping (String) async throws -> SearchReply) {
        task?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        active = Self.says(q)
        guard active else { hits = []; total = 0; loading = false; error = nil; return }
        task = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            loading = true; error = nil
            do {
                let r = try await find(String(q.prefix(200)))
                guard !Task.isCancelled else { return }
                hits = r.results ?? []; total = r.total ?? hits.count
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? APIError)?.message ?? error.localizedDescription
                hits = []; total = 0
            }
            loading = false
        }
    }
}

/// The results in a list: a heading, the state, the hits, how many there are.
struct MessageHits: View {
    let search: MessageSearch
    let query: String
    /// Over every chat: the agent named too, a heading above.
    var everywhere = false
    let when: (String?) -> String
    let pick: (SearchHit) -> Void

    var body: some View {
        if search.active {
            if everywhere { Text(L.t("聊天記錄", "Chats")).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text).plainRow(top: 24, bottom: 6) }
            if let e = search.error { state(Text(e)) }
            else if search.loading && search.hits.isEmpty { state(ProgressView()) }
            else if search.hits.isEmpty { state(Text(L.t("聊天記錄裡找不到", "Nothing in the chats"))) }
            ForEach(search.hits) { h in
                Button { pick(h) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(h.who + (everywhere && ["user", "relay"].contains(h.role ?? "") ? " · " + (h.title ?? "") : ""))
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(DP.text).lineLimit(1)
                            Spacer()
                            Text(when(h.at)).font(.system(size: 13)).foregroundStyle(DP.text2)
                        }
                        Text(highlighted(h.snippet ?? "", query)).font(.system(size: 15)).foregroundStyle(DP.rowText).lineLimit(3)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dpCard()
                }
                .buttonStyle(CardPress())
                .plainRow(top: 5, bottom: 5)
            }
            if search.total > search.hits.count {
                Text(L.t("共 \(search.total) 則，只列出最新的 \(search.hits.count) 則", "\(search.total) found, the newest \(search.hits.count) shown"))
                    .font(.system(size: 13)).foregroundStyle(DP.grey).plainRow(leading: 36)
            }
        }
    }

    private func state(_ v: some View) -> some View {
        v.font(.system(size: 15)).foregroundStyle(DP.text2).frame(maxWidth: .infinity).plainRow(top: 20)
    }
}

extension SearchHit {
    var who: String {
        if role == "user" { return L.t("你", "You") }
        if role == "relay" { return (relay?["direction"]?.string == "out" ? L.t("傳給 ", "To ") : L.t("來自 ", "From ")) + (relay?["peerName"]?.string ?? "") }
        return title ?? ""
    }
}

/// Each searched word marked wherever it appears, spaces inside it or not, as the server matched it.
func highlighted(_ text: String, _ q: String) -> AttributedString {
    var a = AttributedString(text)
    let words = Set(q.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)).sorted { $0.count > $1.count }
    guard !words.isEmpty else { return a }
    let pattern = words.map { w in w.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s*") }.joined(separator: "|")
    guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return a }
    for m in re.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) where m.range.length > 0 {
        guard let r = Range(m.range, in: text), let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) else { continue }
        a[lo..<hi].foregroundColor = DP.text
        a[lo..<hi].font = .system(size: 15, weight: .semibold)
    }
    return a
}
