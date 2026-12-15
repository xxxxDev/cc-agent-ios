import SwiftUI
import UIKit

/// The PWA's design tokens (src/styles/tokens.css, measured on the running PWA at 428 pt wide).
/// Dark is the default, as in the PWA (theme.js DEFAULT_THEME = 'dark').
enum DP {
    // Colours that follow the mode: (dark, light).
    static let page = Color.mode(0x121212, 0xF2F2F7)
    static let bars = Color.mode(0x121212, 0xF8F8FA)
    static let panel = Color.mode(0x252525, 0xFFFFFF)
    static let accent = Color.mode(0xFFFFFF, 0x000000)
    static let onAccent = Color.mode(0x000000, 0xFFFFFF)
    static let text = Color.mode(0xFFFFFF, 0x111111)
    static let text2 = Color.mode(0xFFFFFF, 0x111111, alpha: 0.6, 0.62)
    static let text3 = Color.mode(0xFFFFFF, 0x111111, alpha: 0.35, 0.42)
    static let rowText = Color.mode(0xFFFFFF, 0x111111, alpha: 0.55, 0.6)
    static let card = Color.mode(0xFFFFFF, 0xFFFFFF, alpha: 0.08, 0.82)
    /// The card laid over the page, as one solid colour (a ring around a badge on a card).
    static let cardSolid = Color.mode(0x262626, 0xFDFDFE)
    static let floating = Color.mode(0x1E1E1E, 0xF6F6F8, alpha: 0.8, 0.9)
    /// The search field (searchbar-input-wrap): #282828 at 86 % dark, white at 97 % light.
    static let searchFill = Color.mode(0x282828, 0xFFFFFF, alpha: 0.862, 0.973)
    static let ring = Color.mode(0xFFFFFF, 0x111111, alpha: 0.4, 0.14)
    static let ringSoft = Color.mode(0xFFFFFF, 0x111111, alpha: 0.2, 0.14)
    static let selected = Color.mode(0xFFFFFF, 0x111111, alpha: 0.14, 0.1)
    static let shadow = Color.mode(0x64646F, 0x3C3C43, alpha: 0.25, 0.2)
    // Chat bubbles (chatPage.css): the user's is black on dark, the agent's the panel grey.
    static let userBubble = Color.mode(0x000000, 0x000000)
    static let userBubbleText = Color.white
    static let agentBubble = Color.mode(0x252525, 0xFFFFFF)
    static let red = Color(hex: 0xFF3B30)
    static let green = Color(hex: 0x34C759)
    static let blue = Color(hex: 0x0A84FF)
    /// blue-accent.css --cc-accent-blue: cards, the working dot.
    static let accentBlue = Color.mode(0x6EA8FF, 0x0866FF)
    static let orange = Color(hex: 0xFF9F0A)
    static let grey = Color(hex: 0x8E8E93)
    /// SlashMenu.vue: the page mixed with 12% of the text colour.
    static let menu = Color.mode(0x2F2F2F, 0xD5D5D9)
    /// toolbar-menu pill and its segmented-highlight (measured in the PWA).
    static let tabBar = Color.mode(0x141414, 0xF8F8FA, alpha: 0.97, 0.985)
    static let tabHighlight = Color.mode(0xFFFFFF, 0x111111, alpha: 0.14, 0.10)
    /// The composer pill (--f7-glass-bg-color).
    static let composer = Color.mode(0x323232, 0xFFFFFF, alpha: 0.5, 0.75)
    /// The quote's name (ReplyQuote.vue).
    /// A link in a reply (MessageList.vue .message-received a).
    static let mdLink = Color.mode(0x58A6FF, 0x0969DA)
    /// A search field's words: 16, 15 under a mouse (skin.css).
    static let searchSize: CGFloat = ProcessInfo.processInfo.isiOSAppOnMac ? 15 : 16
    static let quoteName = Color.mode(0x58A6FF, 0x0A84FF)

    static let radiusCard: CGFloat = 24
    static let radiusControl: CGFloat = 16
    static let control: CGFloat = 44
    static let hInset: CGFloat = 20
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
    static func mode(_ dark: UInt32, _ light: UInt32, alpha da: Double = 1, _ la: Double = 1) -> Color {
        Color(UIColor { t in
            let (h, a) = t.userInterfaceStyle == .dark ? (dark, da) : (light, la)
            return UIColor(red: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
        })
    }
}

/// The PWA's rounded glass card behind a row or a block (--dp-surface-card, --dp-radius-card).
struct CardBackground: ViewModifier {
    var radius: CGFloat = DP.radiusCard
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(DP.card))
    }
}

extension View {
    func dpCard(_ radius: CGFloat = DP.radiusCard) -> some View { modifier(CardBackground(radius: radius)) }
    /// A page on the PWA's page colour.
    func dpPage() -> some View { background(DP.page.ignoresSafeArea()).scrollContentBackground(.hidden) }
    /// The PWA's section label: 13 pt semibold, upper case, secondary.
    func dpSectionLabel() -> some View {
        font(.system(size: 13, weight: .semibold)).textCase(.uppercase).tracking(0.52).foregroundStyle(DP.text2)
    }
}

