import SwiftUI
import JavaScriptCore

/// A message's text as MessageList.vue's message-markdown draws it: parsed by the web app's
/// own parser (markdown-it, with markdown.js's settings), drawn by the app.
struct ChatMarkdown: View {
    @Environment(AppState.self) private var app
    let text: String
    /// Whose @ names are tags in it.
    var message: Message?
    var sent = false
    /// What a person typed (renderTypedMarkdown): emphasis and headings stay as typed.
    var typed = false
    var size: CGFloat = 17

    var body: some View {
        MDBlocks(blocks: MD.blocks(text, typed: typed), style: MDStyle(size: size, color: sent ? DP.userBubbleText : DP.text, sent: sent, message: message), root: true)
            .environment(\.openURL, OpenURLAction { url in
                switch url.scheme {
                case MentionTags.scheme:
                    if url.host == "agent" { app.openChat = url.lastPathComponent }
                    if url.host == "group" { app.openGroup = url.lastPathComponent }
                    return .handled
                case RichText.copyScheme:
                    // Inline code copies on a tap (onMarkdownClick).
                    UIPasteboard.general.string = RichText.copied(url)
                    app.say(L.t("已複製", "Copied"))
                    return .handled
                default: return MD.openable.contains((url.scheme ?? "").lowercased()) ? .systemAction : .discarded
                }
            })
    }
}

// MARK: text

/// A file's whole Markdown, read away from the main thread by a parser of its own.
actor MDPage {
    static let shared = MDPage()
    private lazy var context = MD.newContext()
    func html(_ text: String) -> String {
        guard let s = context?.objectForKeyedSubscript("page")?.call(withArguments: [text, RichText.copyScheme]), s.isString else { return "<pre class=\"text-plain\">" + TextPage.escape(text) + "</pre>" }
        return s.toString()
    }
}

/// The parser: Resources/Markdown, run by JavaScriptCore.
enum MD {
    struct Run: Decodable, Equatable {
        var s: String
        var b: Bool?, i: Bool?, x: Bool?, c: Bool?
        /// A link's address.
        var l: String?
        /// Inline code as written, where it is drawn otherwise.
        var o: String?
        init(_ s: String) { self.s = s }
    }
    /// One block: p, h, ul, ol, li, q(uote), code, hr, table, tr, th, td.
    struct Block: Decodable {
        var t: String
        /// A heading's level, a list's first number.
        var n: Int?
        /// A code block's text.
        var s: String?
        /// A cell's side.
        var a: String?
        var r: [Run]?
        var k: [Block]?
        var runs: [Run] { r ?? [] }
        var kids: [Block] { k ?? [] }
    }
    private final class Kept { let blocks: [Block]; init(_ b: [Block]) { blocks = b } }
    @MainActor private static let cache: NSCache<NSString, Kept> = { let c = NSCache<NSString, Kept>(); c.countLimit = 300; return c }()
    @MainActor private static let context: JSContext? = newContext()
    @MainActor private static let parser: JSValue? = context?.objectForKeyedSubscript("parse")

    /// A file's Markdown as a page (renderMarkdown): raw HTML and pictures off, each code block
    /// with a link that copies it.
    static func html(_ text: String) async -> String { await MDPage.shared.html(text) }
    static func newContext() -> JSContext? {
        let c = JSContext()
        for name in ["markdown-it", "markdown-bridge"] {
            guard let u = Bundle.main.url(forResource: name, withExtension: "js"), let source = try? String(contentsOf: u, encoding: .utf8) else { return nil }
            c?.evaluateScript(source)
        }
        return c
    }

