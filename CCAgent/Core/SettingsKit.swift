import SwiftUI

// The settings-style pages of the PWA (SettingsPage.vue, AdminPage.vue and their sub-pages):
// fs-settings-list rows measured at 428 pt wide. Every row is its own card, 378 pt wide
// (25 pt from the screen's sides), 44 pt or taller, 10 pt apart, radius 24; a 28 pt icon 16
// pt in, the title 16 pt after it at 17 pt, the footer under it at 12 pt in the third text
// colour, the value 17 pt in the row colour on the right.

/// A titled group of rows (f7-block-title + f7-list inset): 16 pt semibold, 35 pt above it
/// (none for the page's first, which sits under the large title), 10 pt to the rows.
struct SSection<Content: View>: View {
    var title: String?
    var first = false
    var footer: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
                    .padding(.horizontal, 36).padding(.bottom, 10)  // F7 block title by an inset list: 16 further in
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 10) { content }
                .padding(.horizontal, 25)
            if let footer, !footer.isEmpty { SBlockFooter(text: footer) }
        }
        .padding(.top, first ? 30 : 35)
    }
}

/// f7-block-footer: 13 pt grey, 10 pt under the list, the page's 20 pt inset.
struct SBlockFooter: View {
    var text: String
    var body: some View {
        // F7's block footer: 14 with lines 1.4 (19.6), as the PWA (measured).
        Text(text).font(.system(size: 14)).lineSpacing(2.9).foregroundStyle(DP.grey)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DP.hInset).padding(.top, 10)
    }
}

/// One settings row. `after` is the grey value on the right; `trailing` a control (a
/// toggle, a pill) after it; `chevron` the list link's arrow. `tap` gets the finger's
/// place on screen, for the glass dropdowns that open there.
struct SRow<Trailing: View>: View {
    var icon: String? = nil
    var title: String
    var footer: String? = nil
    var after: String? = nil
    var chevron = false
    var tint: Color = DP.text
    /// The value gives way to the title and is cut short (the launch command's row);
    /// otherwise it keeps its width and the title wraps, as item-after does.
    var afterShrinks = false
    /// One line cut short with …, as the PWA's item-title does in the watch page's list.
    var oneLine = false
    var tap: ((CGPoint) -> Void)? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let row = HStack(spacing: 0) {
            if let icon { F7(icon, size: 28).foregroundStyle(tint).padding(.trailing, 16) }
            VStack(alignment: .leading, spacing: 3.3) {
                Group {
                    if oneLine { Text(title).lineLimit(1).truncationMode(.tail) }
                    else { Text(title).fixedSize(horizontal: false, vertical: true) }
                }
                .font(.system(size: 17)).foregroundStyle(tint)
                if let footer, !footer.isEmpty {
                    Text(footer).font(.system(size: 12)).foregroundStyle(DP.text3).fixedSize(horizontal: false, vertical: true)
                }
            }
            // The title keeps at least a short word's width: a value longer than the row is cut
            // short with … instead of widening the page (a long agent name in 交給).
            .frame(minWidth: afterShrinks ? nil : 44, alignment: .leading)
            .layoutPriority(afterShrinks ? 1 : 0)
            Spacer(minLength: 12)
            if let after, !after.isEmpty {
                Text(after).font(.system(size: 17)).foregroundStyle(DP.rowText).lineLimit(1).truncationMode(.tail)
                    .layoutPriority(afterShrinks ? 0 : 1)
            }
            trailing
            if chevron { ListChevron().padding(.leading, 12) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .dpCard(DP.radiusCard)
        .accessibilityElement(children: .combine)

        if let tap {
            row.onTapGesture(coordinateSpace: .global) { tap($0) }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { tap(.zero) }
        } else {
            row
        }
    }
}

extension SRow where Trailing == EmptyView {
    init(icon: String? = nil, title: String, footer: String? = nil, after: String? = nil, chevron: Bool = false, tint: Color = DP.text, afterShrinks: Bool = false, oneLine: Bool = false, tap: ((CGPoint) -> Void)? = nil) {
        self.init(icon: icon, title: title, footer: footer, after: after, chevron: chevron, tint: tint, afterShrinks: afterShrinks, oneLine: oneLine, tap: tap) { EmptyView() }
    }
}

/// A row with the PWA's switch on the right; `set` saves and may refuse (the switch then
/// goes back, as the page's catch does).
struct SToggleRow: View {
    var icon: String? = nil
    var title: String
    var footer: String? = nil
    var isOn: Bool
    var enabled = true
    var set: (Bool) -> Void
    var body: some View {
        SRow(icon: icon, title: title, footer: footer) {
            Toggle("", isOn: Binding(get: { isOn }, set: { set($0) }))
                .toggleStyle(DPToggleStyle()).labelsHidden().disabled(!enabled)
                .accessibilityLabel(title)
        }
    }
}

/// A settings page: the large title, the page colour, rows in a scroll view that clears
/// the floating tab bar.
struct SPage<Content: View>: View {
    @Environment(AppState.self) private var app
    var title: String
    var large = true
    /// The tab whose first page it is.
    var tab = ""
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            // As wide as the screen whatever a row asks for, so one long line cannot push
            // every other row sideways; on a computer one column centred at 828.
            // Under an inline title the PWA's page starts 5.5 lower than the system's bar ends
            // (measured on its sub-pages).
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.top, large ? -0.9 : 5.5)
                // Scrolled to the end, the last row stands as high over the tab bar as the PWA's
                // (35 more than before, measured on 管理 and 跨機連線).
                .padding(.bottom, 75)
                .frame(maxWidth: app.wide ? 828 : .infinity, alignment: .leading)
                .containerRelativeFrame(.horizontal, alignment: app.wide ? .center : .leading)
        }
        .scrollsToTop(tab)
        .background(DP.page.ignoresSafeArea())
        .modifier(SPageTitle(title: title, large: large))
    }
}

