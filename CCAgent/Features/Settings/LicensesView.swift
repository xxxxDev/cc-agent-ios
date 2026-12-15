import SwiftUI

/// The app's own license and the third-party notices, shipped inside the app as files, so a
/// binary copy carries them.
struct LicensesView: View {
    private static func text(_ name: String, _ ext: String?) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return s
    }
    private let body1 = LicensesView.text("LICENSE", nil)
    private let body2 = LicensesView.text("THIRD_PARTY_NOTICES", "md")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(body1)
                Text(body2)
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(DP.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DP.hInset)
        }
        .background(DP.page)
        .navigationTitle(L.t("授權與第三方元件", "Licenses"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("licenses.text")
    }
}