    @MainActor static func blocks(_ text: String, typed: Bool) -> [Block] {
        let key = ((typed ? "t:" : "m:") + text) as NSString
        if let hit = cache.object(forKey: key) { return hit.blocks }
        var out: [Block]?
        if let json = parser?.call(withArguments: [text, typed]), json.isString, let s = json.toString() {
            out = try? JSONDecoder().decode([Block].self, from: Data(s.utf8))
        }
        // Should the parser fail, the words are still there to read.
        let blocks = out ?? [Block(t: "p", r: [Run(text)])]
        cache.setObject(Kept(blocks), forKey: key)
        return blocks
    }

    /// The schemes a link in a message may open. Never one of our own: a message could otherwise
    /// fill the clipboard, or draw a tag, with a link it wrote itself; nor another app's.
    static let openable: Set<String> = ["http", "https", "mailto", "tel"]
    static func link(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address) else { return nil }
        return openable.contains((url.scheme ?? "").lowercased()) ? url : nil
    }
}

/// A run of the text with a rounded box behind it.
struct PillAttribute: TextAttribute {
    enum Kind: Hashable { case code, tag }
    let kind: Kind
    /// The pieces of one box share its number.
    let number: Int
    let size: CGFloat
    let color: Color
}

/// Drawn leaning, by a browser's 14 degrees.
struct SlantAttribute: TextAttribute {}

/// Draws the boxes behind the text: inline code's 6 px corners, .14em above and below; an @
/// tag's 8 px, as tall as its 1.5 line.
struct PillRenderer: TextRenderer {
    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout {
            var boxes: [(PillAttribute, CGRect)] = []
            for run in line {
                guard let p = run[PillAttribute.self] else { continue }
                let b = run.typographicBounds
                let rect = CGRect(x: b.origin.x, y: b.origin.y, width: b.width, height: 1)  // y: the baseline
                if let last = boxes.last, last.0.number == p.number { boxes[boxes.count - 1].1 = last.1.union(rect) }
                else { boxes.append((p, rect)) }
            }
            for (p, r) in boxes {
                let font = UIFont.systemFont(ofSize: p.size)
                let grow = p.kind == .code ? p.size * 0.14 : (p.size * 1.5 - font.lineHeight) / 2
                let box = CGRect(x: r.minX, y: r.minY - font.ascender - grow, width: r.width, height: font.lineHeight + grow * 2)
                ctx.fill(Path(roundedRect: box, cornerRadius: p.kind == .code ? 6 : 8, style: .continuous), with: .color(p.color))
            }
            for run in line {
                guard run[SlantAttribute.self] != nil else { ctx.draw(run); continue }
                // Each character about its own baseline.
                for glyph in run {
                    var c = ctx
                    let o = glyph.typographicBounds.origin
                    c.translateBy(x: o.x, y: o.y)
                    c.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.25, d: 1, tx: 0, ty: 0))
                    c.translateBy(x: -o.x, y: -o.y)
                    c.draw(glyph)
                }
            }
        }
    }
}

/// What the blocks of one message share.
struct MDStyle {
    var size: CGFloat
    var color: Color
    var sent: Bool
    var message: Message?
    func quoted() -> MDStyle { var s = self; s.color = color.opacity(0.75); return s }
}

/// One block's text: bold, italic, struck, links, inline code and @ tags.
struct RichText: View {
    let runs: [MD.Run]
    let style: MDStyle
    var scale: CGFloat = 1
    var weight: Font.Weight = .regular
    var heading = false
    private var size: CGFloat { style.size * scale }
    private var color: Color { style.color }
    private var sent: Bool { style.sent }

    static let copyScheme = "ccagent-copy-" + MentionTags.key
    static func copied(_ url: URL) -> String? { URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value }

    var body: some View {
        // CSS line-height: half of the leading over and under each line, the first and last too.
        let leading = max(0, size * (heading ? 1.3 : 1.5) - UIFont.systemFont(ofSize: size).lineHeight)
        text.lineSpacing(leading).padding(.vertical, leading / 2).textRenderer(PillRenderer())
    }

