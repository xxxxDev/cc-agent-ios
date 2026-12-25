import SwiftUI
import UIKit

// The messages of a chat or a room, all of them laid out (no guessed heights), in pages that are
// made and measured again only when something in them is another: a chat is read every second or
// so, and an earlier page put on top leaves the pages under it alone.

/// Rows one under another, each as wide as it may be. A VStack asks every row three times.
struct Column: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 0
        return CGSize(width: w, height: subviews.reduce(0) { $0 + $1.sizeThatFits(ProposedViewSize(width: w, height: nil)).height })
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY
        let p = ProposedViewSize(width: b.width, height: nil)
        for s in subviews {
            s.place(at: CGPoint(x: b.midX, y: y), anchor: .top, proposal: p)
            y += s.sizeThatFits(p).height
        }
    }
}

/// Where the pages start. A page keeps its first message: an earlier page is one of its own, and
/// the last one grows to `most` before the next begins.
@MainActor final class PageStarts {
    static let most = 30
    private var starts: Set<String> = []
    /// The rows there are, to ask where one is.
    private let rows = NSMapTable<NSString, UIView>.strongToWeakObjects()
    func mark(_ id: String, _ v: UIView) { rows.setObject(v, forKey: id as NSString) }
    func place(_ id: String) -> (frame: CGRect, window: CGFloat)? {
        guard let v = rows.object(forKey: id as NSString), let w = v.window else { return nil }
        return (v.convert(v.bounds, to: nil), w.bounds.height)
    }
    func ranges(_ ids: [String]) -> [Range<Int>] {
        var cuts: [Int] = []
        for (i, id) in ids.enumerated() where i == 0 || starts.contains(id) || i - cuts[cuts.count - 1] >= Self.most { cuts.append(i) }
        starts = Set(cuts.map { ids[$0] })
        return cuts.enumerated().map { i, c in c..<(i + 1 < cuts.count ? cuts[i + 1] : ids.count) }
    }
}

/// What a row shows besides its message. Read by the list, not by the rows: what an agent is
/// doing changes every second and is none of their business.
struct RowLook: Equatable {
    var avatar: String?
    var isAdmin = false
    /// The logos of the paired machines, by pair.
    var icons: [String: String] = [:]
    var inspect = false
    var inspected: String?
    var found: String?
    var lifted: String?
    var day = MessageBubble.today
    /// The message 立即送出 stands by, and whether it is on its way.
    var waiting: String?
    var sendingNow = false

    /// For one page: only what is in it.
    func on(_ ids: Set<String>) -> RowLook {
        var l = self
        if let i = inspected, !ids.contains(i) { l.inspected = nil }
        if let i = found, !ids.contains(i) { l.found = nil }
        if let i = lifted, !ids.contains(i) { l.lifted = nil }
        if let i = waiting, !ids.contains(i) { l.waiting = nil; l.sendingNow = false }
        return l
    }
}

struct MessagePage<Row: View>: View, @MainActor Equatable {
    let messages: [Message]
    let quotes: [String: [QuoteItem]]
    let look: RowLook
    let starts: PageStarts
    let arrivals: Arrivals
    @ViewBuilder let row: (Message, [QuoteItem]?, RowLook) -> Row

    static func == (a: Self, b: Self) -> Bool {
        a.look == b.look && a.messages == b.messages && a.quotes == b.quotes
    }
    var body: some View {
        Column {
            ForEach(Array(messages.enumerated()), id: \.element.id) { i, m in
                row(m, quotes[m.id], look)
                    .modifier(ArrivalRise(id: m.id, arrivals: arrivals))
                    .background { RowMark(id: m.id, starts: starts) }
                    .id(m.id)
                    // The room over the first is the list's: it depends on the page before.
                    .padding(.top, i > 0 ? ConversationView.gap(m, after: messages[i - 1]) : 0)
            }
        }
    }
}

