import SwiftUI

/// The long-press menu on a bubble (MessageList.vue bubble-menu): the page dims to 50 %,
/// the bubble lifts 3 % from the middle of its own side, two 44 pt glass buttons sit
/// 12 pt under it on that side, 10 pt apart.
struct BubbleMenuLayer: View {
    let row: CGRect
    let bubble: CGRect
    let sent: Bool
    let content: AnyView
    let buttons: [(String, String, () -> Void)]
    /// The composer's top and the bar's bottom on screen (bubbleGestures.js floor, ceiling).
    var floor: CGFloat? = nil
    var ceiling: CGFloat = 100
    let close: () -> Void
    @State private var shown = false

    var body: some View {
        GeometryReader { geo in
            let o = geo.frame(in: .global).origin
            let lift: CGFloat = 1.03
            let ox = sent ? bubble.maxX : bubble.minX, oy = bubble.midY
            let bottom = oy + (bubble.maxY - oy) * lift
            let width = CGFloat(buttons.count) * 44 + CGFloat(buttons.count - 1) * 10
            let left = sent ? ox + (bubble.maxX - ox) * lift - width : ox + (bubble.minX - ox) * lift
            // Under the bubble when it fits above the composer, or when above would run under
            // the bar; otherwise above the message (bubbleGestures.js menuStyle).
            let below = bottom + 12
            let blockTop = oy + (row.minY - oy) * lift
            let above = blockTop - 12 - 44
            let fl = (floor ?? (geo.size.height + o.y - 84)) - 8, ceil = max(8, ceiling + 8)
            let under = below + 44 <= fl || above < ceil
            let top = under ? min(below, fl - 44) : above
            ZStack(alignment: .topLeading) {
                Color.black.opacity(shown ? 0.5 : 0)
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                content
                    .frame(width: row.width, height: row.height)
                    .scaleEffect(shown ? lift : 1, anchor: UnitPoint(x: (ox - row.minX) / max(1, row.width), y: (oy - row.minY) / max(1, row.height)))
                    .offset(x: row.minX - o.x, y: row.minY - o.y)
                    .allowsHitTesting(false)
                HStack(spacing: 10) {
                    ForEach(Array(buttons.enumerated()), id: \.offset) { i, b in
                        Button { dismiss(); b.2() } label: {
                            F7(b.0, size: 20).foregroundStyle(DP.text)
                                .frame(width: 44, height: 44)
                                .nativeGlass(Circle(), fallback: DP.composer, interactive: true)
                        }
                        .buttonStyle(GlassMenuPress())
                        .accessibilityLabel(b.1)
                        .opacity(shown ? 1 : 0)
                        .offset(y: shown ? 0 : -6)
                        .animation(.spring(duration: 0.28).delay(0.04 + Double(i) * 0.04), value: shown)
                    }
                }
                .offset(x: left - o.x, y: top - o.y)
            }
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(.spring(duration: 0.26)) { shown = true } }
    }

    private func dismiss() {
        withAnimation(.easeOut(duration: 0.2)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { close() }
    }
}