    private var text: Text {
        var parts: [Text] = runs.isEmpty ? [Text(verbatim: " ")] : [], number = 0
        for run in runs {
            let link = MD.link(run.l)
            if run.c == true { number += 1; parts.append(code(run, number)); continue }
            // An @ name in a link's words or in code is no tag.
            for (s, tagged) in run.l == nil ? MentionTags.split(run.s, style.message) : [(run.s, nil)] {
                number += 1
                if let tagged { parts.append(tag(s, tagged, number)); continue }
                var piece = AttributedString(Self.whole(s))
                piece.foregroundColor = color
                if let link {
                    piece.link = link
                    piece.foregroundColor = sent ? color : DP.mdLink
                    piece.underlineStyle = .single
                }
                var font = Font.system(size: size, weight: run.b == true ? .bold : weight)
                if run.i == true { font = font.italic() }
                piece.font = font
                if run.x == true { piece.strikethroughStyle = .single }
                chinese(&piece)
                guard run.i == true else { parts.append(Text(piece)); continue }
                // The Chinese font has no italic: those characters are slanted as they are drawn.
                var at = piece.startIndex
                while at < piece.endIndex {
                    let han = Self.han(piece.characters[at])
                    let end = piece.characters[at...].firstIndex { Self.han($0) != han } ?? piece.endIndex
                    let part = Text(AttributedString(piece[at ..< end]))
                    parts.append(han ? part.customAttribute(SlantAttribute()) : part)
                    at = end
                }
            }
        }
        return Self.joined(parts)
    }

    /// Put together two by two: one after another, thousands of pieces nest as deep as they
    /// are many, and drawing them runs out of stack.
    private static func joined(_ parts: [Text]) -> Text {
        var p = parts
        while p.count > 1 {
            p = stride(from: 0, to: p.count, by: 2).map { $0 + 1 < p.count ? p[$0] + p[$0 + 1] : p[$0] }
        }
        return p.first ?? Text(verbatim: "")
    }

    /// Safari breaks no line after a slash inside a word or an address; iOS does.
    static func whole(_ s: String) -> String { s.contains("/") ? s.replacingOccurrences(of: "/", with: "/\u{2060}") : s }
    private static func han(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first?.value else { return false }
        return (0x2E80 ... 0x9FFF).contains(u) || (0xF900 ... 0xFAFF).contains(u) || (0xFF00 ... 0xFF60).contains(u) || (0x20000 ... 0x3FFFF).contains(u)
    }
    /// From 20 pt up iOS draws Chinese closer together than Safari does, by a thirtieth.
    private func chinese(_ piece: inout AttributedString) {
        guard size >= 20 else { return }
        var i = piece.startIndex
        while i < piece.endIndex {
            let n = piece.characters.index(after: i)
            if Self.han(piece.characters[i]) { piece[i ..< n].kern = size / 30 }
            i = n
        }
    }
    /// A space of exactly this width, part of the box.
    private func pad(_ width: CGFloat, _ p: PillAttribute, size: CGFloat) -> Text {
        let own = ("\u{a0}" as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size)]).width
        return Text(verbatim: "\u{a0}").font(.system(size: size)).kerning(width - own).customAttribute(p)
    }
    /// A line may break just before and after a box, as around an inline-block.
    private var gap: Text { Text(verbatim: "\u{200b}").font(.system(size: size)) }

    private func code(_ run: MD.Run, _ number: Int) -> Text {
        let at = size * 0.86
        let p = PillAttribute(kind: .code, number: number, size: at, color: color.opacity(0.13))
        var piece = AttributedString(Self.whole(run.s))
        piece.font = .system(size: at, weight: run.b == true ? .bold : weight, design: .monospaced)
        piece.foregroundColor = color
        var c = URLComponents()
        c.scheme = Self.copyScheme; c.host = "code"; c.queryItems = [URLQueryItem(name: "t", value: run.o ?? run.s)]
        piece.link = c.url
        return gap + pad(at * 0.4, p, size: at) + Text(piece).customAttribute(p) + pad(at * 0.4, p, size: at) + gap
    }

    /// Kept in one piece (inline-block): no break at its hyphens or spaces.
    private func tag(_ s: String, _ url: URL, _ number: Int) -> Text {
        let p = PillAttribute(kind: .tag, number: number, size: size, color: sent ? .white.opacity(0.18) : Color(red: 10 / 255, green: 132 / 255, blue: 1).opacity(0.22))
        var piece = AttributedString(s.replacingOccurrences(of: "-", with: "\u{2060}-\u{2060}").replacingOccurrences(of: " ", with: "\u{a0}"))
        piece.font = .system(size: size, weight: .semibold)
        piece.foregroundColor = sent ? .white : Color(hex: 0x4DA3FF)
        piece.link = url
        return gap + pad(6, p, size: size) + Text(piece).customAttribute(p) + pad(6, p, size: size) + gap
    }
}

