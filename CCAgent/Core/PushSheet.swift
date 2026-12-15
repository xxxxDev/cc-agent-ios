import SwiftUI
import UIKit

/// The PWA's pushed popup on a phone (Framework7 popup push with sheet-swipe, skin.css): the
/// sheet stands 53 below the safe area's top with 32 corners and a grab handle, the page behind
/// steps back (scaled, top at 89, lightened in dark mode) over black, and a pull down on the
/// sheet's top closes it. The system's sheet could not stand there: at that height iOS 26
/// floats it with margins. Measured beside the home-screen PWA.
/// A computer or a Mac keeps the system's sheet.
enum PushSheet {
    static let belowSafeTop: CGFloat = 53
    static let behindTop: CGFloat = 89
    static let behindScale: CGFloat = 0.883
    static let radius: CGFloat = 32
    static let duration = 0.4
    static var used: Bool { UIDevice.current.userInterfaceIdiom == .phone && !ProcessInfo.processInfo.isiOSAppOnMac }
}

/// How many pushed sheets are open: the root steps back while any is.
@MainActor @Observable final class PushSheetStack {
    static let shared = PushSheetStack()
    var open = 0
}

extension EnvironmentValues {
    /// Set inside a pushed sheet: closes it with its slide (PanelDismiss calls it).
    @Entry var closeSheet: (() -> Void)? = nil
}

/// Set by a pushed sheet's content that must not close on a pull (unsaved changes).
struct PushSheetLocked: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// What the open sheet asks when pulled down with unsaved changes.
@MainActor final class PushSheetGuard { var ask: (() -> Void)? }
extension EnvironmentValues { @Entry var pushGuard: PushSheetGuard? = nil }
private struct PushAsk: ViewModifier {
    @Environment(\.pushGuard) private var guardian
    let ask: (() -> Void)?
    func body(content: Content) -> some View {
        content.onAppear { guardian?.ask = ask }
    }
}

extension View {
    func pushSheet<C: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> C) -> some View {
        modifier(PushSheetModifier(isPresented: isPresented, onDismiss: onDismiss, sheet: content))
    }

    func pushSheet<Item: Identifiable, C: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> C) -> some View {
        modifier(PushSheetItemModifier(item: item, onDismiss: onDismiss, sheet: content))
    }

    /// As interactiveDismissDisabled, for a pushed sheet (and the system's).
    /// With unsaved changes a pull springs back and asks (sheetSwipe.js guardSheet).
    func pushDismissDisabled(_ locked: Bool, ask: (() -> Void)? = nil) -> some View {
        preference(key: PushSheetLocked.self, value: locked).interactiveDismissDisabled(locked)
            .modifier(PushAsk(ask: ask))
    }

    /// A form sheet with something to lose: a pull, as its ✕, asks before it goes.
    func discardGuard(_ dirty: Bool, ask: Binding<Bool>, discard: @escaping () -> Void) -> some View {
        pushDismissDisabled(dirty) { ask.wrappedValue = true }
            .alert(L.t("有未保存的修改，要放棄嗎？", "There are unsaved changes. Discard them?"), isPresented: ask) {
                Button(L.t("繼續編輯", "Keep editing"), role: .cancel) {}
                Button(L.t("放棄修改", "Discard"), role: .destructive) { discard() }
            }
    }

    /// The root under pushed sheets: steps back while one is open.
    func pushSheetRoot() -> some View { modifier(PushSheetRoot()) }
}

private struct PushSheetRoot: ViewModifier {
    @State private var stack = PushSheetStack.shared
    @Environment(\.colorScheme) private var scheme
    /// The page is cut to its frame only while it steps back (and until it is back): cut
    /// always, the page lost its colour under the status bar, which showed black.
    @State private var clipped = false
    func body(content: Content) -> some View {
        let on = stack.open > 0
        GeometryReader { g in
            let top = g.safeAreaInsets.top
            content
                .overlay { if on && scheme == .dark { Color.white.opacity(0.1).ignoresSafeArea().allowsHitTesting(false) } }
                // One clip always (an if here changed the page's identity and dropped the open
                // chat); with no sheet it reaches far past the page, so nothing is cut.
                .clipShape(RoundedRectangle(cornerRadius: on ? PushSheet.radius : 0, style: .continuous).inset(by: clipped ? 0 : -2000))
                .scaleEffect(on ? PushSheet.behindScale : 1, anchor: .top)
                .offset(y: on ? PushSheet.behindTop - top : 0)
                .background {
                    // Black round the page, the page's colour under the status bar (as the PWA).
                    if clipped {
                        VStack(spacing: 0) { DP.page.frame(height: top); Color.black }.ignoresSafeArea()
                    }
                }
        }
        .animation(.easeInOut(duration: PushSheet.duration), value: on)
        .onChange(of: on) { _, now in
            if now { clipped = true }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + PushSheet.duration + 0.05) { if stack.open == 0 { clipped = false } } }
        }
    }
}


private struct PushSheetModifier<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    var onDismiss: (() -> Void)?
    let sheet: () -> Sheet
    @State private var cover = false
    @State private var closing = false

    func body(content: Content) -> some View {
        if PushSheet.used {
            content
                .fullScreenCover(isPresented: $cover, onDismiss: { onDismiss?() }) {
                    PushPanel(closing: $closing, finish: finish) { sheet() }
                        .presentationBackground(.clear)
                        // Esc on a keyboard took the cover away past its own closing (Framework7's sheets do not close on it).
                        .interactiveDismissDisabled()
                }
                .onChange(of: isPresented, initial: true) { _, on in
                    if on && !cover { closing = false; withoutAnimation { cover = true } }
                    // Asked again while it slides away: it comes back instead of being lost.
                    else if on && closing { closing = false }
                    if !on && cover { closing = true }
                }
                // Closed from inside (✕, a pull): the binding goes false at once, so asking
                // again during the slide is seen.
                .onChange(of: closing) { _, c in if c && isPresented { isPresented = false } }
        } else {
            content.sheet(isPresented: $isPresented, onDismiss: onDismiss, content: sheet)
        }
    }

    private func finish() {
        guard closing else { return }  // asked again meanwhile
        withoutAnimation { cover = false }
        if isPresented { isPresented = false }
        closing = false
    }
}

