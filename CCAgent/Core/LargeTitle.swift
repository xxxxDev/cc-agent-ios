import SwiftUI
import UIKit

extension View {
    /// A tab's large title, as the PWA's stands: 3.4 higher than the system's, and Latin
    /// letters closer (Framework7's -.03em; Chinese is as close already).
    func largeTitle(_ title: String) -> some View {
        navigationTitle(title).toolbarTitleDisplayMode(.large)
            .background(LargeTitleLook(latin: title.allSatisfy(\.isASCII)).frame(width: 0, height: 0))
    }
}

private struct LargeTitleLook: UIViewControllerRepresentable {
    let latin: Bool
    func makeUIViewController(context: Context) -> Look { Look() }
    func updateUIViewController(_ c: Look, context: Context) { c.latin = latin; c.apply() }

    final class Look: UIViewController {
        var latin = false
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); apply() }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); apply() }
        func apply() {
            guard let bar = navigationController?.navigationBar else { return }
            var a: [NSAttributedString.Key: Any] = [.baselineOffset: 3.4]
            if latin { a[.kern] = -1.02 }
            bar.largeTitleTextAttributes = a
        }
    }
}