// MARK: blocks

/// Blocks one under another, with CSS's margins: two that meet become the larger, and an
/// outer block's meets its first and last child's.
struct MDBlocks: View {
    let blocks: [MD.Block]
    let style: MDStyle
    /// Inside a list item; how many lists it is in.
    var inItem = false
    var depth = 0
    /// Inside a quote, whose padding keeps the children's margins in; a list item's are its list's.
    var edges = true
    /// The message's own blocks: nothing over the first, nothing under the last.
    var root = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                block(b)
                    .padding(.top, i == 0 ? (root ? outer(b).top : edges ? margins(b).top : 0) : max(margins(blocks[i - 1]).bottom, margins(b).top))
                    .padding(.bottom, i < blocks.count - 1 ? 0 : root ? outer(b).bottom : edges ? margins(b).bottom : 0)
            }
        }
    }

    private func margins(_ b: MD.Block) -> (top: CGFloat, bottom: CGFloat) { Self.margins(b, size: style.size, inItem: inItem) }
    /// :first-child and :last-child lose their own margins, but a child's still comes through:
    /// a list's items', and the pre's inside a code block.
    private func outer(_ b: MD.Block) -> (top: CGFloat, bottom: CGFloat) {
        switch b.t {
        case "ul", "ol": (b.kids.first.map { Self.margins($0, size: style.size, inItem: true).top } ?? 0, b.kids.last.map { Self.margins($0, size: style.size, inItem: true).bottom } ?? 0)
        case "code": (0, style.size * 0.7)
        default: (0, 0)
        }
    }

    static func margins(_ b: MD.Block, size: CGFloat, inItem: Bool) -> (top: CGFloat, bottom: CGFloat) {
        (margin(b, size, inItem, top: true), margin(b, size, inItem, top: false))
    }
    /// One side at a time: both at once went down into the same child twice, at every depth.
    private static func margin(_ b: MD.Block, _ size: CGFloat, _ inItem: Bool, top: Bool) -> CGFloat {
        func through(_ own: CGFloat) -> CGFloat {
            max(size * own, (top ? b.kids.first : b.kids.last).map { margin($0, size, true, top: top) } ?? 0)
        }
        switch b.t {
        case "h": return size * scale(b.n) * (top ? 1.1 : 0.45)
        case "ul", "ol": return through(inItem ? (top ? 0.18 : 0) : (top ? 0 : 0.7))
        case "li": return through(0.18)
        case "hr": return size
        case "p": return top || inItem ? 0 : size * 0.7
        default: return top ? 0 : size * 0.7
        }
    }
    static func scale(_ level: Int?) -> CGFloat { switch level { case 1: 1.35; case 2: 1.2; case 3: 1.08; default: 1 } }

    @ViewBuilder private func block(_ b: MD.Block) -> some View {
        switch b.t {
        case "h":
            VStack(alignment: .leading, spacing: 0) {
                RichText(runs: b.runs, style: style, scale: Self.scale(b.n), weight: .bold, heading: true)
                if b.n ?? 9 <= 2 {
                    Rectangle().fill(style.color.opacity(0.18)).frame(height: 1).padding(.top, style.size * Self.scale(b.n) * 0.25)
                }
            }
        case "ul", "ol": list(b)
        case "q":
            MDBlocks(blocks: b.kids, style: style.quoted(), depth: depth)
                .padding(.vertical, style.size * 0.1).padding(.leading, style.size * 0.85 + 3)
                .overlay(alignment: .leading) { Rectangle().fill(style.color.opacity(0.35)).frame(width: 3) }
        case "code": CodeBox(text: b.s ?? "", size: style.size, color: style.color)
        case "hr": Rectangle().fill(style.color.opacity(0.22)).frame(height: 1)
        case "table": TableBox { room in MDTable(rows: b.kids, style: style, room: room) }
        default: RichText(runs: b.runs, style: style)
        }
    }

    private func list(_ b: MD.Block) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(b.kids.enumerated()), id: \.offset) { i, item in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    marker(b, i).frame(width: 0, alignment: .trailing)
                    if item.kids.isEmpty { RichText(runs: [], style: style) }
                    else { MDBlocks(blocks: item.kids, style: style, inItem: true, depth: depth + 1, edges: false) }
                }
                .padding(.leading, style.size * 1.35)
                .padding(.top, i == 0 ? 0 : max(Self.margins(b.kids[i - 1], size: style.size, inItem: true).bottom, Self.margins(item, size: style.size, inItem: true).top))
            }
        }
    }

    @ViewBuilder private func marker(_ b: MD.Block, _ i: Int) -> some View {
        if b.t == "ol" {
            Text(verbatim: "\((b.n ?? 1) + i). ").font(.system(size: style.size)).monospacedDigit()
                .foregroundStyle(style.color.opacity(0.6)).fixedSize()
        } else {
            // A browser's disc, circle and square, their middle 8 pt in.
            let d = style.size * 0.38
            Text(verbatim: " ").font(.system(size: style.size)).frame(width: 0)
                .overlay {
                    Group {
                        switch depth {
                        case 0: Circle().fill(style.color.opacity(0.6)).frame(width: d, height: d)
                        case 1: Circle().strokeBorder(style.color.opacity(0.6), lineWidth: 1).frame(width: d, height: d)
                        default: Rectangle().fill(style.color.opacity(0.6)).frame(width: d, height: d)
                        }
                    }
                    .offset(x: style.size * 0.45 - style.size * 1.35)
                }
        }
    }
}