private struct PushSheetItemModifier<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    var onDismiss: (() -> Void)?
    let sheet: (Item) -> Sheet
    @State private var shown: Item?
    @State private var closing = false

    func body(content: Content) -> some View {
        if PushSheet.used {
            content
                .fullScreenCover(item: $shown, onDismiss: { onDismiss?() }) { i in
                    PushPanel(closing: $closing, finish: finish) { sheet(i) }
                        .presentationBackground(.clear)
                        // Esc on a keyboard took the cover away past its own closing (Framework7's sheets do not close on it).
                        .interactiveDismissDisabled()
                }
                .onChange(of: item?.id, initial: true) { _, id in
                    if let item, shown?.id != item.id { closing = false; withoutAnimation { shown = item } }
                    else if item != nil && closing { closing = false }
                    if id == nil && shown != nil { closing = true }
                }
                .onChange(of: closing) { _, c in if c && item != nil { item = nil } }
        } else {
            content.sheet(item: $item, onDismiss: onDismiss, content: sheet)
        }
    }

    private func finish() {
        guard closing else { return }  // asked again meanwhile
        withoutAnimation { shown = nil }
        if item != nil { item = nil }
        closing = false
    }
}

@MainActor private func withoutAnimation(_ change: () -> Void) {
    var t = Transaction(); t.disablesAnimations = true
    withTransaction(t, change)
}

/// The sheet itself: slides up on appearing, down on closing, follows a pull on its top.
private struct PushPanel<Content: View>: View {
    @Binding var closing: Bool
    let finish: () -> Void
    @ViewBuilder var content: Content
    @State private var stack = PushSheetStack.shared
    @State private var shown = false
    @State private var pull: CGFloat = 0
    @State private var locked = false
    @State private var guardian = PushSheetGuard()
    @State private var counted = false

    var body: some View {
        GeometryReader { g in
            // The reader stands in the safe area: its top is the safe area's.
            let travel = g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom
            ZStack(alignment: .top) {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                content
                    .environment(\.closeSheet) { close() }
                    .environment(\.pushGuard, guardian)
                    .onPreferenceChange(PushSheetLocked.self) { v in Task { @MainActor in locked = v } }
                    // The bar's buttons 20 below the sheet's top, as the PWA's sheet navbar.
                    .padding(.top, 11)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // Round top corners; the content still scrolls on under the home indicator.
                    .mask {
                        UnevenRoundedRectangle(topLeadingRadius: PushSheet.radius, topTrailingRadius: PushSheet.radius, style: .continuous)
                            .ignoresSafeArea(.container, edges: .bottom)
                    }
                    // The face runs on under the home indicator; the content keeps its safe area.
                    .background {
                        UnevenRoundedRectangle(topLeadingRadius: PushSheet.radius, topTrailingRadius: PushSheet.radius, style: .continuous)
                            .fill(DP.page).ignoresSafeArea(.container, edges: .bottom)
                    }
                    .overlay(alignment: .top) {
                        // The grab handle (skin.css .sheet-grabber), and the pull zone over the bar.
                        ZStack(alignment: .top) {
                            Color.clear.frame(height: 22).contentShape(Rectangle())
                            Capsule().fill(DP.text3.opacity(0.45)).frame(width: 36, height: 5).padding(.top, 5)
                        }
                        .gesture(pullGesture(travel))
                        .accessibilityHidden(true)
                    }
                    .padding(.top, PushSheet.belowSafeTop)
                    .offset(y: (shown ? 0 : travel) + max(0, pull))
            }
        }
        .onAppear {
            if !counted { counted = true; withAnimation(.easeInOut(duration: PushSheet.duration)) { stack.open += 1 } }
            withAnimation(.easeInOut(duration: PushSheet.duration)) { shown = true }
        }
        .onChange(of: closing) { _, c in
            if c { close() }
            // Asked again while sliding away: back up.
            else if !shown {
                withAnimation(.easeInOut(duration: PushSheet.duration)) {
                    shown = true
                    if !counted { counted = true; stack.open += 1 }
                }
            }
        }
        .onDisappear { if counted { counted = false; withAnimation(.easeInOut(duration: PushSheet.duration)) { stack.open = max(0, stack.open - 1) } } }
    }

    private func close() {
        guard shown else { return }
        if !closing { closing = true }  // the modifier hears of it, and may call it back
        withAnimation(.easeInOut(duration: PushSheet.duration)) {
            shown = false; pull = 0
            if counted { counted = false; stack.open = max(0, stack.open - 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + PushSheet.duration) { finish() }
    }

    private func pullGesture(_ travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in pull = locked ? min(40, v.translation.height / 3) : v.translation.height }
            .onEnded { v in
                if !locked && (v.translation.height > 120 || v.predictedEndTranslation.height > 300) { close() }
                else {
                    withAnimation(.snappy) { pull = 0 }
                    if locked, v.translation.height > 120 || v.predictedEndTranslation.height > 300 { guardian.ask?() }
                }
            }
    }
}
