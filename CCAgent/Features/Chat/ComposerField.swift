import SwiftUI
import UIKit

/// The message box's text (ChatComposer.vue chat-editor). A text view of its own, because a
/// name picked with @ shows as a blue capsule inside the text (.mention-capsule and
/// ::highlight(cc-mention)), and the @ menu follows the caret, neither of which a TextField can.
struct ComposerField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    /// Where the caret is, in UTF-16 units; nil until it has been in the box.
    @Binding var caret: Int?
    /// Where to put the caret once the text has been set from here (a picked name).
    @Binding var moveTo: Int?
    var names: [String]
    var placeholder: String
    /// A menu is over the box: it takes ↑ ↓ Tab and Escape.
    var menuOpen: Bool
    var takesEscape = false
    /// A picture or file pasted (the copied thing is not text); nil takes none.
    var onPaste: (() -> Void)? = nil
    /// A hardware key; true when it was used.
    var onKey: (ComposerKey) -> Bool

    /// The capsule spreads 3 pt around the name, so the text keeps that much from the edges.
    static let side: CGFloat = 4
    static let above: CGFloat = 9

    func makeUIView(context: Context) -> ComposerTextView {
        // The designated init: UITextView's convenience ones leave a subclass's own properties unset.
        let v = ComposerTextView(frame: .zero, textContainer: nil)
        v.delegate = context.coordinator
        v.backgroundColor = .clear
        v.font = .systemFont(ofSize: 17)
        v.adjustsFontForContentSizeCategory = false
        v.textContainerInset = UIEdgeInsets(top: Self.above, left: Self.side, bottom: Self.above, right: Self.side)
        v.textContainer.lineFragmentPadding = 0
        v.showsVerticalScrollIndicator = false
        v.alwaysBounceVertical = false
        v.accessibilityIdentifier = "composer.text"
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.placeholderLabel.font = .systemFont(ofSize: 17)
        v.textColor = UIColor(DP.text)
        return v
    }

    func updateUIView(_ v: ComposerTextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.updating = true
        defer { c.updating = false }
        v.onKey = onKey
        v.menuOpen = menuOpen
        v.takesEscape = takesEscape
        v.onPasteFiles = onPaste
        v.placeholderLabel.text = placeholder
        v.placeholderLabel.textColor = UIColor(DP.text3)
        v.accessibilityLabel = placeholder
        if v.text != text {
            if v.markedTextRange != nil { v.unmarkText() }
            v.text = text
            let end = (text as NSString).length
            v.selectedRange = NSRange(location: min(moveTo ?? end, end), length: 0)
            let to = v.selectedRange.location
            DispatchQueue.main.async { caret = to; moveTo = nil }
        } else if let to = moveTo {
            // The name picked was already there: only the caret moves.
            v.selectedRange = NSRange(location: min(to, (text as NSString).length), length: 0)
            DispatchQueue.main.async { caret = to; moveTo = nil }
        }
        v.names = names
        v.mark()
        v.placeholderLabel.isHidden = !v.text.isEmpty
    }

    /// As tall as its lines, up to the PWA's min(30vh, 208px), then it scrolls.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView v: ComposerTextView, context: Context) -> CGSize? {
        guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
        let full = v.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
        let cap = min((v.window?.windowScene?.screen.bounds.height ?? 800) * 0.3, 208)
        // Whole points: short of its content by a part of one, the text inside could be scrolled.
        let h = min(max(full, 2 * Self.above + (v.font?.lineHeight ?? 20)).rounded(.up), cap)
        return CGSize(width: w, height: h)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerField
        var updating = false
        init(_ p: ComposerField) { parent = p }

        func textViewDidChange(_ tv: UITextView) {
            guard !updating, let v = tv as? ComposerTextView else { return }
            v.placeholderLabel.isHidden = !v.text.isEmpty
            if v.selectedRange.length == 0 { parent.caret = v.selectedRange.location }
            parent.text = v.text
            v.mark()
        }
        func textViewDidChangeSelection(_ tv: UITextView) {
            guard !updating else { return }
            // With a stretch selected, where it was (mentionMenu.js readCaret).
            if tv.selectedRange.length == 0, parent.caret != tv.selectedRange.location { parent.caret = tv.selectedRange.location }
            (tv as? ComposerTextView)?.resetTyping()
        }
        func textViewDidBeginEditing(_ tv: UITextView) { parent.focused = true }
        func textViewDidEndEditing(_ tv: UITextView) { parent.focused = false }
    }
}

enum ComposerKey { case up, down, enter, tab, escape }

final class ComposerTextView: UITextView {
    var names: [String] = []
    var menuOpen = false
    /// Something without a menu to close with Escape: a reply.
    var takesEscape = false
    var onKey: ((ComposerKey) -> Bool)?
    var onPasteFiles: (() -> Void)?