private struct SPageTitle: ViewModifier {
    let title: String
    let large: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if large { content.largeTitle(title).pinnedSearchBar(true) } else { content.navigationTitle(title).toolbarTitleDisplayMode(.inline) }
    }
}

extension GlassMenuState {
    /// GlassDropdown with a selection: the chosen row carries checkmark_alt, the others an
    /// empty icon, in the order given.
    static func choose(at: CGPoint, _ options: [(value: String, label: String)], selected: String, pick: @escaping (String) -> Void) -> GlassMenuState {
        GlassMenuState(at: at, items: options.map { o in GlassMenuItem(icon: o.value == selected ? "checkmark_alt" : "", label: o.label) { pick(o.value) } })
    }
}

/// f7.dialog.prompt: a title, a line of text, one field, 取消 and 好.
struct PromptRequest: Identifiable {
    let id = UUID()
    var title: String
    var text: String = ""
    var value: String = ""
    var placeholder: String = ""
    var secure = false
    var keyboard: UIKeyboardType = .default
    var ok: (String) -> Void
}

/// f7.dialog.alert / confirm in one: a message, an optional destructive or plain action.
struct ConfirmRequest: Identifiable {
    let id = UUID()
    var title: String
    var text: String = ""
    var action: String? = nil
    var destructive = false
    /// Before cancel: a trailing closure is the OK button's (Swift matches it to the first
    /// closure parameter; with cancel first, every confirm's action ran on Cancel instead).
    var ok: (() -> Void)? = nil
    var cancel: (() -> Void)? = nil
    /// A dialog of its own buttons (f7.dialog.create with buttons), in their order; one
    /// marked cancel is the one a tap outside means.
    var choices: [ConfirmChoice] = []
}

struct ConfirmChoice {
    var label: String
    var cancel = false
    var destructive = false
    var run: () -> Void
}

extension View {
    func promptDialog(_ req: Binding<PromptRequest?>) -> some View { modifier(PromptDialog(req: req)) }
    func confirmDialog(_ req: Binding<ConfirmRequest?>) -> some View {
        alert(req.wrappedValue?.title ?? "", isPresented: Binding(get: { req.wrappedValue != nil }, set: { if !$0 { req.wrappedValue = nil } }), presenting: req.wrappedValue) { r in
            if !r.choices.isEmpty {
                ForEach(Array(r.choices.enumerated()), id: \.offset) { _, c in
                    Button(c.label, role: c.cancel ? .cancel : c.destructive ? .destructive : nil) { c.run() }
                }
            } else if let a = r.action {
                // Cancel on the left, the action on the right, as f7.dialog.confirm lays them out.
                Button(L.t("取消", "Cancel"), role: .cancel) { r.cancel?() }
                if #available(iOS 26.0, *), !r.destructive { Button(a, role: .confirm) { r.ok?() } }
                else { Button(a, role: r.destructive ? .destructive : nil) { r.ok?() } }
            } else {
                Button(L.t("好", "OK"), role: .cancel) { r.ok?() }
            }
        } message: { r in if !r.text.isEmpty { Text(r.text) } }
    }
}

private struct PromptDialog: ViewModifier {
    @Binding var req: PromptRequest?
    @State private var value = ""
    func body(content: Content) -> some View {
        content
            .onChange(of: req?.id) { _, _ in value = req?.value ?? "" }
            .alert(req?.title ?? "", isPresented: Binding(get: { req != nil }, set: { if !$0 { req = nil } }), presenting: req) { r in
                Group {
                    if r.secure { SecureField(r.placeholder, text: $value) } else { TextField(r.placeholder, text: $value).keyboardType(r.keyboard) }
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(L.t("取消", "Cancel"), role: .cancel) {}
                Button(L.t("好", "OK")) { r.ok(value) }
            } message: { r in if !r.text.isEmpty { Text(r.text) } }
    }
}

extension AppState {
    /// f7.toast: one line over the tab bar for 1.8 s.
    func say(_ text: String) {
        toast = text
        let shown = text
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1800))
            if self.toast == shown { withAnimation { self.toast = nil } }
        }
    }
}

/// An API refusal as the server words it.
func errorText(_ e: Error) -> String { (e as? APIError)?.message ?? e.localizedDescription }
