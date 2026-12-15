import SwiftUI
import UIKit

/// A message's words handed to iOS's own selection (bubbleGestures.js select): drag the
/// handles to pick the part wanted.
struct SelectableText: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.font = .systemFont(ofSize: 17)
        v.textColor = .label
        v.backgroundColor = .clear
        v.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        return v
    }
    func updateUIView(_ v: UITextView, context: Context) { if v.text != text { v.text = text } }
}
