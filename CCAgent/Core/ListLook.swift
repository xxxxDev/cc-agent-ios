import SwiftUI
import UIKit

/// The list link's arrow as Framework7 draws it, its tip 8 from the row's end.
struct ListChevron: View {
    var body: some View {
        Path { p in p.move(to: CGPoint(x: 0.6, y: 0.65)); p.addLine(to: CGPoint(x: 6.2, y: 6.2)); p.addLine(to: CGPoint(x: 0.6, y: 11.75)) }
            .stroke(Color.mode(0xFFFFFF, 0x000000, alpha: 0.3, 0.2), style: StrokeStyle(lineWidth: 1.8, lineCap: .butt, lineJoin: .miter))
            .frame(width: 8, height: 12.4)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A list whose search row stays under the navbar while it scrolls (listDetail.css): on a
    /// phone's width, or as the column beside what is open.
    func pinnedSearchBar(_ on: Bool) -> some View { modifier(PinnedSearchBar(on: on)) }
}

private struct PinnedSearchBar: ViewModifier {
    let on: Bool
    /// The large title has gone up under the bar, which is then the page's own colour: the
    /// rows pass beneath it unseen. Set always, it took the large title away.
    @State private var up = false
    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 30 } action: { _, n in up = n }
            .toolbarBackground(DP.page, for: .navigationBar)
            .toolbarBackgroundVisibility(on && up ? .visible : .automatic, for: .navigationBar)
            .apply { v in
                if #available(iOS 26, *) { v.scrollEdgeEffectHidden(on && up, for: .top) } else { v }
            }
    }
}

/// Edit mode's row of buttons stays under the pinned search while the list scrolls (position:
/// sticky in listDetail.css): a copy over the list shows once the row itself has gone up to its
/// place, or out of the list.
@MainActor @Observable final class StuckRow {
    private(set) var stuck = false
    // Only `stuck` draws anything again: the place changes with every scrolled point.
    @ObservationIgnored var at: CGFloat = .infinity { didSet { settle() } }
    @ObservationIgnored var stop: CGFloat = 0 { didSet { settle() } }
    @ObservationIgnored var gone = false { didSet { settle() } }
    private func settle() {
        let now = gone || at < stop
        if now != stuck { stuck = now }
    }
}

extension View {
    func sticksUnderSearch(_ s: StuckRow) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { s.at = $0 }
            .onAppear { s.gone = false }.onDisappear { s.gone = true }
    }
    /// The list's own: `row` is the copy, in the page's colour so the rows pass beneath it.
    func stuckRow<R: View>(_ s: StuckRow, on: Bool, leading: CGFloat, trailing: CGFloat, @ViewBuilder row: () -> R) -> some View {
        overlay(alignment: .top) {
            if on {
                let here = s.stuck
                row()
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { s.stop = $0 }
                    .padding(.leading, leading).padding(.trailing, trailing).padding(.top, 4).padding(.bottom, 10)
                    .frame(maxWidth: .infinity)
                    .background(DP.page)
                    .padding(.top, 54)  // under the search and its 10
                    .opacity(here ? 1 : 0).allowsHitTesting(here).accessibilityHidden(!here)
            }
        }
        // Edit mode left: the row is not there to say so.
        .onChange(of: on) { _, _ in s.gone = false; s.at = .infinity }
    }
}

/// The rows under a search row that stays, on the page's own colour so they pass beneath it;
/// where it does not stay it is a row like the others.
struct SearchPinned<Search: View, Rows: View>: View {
    let on: Bool
    var shown = true
    let top: CGFloat
    let bottom: CGFloat
    var trailing: CGFloat = 20
    @ViewBuilder var search: Search
    @ViewBuilder var rows: Rows
    var body: some View {
        if shown { Color.clear.frame(height: top).plainRow() }
        Section {
            if shown && !on { search.plainRow(trailing: trailing) }
            if shown { Color.clear.frame(height: on ? max(0, bottom - 10) : bottom).plainRow() }
            rows
        } header: {
            if shown && on {
                search.textCase(nil)
                    .padding(.leading, 20).padding(.trailing, trailing).padding(.bottom, 10)
                    .frame(maxWidth: .infinity)
                    .background(DP.page.padding(.top, -12))
                    .listRowInsets(EdgeInsets())
            }
        }
        .listSectionSeparator(.hidden)
        .listSectionSpacing(0)
    }
}

/// A row's two lines of words, broken where a browser breaks them: a last line of a
/// character or two is left so (SwiftUI's Text pushes one more down to it).
struct PreviewText: UIViewRepresentable {
    let text: String
    let color: Color
    var lines = 2
    func makeUIView(context: Context) -> UILabel {
        let l = UILabel()
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        l.isAccessibilityElement = false
        return l
    }
    func updateUIView(_ l: UILabel, context: Context) {
        l.numberOfLines = lines
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = 21; p.maximumLineHeight = 21
        p.lineBreakStrategy = []
        p.lineBreakMode = .byTruncatingTail
        l.attributedText = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor(color), .paragraphStyle: p, .baselineOffset: 1.55, .languageIdentifier: "en"])
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView l: UILabel, context: Context) -> CGSize? {
        let w = proposal.width ?? 10000
        let s = l.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
        return CGSize(width: min(s.width, w), height: s.height)
    }
}
