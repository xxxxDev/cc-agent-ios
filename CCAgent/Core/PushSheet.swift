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

/// How many pushed sheets are open: the page behind steps back while any is.
@MainActor @Observable final class PushSheetStack {
    static let shared = PushSheetStack()
    private(set) var open = 0

    func opened(over window: UIWindow?) {
        open += 1
        if open == 1 { PageBehind.stepBack(in: window) }
    }
    func closed() {
        open = max(0, open - 1)
        if open == 0 { PageBehind.comeForward() }
    }
}

/// Moves a layer on screen only: its own place never changes. Moved for real (an offset, a
/// scale), the page and the sheet were laid out again on every frame, since a page that stands
/// lower has other safe areas: the slide stuttered, and now and then the page came back without
/// its safe area, its bar under the status bar. An animation is also run by the system's render
/// server, so work in the app does not hold it up.
@MainActor private enum Shift {
    static func move(_ layer: CALayer, from: CATransform3D? = nil, to t: CATransform3D, animated: Bool = true, done: (() -> Void)? = nil) {
        let start = from ?? (animated ? (layer.presentation() ?? layer).transform : t)
        run("transform", on: layer, from: NSValue(caTransform3D: start), to: NSValue(caTransform3D: t), animated: animated, done: done)
    }
    static func run(_ path: String, on layer: CALayer, from: Any, to: Any, animated: Bool = true, done: (() -> Void)? = nil) {
        let a = CABasicAnimation(keyPath: path)
        a.fromValue = from
        a.toValue = to
        a.duration = animated ? PushSheet.duration : 0.001
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // It stays where it was moved to until the next move, or `drop`.
        a.fillMode = .both
        a.isRemovedOnCompletion = false
        CATransaction.begin()
        if let done { CATransaction.setCompletionBlock(done) }
        layer.add(a, forKey: "cca.push." + path)
        CATransaction.commit()
    }
    static func holds(_ layer: CALayer) -> Bool { layer.animation(forKey: "cca.push.transform") != nil }
    static func drop(_ layer: CALayer) { layer.removeAnimation(forKey: "cca.push.transform") }
}

/// The page behind an open sheet: scaled, its top at 89, lightened in dark mode, over black. This
/// view is the black, with the page's colour under the status bar (as the PWA); it stands below
/// the page.
@MainActor private final class PageBehind: UIView {
    /// In the page itself, so it tells when the page is put on the screen again.
    private final class Light: UIView {
        weak var owner: PageBehind?
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { owner?.hold() } }
    }
    private static var now: PageBehind?
    private weak var page: UIView?
    private let strip = UIView()
    private let light = Light()
    private let cut = CALayer()
    private var back = false
    private var moves = 0

    static func stepBack(in window: UIWindow?) {
        if let now { now.set(back: true); return }  // on its way forward: it turns round
        let key = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let page = (window ?? key)?.rootViewController?.view, let holder = page.superview else { return }
        let b = PageBehind(page: page)
        b.frame = holder.bounds
        b.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.insertSubview(b, belowSubview: page)
        now = b
        b.layoutIfNeeded()
        b.set(back: true)
    }
    static func comeForward() { now?.set(back: false) }

    private init(page: UIView) {
        self.page = page
        super.init(frame: .zero)
        backgroundColor = .black
        strip.backgroundColor = UIColor(DP.page)
        addSubview(strip)
        light.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.1) : .clear }
        light.isUserInteractionEnabled = false
        light.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        light.frame = page.bounds
        light.layer.zPosition = 10_000
        light.alpha = 0
        page.addSubview(light)
        light.owner = self
        cut.backgroundColor = UIColor.black.cgColor
        cut.cornerCurve = .continuous
        page.layer.mask = cut
        NotificationCenter.default.addObserver(self, selector: #selector(hold), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { nil }

    private var top: CGFloat { window?.safeAreaInsets.top ?? 0 }

    override func layoutSubviews() {
        super.layoutSubviews()
        strip.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top)
        guard let page else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cut.frame = CGRect(x: 0, y: top, width: page.bounds.width, height: page.bounds.height - top)
        CATransaction.commit()
        if back { Shift.move(page.layer, to: steppedBack(page), animated: false) }  // the phone was turned
    }
    /// A layer taken off the screen (the camera over it, another app) can lose its animations, and
    /// the page may be put back on its own.
    override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { hold() } }
    @objc private func hold() {
        guard back, let page else { return }
        if let holder = page.superview, superview !== holder || (holder.subviews.firstIndex(of: self) ?? 0) > (holder.subviews.firstIndex(of: page) ?? 0) {
            holder.insertSubview(self, belowSubview: page)
        }
        guard !Shift.holds(page.layer) else { return }
        Shift.move(page.layer, to: steppedBack(page), animated: false)
        Shift.run("cornerRadius", on: cut, from: PushSheet.radius, to: PushSheet.radius, animated: false)
    }

    /// Scaled, with what stands at the safe area's top at 89. A layer scales round its middle.
    private func steppedBack(_ page: UIView) -> CATransform3D {
        let s = PushSheet.behindScale, middle = page.bounds.midY
        return CATransform3DScale(CATransform3DMakeTranslation(0, PushSheet.behindTop - middle - (top - middle) * s, 0), s, s, 1)
    }

    private func set(back on: Bool) {
        guard let page else { remove(); return }
        back = on
        moves += 1
        let move = moves
        Shift.run("cornerRadius", on: cut, from: (cut.presentation() ?? cut).cornerRadius, to: on ? PushSheet.radius : 0)
        UIView.animate(withDuration: PushSheet.duration, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) { self.light.alpha = on ? 1 : 0 }
        Shift.move(page.layer, to: on ? steppedBack(page) : CATransform3DIdentity) { [weak self] in
            // The move before is told it is over as this one takes its place: only the last one ends it.
            if let self, !self.back, self.moves == move { self.remove() }
        }
    }

    private func remove() {
        if let page { page.layer.mask = nil; Shift.drop(page.layer) }
        light.removeFromSuperview()
        removeFromSuperview()
        if Self.now === self { Self.now = nil }
    }
}

