import SwiftUI
import UIKit

/// The lit row of the sidebar tapped again at the tab's first page: the page goes to its top.
private struct TopScroller: UIViewRepresentable {
    let tick: Int
    func makeUIView(context: Context) -> Marker { let v = Marker(); v.isUserInteractionEnabled = false; v.tick = tick; return v }
    func updateUIView(_ v: Marker, context: Context) {
        guard v.tick != tick else { return }
        v.tick = tick
        v.toTop()
    }

    final class Marker: UIView {
        var tick = 0
        func toTop() {
            guard let s = scroll else { return }
            // A large title folded while scrolling opens again.
            let more: CGFloat = s.contentOffset.y > 0 ? 52 : 0
            s.setContentOffset(CGPoint(x: s.contentOffset.x, y: -s.adjustedContentInset.top - more), animated: true)
        }
        /// The page's own: the nearest one beside this view, then further out.
        private var scroll: UIScrollView? {
            var up = superview
            while let v = up {
                if let s = v as? UIScrollView { return s }
                if let s = Self.inside(v) { return s }
                up = v.superview
            }
            return nil
        }
        private static func inside(_ v: UIView) -> UIScrollView? {
            for c in v.subviews {
                if let s = c as? UIScrollView, !(s is UITextView), s.bounds.height > 200 { return s }
                if let s = inside(c) { return s }
            }
            return nil
        }
    }
}

private struct ScrollsToTop: ViewModifier {
    let tab: String
    @Environment(AppState.self) private var app
    @State private var tick = 0
    func body(content: Content) -> some View {
        content
            .background(TopScroller(tick: tick))
            .onChange(of: app.toTop) { _, t in if t?.tab == tab { tick += 1 } }
    }
}

/// The two arrows of a number field, where there is a keyboard of keys (a computer's browser has them).
struct NumberArrows: ViewModifier {
    @Binding var value: String
    let range: ClosedRange<Int>
    let shown: Bool
    @State private var keyboard = KeyboardWatch.shared
    func body(content: Content) -> some View {
        if shown && keyboard.hardware {
            HStack(spacing: 8) {
                content
                VStack(spacing: 0) {
                    arrow("chevron_up", L.t("加一", "One more"), 1)
                    arrow("chevron_down", L.t("減一", "One less"), -1)
                }
            }
        } else { content }
    }
    private func arrow(_ icon: String, _ label: String, _ by: Int) -> some View {
        Button { value = String(Self.step(value, by, range)) } label: {
            F7(icon, size: 10).foregroundStyle(DP.text2).frame(width: 22, height: 15).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).accessibilityLabel(label)
    }
    nonisolated static func step(_ text: String, _ by: Int, _ range: ClosedRange<Int>) -> Int {
        let n = Int(text.trimmingCharacters(in: .whitespaces)) ?? 0
        return min(range.upperBound, max(range.lowerBound, n.addingReportingOverflow(by).overflow ? n : n + by))
    }
}

extension View {
    func scrollsToTop(_ tab: String) -> some View { modifier(ScrollsToTop(tab: tab)) }
    func numberArrows(_ value: Binding<String>, _ range: ClosedRange<Int>, shown: Bool) -> some View {
        modifier(NumberArrows(value: value, range: range, shown: shown))
    }
}