/// The PWA's round glass navbar button (44 pt, inset ring, soft glow).
struct GlassCircle<Label: View>: View {
    var action: () -> Void
    @ViewBuilder var label: Label
    var body: some View {
        Button(action: action) {
            label.font(.system(size: 20, weight: .regular)).foregroundStyle(DP.text)
                .frame(minWidth: DP.control, minHeight: DP.control)
        }
        .buttonStyle(.plain)
    }
}

/// A settings-style row: icon, title, value or control, chevron when it opens something.
struct DPRow<Trailing: View>: View {
    var icon: String?
    var title: String
    var subtitle: String? = nil
    var chevron = false
    var tint: Color = DP.text
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 14) {
            if let icon { Image(systemName: icon).font(.system(size: 20)).frame(width: 26).foregroundStyle(tint) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 17)).foregroundStyle(tint)
                if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.system(size: 12)).foregroundStyle(DP.text2).lineLimit(4) }
            }
            Spacer(minLength: 8)
            trailing.font(.system(size: 17)).foregroundStyle(DP.text2).lineLimit(1)
            if chevron { Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(DP.text3) }
        }
        .padding(.horizontal, 16).frame(minHeight: 50).padding(.vertical, subtitle == nil ? 0 : 6)
        .contentShape(Rectangle())
        .dpCard(DP.radiusControl + 6)
    }
}

extension DPRow where Trailing == EmptyView {
    init(icon: String?, title: String, subtitle: String? = nil, chevron: Bool = false, tint: Color = DP.text) {
        self.init(icon: icon, title: title, subtitle: subtitle, chevron: chevron, tint: tint) { EmptyView() }
    }
}

/// The PWA's glass ring (--dp-glass-ring as two inset shadows): light on the top-left
/// and bottom-right edges, fading in between.
struct GlassRing<S: InsettableShape>: View {
    let shape: S
    var body: some View {
        shape.strokeBorder(LinearGradient(colors: [DP.ring, DP.ring.opacity(0), DP.ring.opacity(0), DP.ring],
                                          startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            .allowsHitTesting(false)
    }
}

extension View {
    func apply<V: View>(@ViewBuilder _ f: (Self) -> V) -> V { f(self) }
}

extension View {
    /// iOS 26's own Liquid Glass in `shape`. Before iOS 26 the PWA's look: `fallback` over a thin blur with the glass ring.
    @ViewBuilder func nativeGlass<S: InsettableShape>(_ shape: S, fallback: Color, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(shape.fill(fallback).background(.ultraThinMaterial, in: shape))
                .overlay(GlassRing(shape: shape))
        }
    }
}

extension View {
    /// What is under a bottom bar in the PWA: the page's colour from 8 points above the bar down
    /// past the home indicator, so nothing shows under the box (the messages end above it;
    /// measured in the home-screen PWA beside the app).
    func barFade(_ on: Bool = true) -> some View {
        background(alignment: .top) {
            if on {
                DP.page.padding(.top, -8).ignoresSafeArea(.container, edges: .bottom).allowsHitTesting(false)
            }
        }
    }

    /// A navbar button as the PWA draws it (skin.css .navbar a.link): 44 high, round for an icon,
    /// a capsule with 16 at the sides for words; the page's colour under the list tint, the glass
    /// ring and a soft glow; no blur. On iOS 26 its item hides the shared glass.
    func navFace(words: Bool = false) -> some View {
        self.frame(width: words ? nil : 44, height: 44).padding(.horizontal, words ? 16 : 0)
            .background {
                Capsule().fill(DP.page).overlay(Capsule().fill(DP.card))
                    .overlay(GlassRing(shape: Capsule()))
                    .overlay(Capsule().strokeBorder(DP.ring.opacity(0.35), lineWidth: 0.5))
                    .shadow(color: Color.mode(0x64646F, 0x3C3C43, alpha: 0.25, 0.2), radius: 14.5)
            }
            .contentShape(Capsule())
    }
}

extension ToolbarContent {
    /// The item draws its own face (navFace): no shared glass behind it on iOS 26.
    @ToolbarContentBuilder func ownFace() -> some ToolbarContent {
        if #available(iOS 26, *) { self.sharedBackgroundVisibility(.hidden) } else { self }
    }
}

/// Framework7's toggle as the PWA draws it: a 64 × 28 track in the accent colour when on,
/// a 38 × 24 white knob with an inner bevel that stays visible on the white dark-mode track.
struct DPToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    static let off = Color.mode(0xFFFFFF, 0x111111, alpha: 0.22, 0.1)
    func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.spring(duration: 0.25)) { configuration.isOn.toggle() } } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? DP.accent : Self.off)
                Capsule()
                    .fill(Color.white.shadow(.inner(color: .black.opacity(0.22), radius: 2.5)))
                    .overlay(Capsule().strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5))
                    .frame(width: 38, height: 24)
                    .padding(.horizontal, 2)
            }
            .frame(width: 64, height: 28)
            .opacity(enabled ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityElement()
        .accessibilityValue(configuration.isOn ? "1" : "0")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { configuration.isOn.toggle() }
    }
}

/// A bar button's label in the PWA's round face (navFace); dimmed while disabled.
struct NavFaceStyle: ButtonStyle {
    var words = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.navFace(words: words)
            .foregroundStyle(DP.text)
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
    }
}
