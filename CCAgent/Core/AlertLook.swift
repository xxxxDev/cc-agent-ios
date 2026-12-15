import SwiftUI
import UIKit

/// The PWA's dialogs (f7.dialog) on the system's alerts, all at one place: the button its
/// dialogs call strong filled in the accent colour, the message as dark as the title. Only
/// the colour: no button is made the one Return presses. Where the alert is built
/// otherwise than on iOS 26 it stays as the system draws it.
enum AlertLook {
    @MainActor static func install() {
        guard #available(iOS 26, *) else { return }
        swap(#selector(UIViewController.viewWillAppear(_:)), #selector(UIAlertController.ccAgentWillAppear(_:)))
        swap(#selector(UIViewController.viewDidLayoutSubviews), #selector(UIAlertController.ccAgentDidLayoutSubviews))
    }

    private static func swap(_ system: Selector, _ ours: Selector) {
        let c: AnyClass = UIAlertController.self
        guard let old = class_getInstanceMethod(c, system), let new = class_getInstanceMethod(c, ours) else { return }
        // Its own copy first: the method may be UIViewController's.
        if class_addMethod(c, system, method_getImplementation(new), method_getTypeEncoding(new)) {
            class_replaceMethod(c, ours, method_getImplementation(old), method_getTypeEncoding(old))
        } else { method_exchangeImplementations(old, new) }
    }
}

extension UIAlertController {
    @objc dynamic fileprivate func ccAgentWillAppear(_ animated: Bool) {
        ccAgentWillAppear(animated)
        ccAgentPaint()
    }

    @objc dynamic fileprivate func ccAgentDidLayoutSubviews() {
        ccAgentDidLayoutSubviews()
        ccAgentPaint()
    }

    private func ccAgentPaint() {
        guard preferredStyle == .alert else { return }
        // The first that is not the way out: 保存並繼續 of three, 好 of two; 好 alone.
        guard let strong = actions.first(where: { $0.style != .cancel }) ?? actions.last, strong.isEnabled else { return }
        func labels(_ v: UIView) -> [UILabel] { v.subviews.flatMap { ($0 as? UILabel).map { [$0] } ?? labels($0) } }
        let all = labels(view)
        if let message, let l = all.first(where: { $0.text == message }) { l.textColor = UIColor(DP.text) }
        for l in all where actions.contains(where: { $0.title == l.text }) {
            // Up to the button: the label's parent that also holds the capsule behind it.
            var v: UIView = l, capsule: UIView?
            for _ in 0 ..< 5 {
                guard let up = v.superview else { break }
                if let fill = up.subviews.first, fill !== v, up.subviews.count == 2, fill.subviews.count == 1 { capsule = fill.subviews[0]; break }
                v = up
            }
            guard let capsule else { continue }
            if l.text == strong.title {
                capsule.backgroundColor = UIColor(DP.accent)
                l.textColor = UIColor(DP.onAccent)
            } else { l.textColor = UIColor(DP.text) }
        }
    }
}
