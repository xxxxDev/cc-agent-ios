import SwiftUI
import UIKit

/// A Framework7 Icons glyph, the icon set the PWA draws with (framework7-icons 5.0.5,
/// MIT, bundled in Resources/Fonts). `name` is the PWA's icon name, e.g. "pin_fill".
/// Fixed size like the web page: Dynamic Type does not scale it.
struct F7: View {
    let name: String
    var size: CGFloat = 28
    init(_ name: String, size: CGFloat = 28) { self.name = name; self.size = size }
    var body: some View {
        Group {
            if name == "terminal" { TerminalGlyph().stroke(style: StrokeStyle(lineWidth: 2.2 * size / 28, lineCap: .round, lineJoin: .round)) }
            else { Text(verbatim: name).font(.custom("Framework7-Icons", fixedSize: size)).tracking(0).textCase(nil).lineLimit(1).fixedSize() }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The glyph as an image, for places that only take one (system menus, tab items).
    @MainActor static func image(_ name: String, size: CGFloat = 22) -> Image {
        let r = ImageRenderer(content: F7(name, size: size).foregroundStyle(.black))
        r.scale = 3
        guard let ui = r.uiImage else { return Image(systemName: "questionmark") }
        return Image(uiImage: ui.withRenderingMode(.alwaysTemplate))
    }
}

/// The terminal tab's own icon (js/terminalIcon.js), a 28×28 drawing.
struct TerminalGlyph: Shape {
    func path(in r: CGRect) -> Path {
        let s = r.width / 28
        var p = Path(roundedRect: CGRect(x: 2.5 * s, y: 4.5 * s, width: 23 * s, height: 19 * s), cornerRadius: 4.5 * s)
        p.move(to: CGPoint(x: 8 * s, y: 11 * s)); p.addLine(to: CGPoint(x: 12 * s, y: 14 * s)); p.addLine(to: CGPoint(x: 8 * s, y: 17 * s))
        p.move(to: CGPoint(x: 14.5 * s, y: 18 * s)); p.addLine(to: CGPoint(x: 20 * s, y: 18 * s))
        return p.offsetBy(dx: r.minX, dy: r.minY)
    }
}