/// A table laid out as a browser does: a column as wide as its longest line where there is
/// room, never narrower than its longest word (a heading: its whole line) or five letters.
private struct MDTable: View {
    let rows: [MD.Block]
    let style: MDStyle
    let room: CGFloat
    private var font: CGFloat { style.size * 0.92 }
    private var columns: Int { rows.map { $0.kids.count }.max() ?? 0 }

    var body: some View {
        MDTableLayout(columns: columns, least: least, room: room) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                ForEach(0 ..< columns, id: \.self) { c in
                    let cell = c < row.kids.count ? row.kids[c] : MD.Block(t: "td")
                    let side: Alignment = cell.a == "right" ? .topTrailing : cell.a == "center" ? .top : .topLeading
                    RichText(runs: cell.runs, style: style, scale: 0.92, weight: cell.t == "th" ? .semibold : .regular)
                        .multilineTextAlignment(cell.a == "right" ? .trailing : cell.a == "center" ? .center : .leading)
                        .padding(.leading, 10).padding(.trailing, 11).padding(.top, 6).padding(.bottom, 6.6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side)
                        .background(cell.t == "th" ? style.color.opacity(0.08) : .clear)
                        .overlay {
                            MDCellLines(right: c == columns - 1, bottom: r == rows.count - 1).fill(style.color.opacity(0.2))
                        }
                }
            }
        }
    }

    /// Each column's least width.
    private var least: [CGFloat] {
        (0 ..< columns).map { c in
            rows.map { row in
                guard c < row.kids.count else { return 0 }
                let cell = row.kids[c]
                return cell.t == "th" ? 0 : MDTable.longestWord(cell.runs, size: font)
            }.max().map { max($0, font * 5) + 21 } ?? 0
        }
    }

    /// The widest piece of the text no line may break in.
    static func longestWord(_ runs: [MD.Run], size: CGFloat) -> CGFloat {
        let all = NSMutableAttributedString()
        for r in runs {
            let font = r.c == true ? UIFont.monospacedSystemFont(ofSize: size * 0.86, weight: .regular) : .systemFont(ofSize: size, weight: r.b == true ? .bold : .regular)
            let text = r.c == true ? "\u{200b}" + r.s + "\u{200b}" : r.s
            all.append(NSAttributedString(string: text, attributes: [.font: font]))
        }
        let s = all.string as CFString
        let t = CFStringTokenizerCreate(nil, s, CFRange(location: 0, length: all.length), kCFStringTokenizerUnitLineBreak, nil)
        var most: CGFloat = 0
        while CFStringTokenizerAdvanceToNextToken(t) != [] {
            let r = CFStringTokenizerGetCurrentTokenRange(t)
            let piece = all.attributedSubstring(from: NSRange(location: r.location, length: r.length))
            let trimmed = piece.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let cut = (piece.string as NSString).range(of: trimmed)
            guard cut.location != NSNotFound, cut.length > 0 else { continue }
            most = max(most, piece.attributedSubstring(from: cut).size().width)
        }
        // A code box has its own padding.
        return ceil(most + (runs.contains { $0.c == true } ? size * 0.86 * 0.8 : 0))
    }
}

