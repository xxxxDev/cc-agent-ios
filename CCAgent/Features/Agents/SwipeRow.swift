import SwiftUI
import UIKit

/// A pan that only starts when the finger moves sideways, so the list still scrolls.
struct SidewaysPan: UIGestureRecognizerRepresentable {
    /// Two fingers swept sideways on a trackpad move it too, as a finger does (trackpadSwipe.js:
    /// the list rows with swipe buttons).
    var trackpad = false
    var changed: (CGFloat) -> Void
    var ended: (CGFloat, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        if trackpad { g.allowedScrollTypesMask = .continuous }
        g.delegate = context.coordinator
        return g
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let x = g.translation(in: g.view).x
        switch g.state {
        case .changed: changed(x)
        case .ended, .cancelled, .failed: ended(x, g.velocity(in: g.view).x)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let p = g as? UIPanGestureRecognizer else { return false }
            let v = p.velocity(in: p.view)
            return abs(v.x) > abs(v.y) * 1.2
        }
    }
}

/// A round swipe button (ChatListPage.vue:176-182): a 44 pt coloured circle, 19 pt icon.
struct SwipeButton: Identifiable {
    let id = UUID()
    let icon: String
    let color: Color
    let label: String
    let action: () -> Void
}

/// A row that opens to the left on a swipe, showing round buttons beside the card.
struct SwipeRow<Content: View>: View {
    let id: String
    @Binding var open: String?
    var enabled = true
    let buttons: [SwipeButton]
    @ViewBuilder var content: Content
    @State private var drag: CGFloat = 0

    private var width: CGFloat { CGFloat(buttons.count) * 44 + CGFloat(max(0, buttons.count - 1)) * 10 + 20 }
    private var offset: CGFloat {
        let base: CGFloat = open == id ? -width : 0
        return min(0, max(-width - 30, base + drag))
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if offset < 0 {
                HStack(spacing: 10) {
                    ForEach(buttons) { b in
                        Button { withAnimation(.snappy) { open = nil }; b.action() } label: {
                            F7(b.icon, size: 19).foregroundStyle(.white)
                                .frame(width: 44, height: 44).background(Circle().fill(b.color))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(b.label)
                    }
                }
                .padding(.leading, 6).padding(.trailing, 14)
                .opacity(min(1, Double(-offset / width)))
            }
            content
                .offset(x: offset)
        }
        .gesture(SidewaysPan(trackpad: true, changed: { x in if enabled { drag = x } }, ended: { x, v in
            guard enabled else { return }
            let base: CGFloat = open == id ? -width : 0
            let end = base + x
            withAnimation(.snappy) {
                drag = 0
                open = (end < -width / 2 || v < -500) && v < 400 ? id : (open == id ? nil : open)
            }
        }))
        .accessibilityActions {
            ForEach(buttons) { b in Button(b.label, action: b.action) }
        }
    }
}