struct MessagePages<Row: View>: View {
    let messages: [Message]
    let quotes: [String: [QuoteItem]]
    let look: RowLook
    let starts: PageStarts
    let arrivals: Arrivals
    @ViewBuilder let row: (Message, [QuoteItem]?, RowLook) -> Row

    struct Page: Identifiable { let id: String; let range: Range<Int> }
    var body: some View {
        let _ = arrivals.note(messages.map(\.id))
        let pages = starts.ranges(messages.map(\.id)).map { Page(id: messages[$0.lowerBound].id, range: $0) }
        ForEach(pages) { p in
            let part = Array(messages[p.range]), ids = Set(part.map(\.id))
            MessagePage(messages: part, quotes: quotes.filter { ids.contains($0.key) }, look: look.on(ids), starts: starts, arrivals: arrivals, row: row)
                .equatable()
                .padding(.top, ConversationView.gap(part[0], after: p.range.lowerBound > 0 ? messages[p.range.lowerBound - 1] : nil))
                .id("page-" + p.id)
        }
    }
}

/// Answers kept until what they came from is another.
@MainActor final class Kept<Key: Equatable, Value> {
    private var last: (Key, Value)?
    func value(_ key: Key, _ make: () -> Value) -> Value {
        if let last, last.0 == key { return last.1 }
        let v = make()
        last = (key, v)
        return v
    }
}

/// Where a view is on the screen, asked for when it is needed: nothing to keep up while it scrolls.
@MainActor final class FrameProbe {
    weak var view: UIView?
    var frame: CGRect { view.map { $0.convert($0.bounds, to: nil) } ?? .zero }
}
struct FrameProbeView: UIViewRepresentable {
    let probe: FrameProbe
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: UIView, context: Context) { probe.view = v }
}

struct RowMark: UIViewRepresentable {
    let id: String
    let starts: PageStarts
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: UIView, context: Context) { starts.mark(id, v) }
}

/// An earlier page put on top of the messages (agent-chat.js loadOlder), or the earliest ones let
/// go of at the bottom, leaves what is being read where it is, finger down or coasting alike.
struct KeepsPlace: UIViewRepresentable {
    let ids: [String]
    func makeUIView(context: Context) -> Anchor { let v = Anchor(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: Anchor, context: Context) { v.take(ids) }

    final class Anchor: UIView {
        private var ids: [String] = []
        /// Bubbles settle into their width just after they are put in: the height comes in steps.
        private var until = Date.distantPast
        private var watch: NSKeyValueObservation?
        private weak var scroll: UIScrollView?
        /// Where it stood: a list made shorter has been moved to its end by the time it is told.
        private var before: CGFloat = 0

        func take(_ new: [String]) {
            if let was = ids.first, let now = new.first, was != now, new.contains(was) || ids.contains(now) {
                until = Date().addingTimeInterval(0.4)
                before = scroll?.contentOffset.y ?? 0
            }
            ids = new
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            watch = nil
            guard window != nil else { return }
            var v = superview
            while let s = v, !(s is UIScrollView) { v = s.superview }
            scroll = v as? UIScrollView
            watch = scroll?.observe(\.contentSize, options: [.old, .new]) { [weak self] sv, c in
                MainActor.assumeIsolated {
                    guard let self, self.until > Date(), let a = c.oldValue?.height, let b = c.newValue?.height, a != b else { return }
                    let y = Self.place(b < a ? self.before : sv.contentOffset.y, grown: b - a, height: b, room: sv.bounds.height, top: sv.adjustedContentInset.top, bottom: sv.adjustedContentInset.bottom)
                    self.before = y
                    if y != sv.contentOffset.y { sv.contentOffset.y = y }
                }
            }
        }
        /// The same distance from the end, never past either end.
        static func place(_ y: CGFloat, grown: CGFloat, height: CGFloat, room: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat {
            max(-top, min(y + grown, height + bottom - room))
        }
    }
}
