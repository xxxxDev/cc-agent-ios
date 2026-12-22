import Foundation
import CryptoKit

/// The group sends whose answer never came (GroupRoomPage.vue unsent): a message that may or may
/// not have been stored keeps its request id, so sending it again is a retry the server takes for
/// the same message, never a second one. Each record is {owner, group, print, key, until}, never
/// the text: print is a hash of the account, group, text, quote and picks; until is ten minutes
/// from the first try, not moved on by a retry. At most 20, the oldest going first; in memory
/// only, and emptied when another person signs in or on signing out.
@MainActor final class GroupUnsent {
    static let shared = GroupUnsent()
    static let keepFor: TimeInterval = 600
    static let most = 20
    struct Record: Equatable { let owner: String; let group: String; let print: String; let key: String; let until: Date }
    private var records: [Record] = []
    /// The request ids already asked about once (on opening a room).
    var checked: Set<String> = []

    var kept: [Record] { let now = Date(); records.removeAll { $0.until <= now }; return records }
    func keep(_ r: Record) {
        records = (kept.filter { $0.key != r.key } + [r]).sorted { $0.until < $1.until }.suffix(Self.most).map { $0 }
    }
    func drop(_ key: String) { records.removeAll { $0.key == key } }
    func find(owner: String, group: String, print: String) -> Record? { kept.first { $0.owner == owner && $0.group == group && $0.print == print } }
    func record(_ key: String) -> Record? { kept.first { $0.key == key } }
    func clear() { records = []; checked = [] }

    static func newKey() -> String { "g-" + UUID().uuidString.lowercased() }
    /// The same account, group, text, quote and picks (in the order of their places) give the same print.
    static func print(owner: String, group: String, text: String, picks: [MentionPick], quote: String?) -> String {
        let parts: [Any] = [owner, group, text, picks.map { [$0.at, $0.id, $0.title] as [Any] }, quote ?? NSNull()]
        let data = (try? JSONSerialization.data(withJSONObject: parts, options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
