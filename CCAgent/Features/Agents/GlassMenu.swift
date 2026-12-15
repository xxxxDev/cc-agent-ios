import SwiftUI
import UIKit

/// One row of a glass menu.
struct GlassMenuItem: Identifiable {
    let id = UUID()
    var icon = ""
    /// A source's logo in place of the icon (an agent's provider); the chosen one is ringed.
    var source: String? = nil
    var chosen = false
    let label: String
    var danger = false
    let action: () -> Void
}

/// The menu a long press opens (GlassDropdown.vue): no dimming and no lifted row; a
/// 240 pt glass card centred on the finger, 12 pt below it, kept 10 pt inside the
/// screen; 44 pt rows with a 20 pt icon. A tap outside closes it.
struct GlassMenuState {
    var at: CGPoint
    var items: [GlassMenuItem]
}

struct GlassMenuLayer: View {
    @Binding var menu: GlassMenuState?
    @Environment(\.colorScheme) private var scheme
    @State private var shown = false

    var body: some View {
        GeometryReader { geo in
            if let m = menu {
                // 240, or wider for a long label: 60 before the text and 33 after, as GlassDropdown grows.
                let longest = m.items.map { ($0.label as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 17)]).width }.max() ?? 0
                let w: CGFloat = min(geo.size.width - 20, max(240, ceil(longest) + 93)), h = CGFloat(m.items.count) * 44 + 32
                let origin = geo.frame(in: .global).origin
                let x = min(max(10, m.at.x - origin.x - w / 2), geo.size.width - 10 - w)
                let below = m.at.y - origin.y + 12
                let y = below + h > geo.size.height - 10 ? max(10, m.at.y - origin.y - 12 - h) : below
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { close() }
                        .gesture(DragGesture(minimumDistance: 4).onChanged { _ in close() })
                    VStack(spacing: 0) {
                        ForEach(m.items) { it in
                            Button { close(); it.action() } label: {
                                HStack(spacing: 0) {
                                    // An item with no icon keeps the icon's room (GlassDropdown.vue, measured).
                                    if let s = it.source {
                                        SourceIcon(id: s, size: 24, share: 0.24)
                                            // skin.css .source-selected: the page's colour for 2, then a line of 1.
                                            .background { if it.chosen { RoundedRectangle(cornerRadius: 24 * 0.24 + 2, style: .circular).fill(DP.page).padding(-2) } }
                                            .overlay {
                                                if it.chosen { RoundedRectangle(cornerRadius: 24 * 0.24 + 2.5, style: .circular).stroke(DP.accent, lineWidth: 1).padding(-2.5) }
                                            }
                                            .padding(.leading, 8).padding(.trailing, 16)
                                    }
                                    else if it.icon.isEmpty { Color.clear.frame(width: 44, height: 1) }
                                    else { F7(it.icon, size: 20).padding(.leading, 8).padding(.trailing, 16) }
                                    Text(it.label).font(.system(size: 17)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .foregroundStyle(it.danger ? DP.red : DP.text)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(GlassMenuPress())
                            .accessibilityAddTraits(it.chosen ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 16)
                    .frame(width: w)
                    // GlassDropdown's 80 % fill over its blur: the rows under the menu
                    // hardly show. On iOS 26 the same fill sits
                    // inside the native glass, which alone lets them read through.
                    .background { if #available(iOS 26, *) { RoundedRectangle(cornerRadius: 24, style: .continuous).fill(menuFill) } }
                    .nativeGlass(RoundedRectangle(cornerRadius: 24, style: .continuous), fallback: menuFill)
                    .shadow(color: .black.opacity(0.2), radius: 22, y: 15)
                    .scaleEffect(shown ? 1 : 0.85, anchor: .top)
                    .opacity(shown ? 1 : 0)
                    .offset(x: x, y: y)
                    .accessibilityAddTraits(.isModal)
                }
                .onAppear { withAnimation(.spring(duration: 0.25)) { shown = true } }
            }
        }
        .ignoresSafeArea()
    }

    private var menuFill: Color {
        scheme == .dark ? Color(red: 30/255, green: 30/255, blue: 30/255).opacity(0.8) : Color(red: 246/255, green: 246/255, blue: 248/255).opacity(0.9)
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.15)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { menu = nil }
    }
}

struct GlassMenuPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// A button that opens a glass menu under itself, centred on it (GlassDropdown.vue).
struct GlassMenuButton<Label: View>: View {
    @Environment(AppState.self) private var app
    var items: () -> [GlassMenuItem]
    /// Where under the button the menu's point is (the chat's ⋯ sits 6 into it; a group's
    /// terminal button uses its bottom, GroupRoomPage.vue openTerminalMenu).
    var lift: CGFloat = 6
    @ViewBuilder var label: Label
    @State private var frame: CGRect = .zero
    var body: some View {
        Button { app.glassMenu = GlassMenuState(at: CGPoint(x: frame.midX, y: frame.maxY - lift), items: items()) } label: { label }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}

/// A long press that reports where the finger is, in screen points; it cancels the
/// row's tap so the chat does not open under the menu.
struct RightClickAt: UIGestureRecognizerRepresentable {
    var pressed: (CGPoint) -> Void
    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let g = UITapGestureRecognizer()
        g.buttonMaskRequired = .secondary
        g.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
        return g
    }
    func handleUIGestureRecognizerAction(_ g: UITapGestureRecognizer, context: Context) {
        if g.state == .ended { pressed(context.converter.location(in: .global)) }
    }
}

struct LongPressAt: UIGestureRecognizerRepresentable {
    var pressed: (CGPoint) -> Void
    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.5
        g.delegate = context.coordinator
        return g
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func handleUIGestureRecognizerAction(_ g: UILongPressGestureRecognizer, context: Context) {
        if g.state == .began {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            pressed(context.converter.location(in: .global))
        }
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