private struct MDCellLines: Shape {
    let right: Bool, bottom: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addRect(CGRect(x: 0, y: 0, width: r.width, height: 1))
        p.addRect(CGRect(x: 0, y: 1, width: 1, height: r.height - 1))
        if right { p.addRect(CGRect(x: r.width - 1, y: 1, width: 1, height: r.height - 1)) }
        if bottom { p.addRect(CGRect(x: 1, y: r.height - 1, width: r.width - (right ? 2 : 1), height: 1)) }
        return p
    }
}

private struct MDTableLayout: Layout {
    let columns: Int
    let least: [CGFloat]
    let room: CGFloat
    private func widths(_ views: Subviews) -> [CGFloat] {
        var most = [CGFloat](repeating: 0, count: columns), low = least
        for (i, v) in views.enumerated() {
            let w = ceil(v.sizeThatFits(.unspecified).width)
            most[i % columns] = max(most[i % columns], w)
            // A heading does not wrap.
            if i < columns { low[i] = max(low[i], w) }
        }
        for c in 0 ..< columns { most[c] = max(most[c], low[c]) }
        let sum = most.reduce(0, +), floor = low.reduce(0, +)
        if room <= 0 || sum <= room { return most }
        if floor >= room { return low }
        let share = (room - floor) / (sum - floor)
        return (0 ..< columns).map { low[$0] + (most[$0] - low[$0]) * share }
    }
    private func heights(_ views: Subviews, _ w: [CGFloat]) -> [CGFloat] {
        stride(from: 0, to: views.count, by: columns).map { r in
            (0 ..< columns).map { views[r + $0].sizeThatFits(ProposedViewSize(width: w[$0], height: nil)).height }.max() ?? 0
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard columns > 0 else { return .zero }
        let w = widths(subviews)
        return CGSize(width: w.reduce(0, +), height: heights(subviews, w).reduce(0, +))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard columns > 0 else { return }
        let w = widths(subviews), h = heights(subviews, w)
        var y = b.minY
        for r in h.indices {
            var x = b.minX
            for c in 0 ..< columns {
                subviews[r * columns + c].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: w[c], height: h[r]))
                x += w[c]
            }
            y += h[r]
        }
    }
}