    /// A copied picture or file is pasted as an attachment. Text copied from an office document
    /// also carries a picture of itself: there the text is meant (attachmentDrafts.js pasteFiles).
    /// Only the kinds are read here, which asks nothing.
    private var pastesFiles: Bool {
        let p = UIPasteboard.general
        guard onPasteFiles != nil, p.hasImages || p.contains(pasteboardTypes: ["public.file-url", "public.movie", "com.adobe.pdf"]) else { return false }
        return !(p.hasStrings && p.contains(pasteboardTypes: ["public.html", "public.rtf"]))
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), pastesFiles { return true }
        return super.canPerformAction(action, withSender: sender)
    }
    override func paste(_ sender: Any?) {
        if pastesFiles { onPasteFiles?() } else { super.paste(sender) }
    }

    let placeholderLabel = UILabel()
    private var capsules: [UIView] = []
    private var marked: [NSRange] = []
    /// Something is blue in the text as it stands.
    private var painted = false

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if placeholderLabel.superview == nil {
            placeholderLabel.isAccessibilityElement = false
            addSubview(placeholderLabel)
        }
    }

    // MARK: names

    private var base: [NSAttributedString.Key: Any] {
        [.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor(DP.text)]
    }
    /// What is typed next to a name stays plain.
    func resetTyping() { if markedTextRange == nil { typingAttributes = base } }

    /// The names in blue, #4da3ff. Left alone while an input method is composing a word:
    /// a change to the text's attributes then would end it.
    func mark() {
        let found = MentionNames.ranges(in: text, names: names)
        // Nothing blue now or before: the text is not touched at all.
        let plain = found.isEmpty && !painted
        if markedTextRange == nil { typingAttributes = base }
        marked = found
        if markedTextRange == nil, !plain {
            let all = NSRange(location: 0, length: textStorage.length)
            let selection = selectedRange
            textStorage.beginEditing()
            textStorage.setAttributes(base, range: all)
            for r in found { textStorage.addAttribute(.foregroundColor, value: UIColor(red: 77 / 255, green: 163 / 255, blue: 1, alpha: 1), range: r) }
            textStorage.endEditing()
            painted = !found.isEmpty
            if selectedRange != selection { selectedRange = selection }
            typingAttributes = base
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // All of it shows: not left scrolled by a line that had no room until now.
        if contentOffset.y != 0, contentSize.height <= bounds.height + 1, !isTracking { contentOffset.y = 0 }
        let inset = textContainerInset
        placeholderLabel.frame = CGRect(x: inset.left, y: inset.top, width: max(0, bounds.width - inset.left - inset.right), height: font?.lineHeight ?? 20)
        placeCapsules()
    }

    /// One capsule per line a name takes, behind the text: the line's 17 pt height and 3 more
    /// on every side (box-shadow 0 0 0 3px).
    private func placeCapsules() {
        var frames: [CGRect] = []
        let h = UIFont.systemFont(ofSize: 17).lineHeight + 6
        for r in marked {
            guard let s = position(from: beginningOfDocument, offset: r.location), let e = position(from: s, offset: r.length),
                  let range = textRange(from: s, to: e) else { continue }
            for sel in selectionRects(for: range) where sel.rect.width > 0.5 && sel.rect.width.isFinite {
                frames.append(CGRect(x: sel.rect.minX - 3, y: sel.rect.midY - h / 2, width: sel.rect.width + 6, height: h))
            }
        }
        while capsules.count > frames.count { capsules.removeLast().removeFromSuperview() }
        while capsules.count < frames.count {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.backgroundColor = UIColor(red: 10 / 255, green: 132 / 255, blue: 1, alpha: 0.22)
            insertSubview(v, at: 0)
            capsules.append(v)
        }
        for (v, f) in zip(capsules, frames) {
            v.frame = f
            v.layer.cornerRadius = f.height / 2
        }
    }

    // MARK: a hardware keyboard

    /// Enter sends and the menus take the arrows, Tab and Escape (chatKeyboard.js); with Shift,
    /// ⌥, ⌘ or ⌃ Enter stays a new line. Nothing while a word is being composed (Zhuyin,
    /// Pinyin): those keys are then the input method's.
    override var keyCommands: [UIKeyCommand]? {
        guard markedTextRange == nil else { return super.keyCommands }
        var out = [command("\r")]
        if menuOpen { out += [command("\t"), command(UIKeyCommand.inputUpArrow), command(UIKeyCommand.inputDownArrow)] }
        if menuOpen || takesEscape { out.append(command(UIKeyCommand.inputEscape)) }
        return out + (super.keyCommands ?? [])
    }
    private func command(_ input: String) -> UIKeyCommand {
        let c = UIKeyCommand(input: input, modifierFlags: [], action: #selector(pressed(_:)))
        c.wantsPriorityOverSystemBehavior = true
        return c
    }
    @objc private func pressed(_ c: UIKeyCommand) {
        let k: ComposerKey
        switch c.input {
        case "\t": k = .tab
        case UIKeyCommand.inputUpArrow: k = .up
        case UIKeyCommand.inputDownArrow: k = .down
        case UIKeyCommand.inputEscape: k = .escape
        default: k = .enter
        }
        _ = onKey?(k)
    }
}

/// ChatComposer.vue namesAt: the picked names in the text, the longest first, whole only
/// (not followed by a letter, a digit, _ or -).
enum MentionNames {
    static func ranges(in text: String, names: [String]) -> [NSRange] {
        let list = Array(Set(names.filter { !$0.isEmpty })).sorted { $0.utf16.count > $1.utf16.count }
        guard !list.isEmpty else { return [] }
        let ns = text as NSString
        var out: [NSRange] = [], i = 0
        while i < ns.length {
            let hit = list.first { n in
                let len = (n as NSString).length
                guard i + len <= ns.length, ns.substring(with: NSRange(location: i, length: len)) == n else { return false }
                guard i + len < ns.length, let c = UnicodeScalar(ns.character(at: i + len)) else { return true }
                return !(c.isASCII && (CharacterSet.alphanumerics.contains(c) || c == "_" || c == "-"))
            }
            if let hit {
                let len = (hit as NSString).length
                out.append(NSRange(location: i, length: len)); i += len
            } else { i += 1 }
        }
        return out
    }
}