/// The sheet's own view, moved the same way as the page behind.
@MainActor private final class SheetSlide {
    private weak var view: UIView?
    var window: UIWindow? { view?.window }
    private var below: CATransform3D { CATransform3DMakeTranslation(0, view?.bounds.height ?? 0, 0) }

    /// The sheet is in its window and not drawn yet: it comes up from below the screen.
    func enter(_ probe: UIView) {
        guard view == nil else { return }
        var r: UIResponder? = probe
        while let n = r, !(n is UIViewController) { r = n.next }
        guard var c = r as? UIViewController else { return }
        while let p = c.parent { c = p }
        view = c.view
        c.view.frame = probe.window?.bounds ?? c.view.frame
        Shift.move(c.view.layer, from: below, to: CATransform3DIdentity)
    }
    func up() {
        guard let view else { return }
        Shift.move(view.layer, to: CATransform3DIdentity)
    }
    func down(_ done: @escaping () -> Void) {
        guard let view else { done(); return }
        Shift.move(view.layer, to: below, done: done)
    }
    func pull(_ y: CGFloat) {
        guard let view else { return }
        Shift.move(view.layer, to: CATransform3DMakeTranslation(0, max(0, y), 0), animated: false)
    }
}

/// Tells when it is in a window: the sheet's view can be found from it.
private struct SheetProbe: UIViewRepresentable {
    let slide: SheetSlide
    final class Probe: UIView {
        weak var slide: SheetSlide?
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { slide?.enter(self) } }
    }
    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.slide = slide
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: Probe, context: Context) {}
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
        // `closing` stays true until it opens again: cleared here, the panel on its way out took
        // it for "asked again" and the page behind stepped back a second time.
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
        if item != nil { item = nil }  // `closing` stays true, as above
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
    @State private var appeared = false
    @State private var slide = SheetSlide()
    @State private var locked = false
    @State private var guardian = PushSheetGuard()
    @State private var counted = false

    var body: some View {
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
                    .gesture(pullGesture)
                    .accessibilityHidden(true)
                }
                .padding(.top, PushSheet.belowSafeTop)
        }
        .background { SheetProbe(slide: slide) }
        .onAppear {
            // Again after something full screen over the sheet: counted again, nothing else.
            guard !appeared else { if shown { count() }; return }
            appeared = true
            shown = true
            count()
            if closing { close() }  // asked to close before it was there
        }
        .onChange(of: closing) { _, c in
            if c { close() }
            // Asked again while sliding away: back up.
            else if !shown { shown = true; slide.up(); count() }
        }
        .onDisappear { uncount() }
    }

    private func count() { if !counted { counted = true; stack.opened(over: slide.window) } }
    private func uncount() { if counted { counted = false; stack.closed() } }

    private func close() {
        guard shown else { return }
        shown = false
        if !closing { closing = true }  // the modifier hears of it, and may call it back
        slide.down { if !shown { finish() } }
        uncount()
    }

    private var pullGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in if shown { slide.pull(locked ? min(40, v.translation.height / 3) : v.translation.height) } }
            .onEnded { v in
                if !locked && (v.translation.height > 120 || v.predictedEndTranslation.height > 300) { close() }
                else {
                    if shown { slide.up() }
                    if locked, v.translation.height > 120 || v.predictedEndTranslation.height > 300 { guardian.ask?() }
                }
            }
    }
}