/// A bubble lifted over its page is in no scroll view: its copy buttons stand under the page's bar,
/// whose bottom on screen this is, where they stood before.
extension EnvironmentValues { @Entry var liftedUnder: CGFloat? = nil }

/// A code block (md-code): it wraps, and copies with the button at its top right.
private struct CodeBox: View {
    @Environment(AppState.self) private var app
    @Environment(\.liftedUnder) private var liftedUnder
    let text: String
    let size: CGFloat
    let color: Color
    private var code: String { text.hasSuffix("\n") ? String(text.dropLast()) : text }
    var body: some View {
        // As Safari breaks it: before a bracket that follows a mark, too.
        Text(verbatim: RichText.whole(code).replacingOccurrences(of: #"([\\$@#%^&*+=|~!?])\("#, with: "$1\u{200b}(", options: .regularExpression))
            .font(.system(size: size * 0.86, design: .monospaced)).foregroundStyle(color)
            .lineSpacing(size * 1.5 - UIFont.monospacedSystemFont(ofSize: size * 0.86, weight: .regular).lineHeight)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 13 + (size * 1.5 - size * 0.86 * 1.19) / 2).offset(y: -1.4).padding(.leading, 15).padding(.trailing, 45)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.12), lineWidth: 1))
            .overlay {
                // The button stays in sight at the top while a long block is read past it, 6 below the
                // bar, and stops 6 before the block's end (.md-copy, position: sticky).
                GeometryReader { g in
                    let last = max(0, g.size.height - 42), bar = liftedUnder
                    copyButton
                        .visualEffect { b, at in
                            let y = bar.map { at.frame(in: .global).minY - $0 } ?? at.frame(in: .scrollView(axis: .vertical)).minY
                            return b.offset(y: min(max(0, -y), last))
                        }
                        .frame(width: g.size.width, alignment: .trailing)
                }
            }
    }
    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = code
            app.say(L.t("已複製", "Copied"))
        } label: {
            F7("doc_on_doc", size: 16).foregroundStyle(color)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.12)))
                .pointerOpacity(0.75, 1)
        }
        .buttonStyle(.plain).padding(6)
        .accessibilityLabel(L.t("複製", "Copy"))
        .accessibilityIdentifier("code.copy")
    }
}

/// A table as wide as the bubble, or wider where its columns need it: it then scrolls sideways
/// (md-scroll), faded on the side there is more of.
private struct TableBox<C: View>: View {
    @ViewBuilder var content: (CGFloat) -> C
    @State private var room: CGFloat = 0
    @State private var left = false
    @State private var right = false
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { content(room) }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .onScrollGeometryChange(for: [Bool].self) { g in
                [g.contentOffset.x > 1, g.contentOffset.x + g.containerSize.width < g.contentSize.width - 1]
            } action: { _, n in left = n[0]; right = n[1] }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [left ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing).frame(width: 32)
                    Rectangle()
                    LinearGradient(colors: [.black, right ? .clear : .black], startPoint: .leading, endPoint: .trailing).frame(width: 32)
                }
            }
    }
}

/// A block as wide as its text, or, once that wraps, as wide as it may be (a browser's
/// fit-content): SwiftUI alone would shrink it to its longest wrapped line.
struct FitContent: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        let ideal = v.sizeThatFits(.unspecified)
        guard let w = proposal.width, w < ideal.width else { return ideal }
        return CGSize(width: w, height: v.sizeThatFits(ProposedViewSize(width: w, height: nil)).height)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Its height left open, as it was measured: offered exactly that height, a stack shared
        // it out among its texts, and a wrapped list item gave up a line to the "…".
        subviews.first?.place(at: b.origin, proposal: ProposedViewSize(width: b.width, height: nil))
    }
}
