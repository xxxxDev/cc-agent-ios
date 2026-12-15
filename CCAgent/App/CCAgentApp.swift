import SwiftUI

@main
struct CCAgentApp: App {
    @State private var app = AppState()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance") private var appearance = "dark"
    @AppStorage("language") private var language = ""

    init() {
        AlertLook.install()
        // Players' folders left by a run that was ended for us.
        Task.detached(priority: .background) {
            let fm = FileManager.default
            for u in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent.hasPrefix(MediaView.folderPrefix) && !u.lastPathComponent.hasPrefix(MediaView.thisRun) { try? fm.removeItem(at: u) }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(language) // L.t reads the setting: redraw everything when it changes
                .environment(app)
                // A browser adds no space between Chinese and what stands beside it; iOS does,
                // for a text taken as Chinese.
                .typesettingLanguage(.init(languageCode: .english))
                .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
                .onOpenURL { u in if let l = AppLink(u) { app.follow(l) } }
                .onChange(of: app.phase) { _, p in if p == .signedIn, let l = app.waitingLink { app.follow(l) } }
                .task { await app.bootstrap() }
        }
        .onChange(of: scenePhase) { _, p in app.scenePhase(p) }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        switch app.phase {
        case .checking:
            // StartPage.vue: a 28 point spinner in the middle of the page, no words.
            ProgressView().controlSize(.regular).frame(maxWidth: .infinity, maxHeight: .infinity).background(DP.page.ignoresSafeArea())
        case .signedOut:
            LoginView()
        case .signedIn:
            // On a Mac the bar's icon buttons came out as wide capsules; the PWA's are round.
            MainTabs()
                .pushSheetRoot()
                .buttonBorderShape(ProcessInfo.processInfo.isiOSAppOnMac ? .circle : .automatic)
                .overlay(alignment: .top) { if app.connectionTrouble { ConnectionNote() } }
        }
    }
}

/// App.vue .connection-note: the server cannot be reached; the app stays usable with what it
/// shows, and says so just below the navigation bar until a check gets through.
struct ConnectionNote: View {
    var body: some View {
        HStack(spacing: 6) {
            F7("wifi_slash", size: 15)
            Text(L.t("連不上 CC Agent，正在重新連線…", "Cannot reach CC Agent. Trying again…")).lineLimit(1).truncationMode(.tail)
        }
        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hex: 0x1C1C1E))
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Capsule().fill(Color(red: 1, green: 159 / 255, blue: 10 / 255).opacity(0.96)))
        .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
        .padding(.horizontal, 16).padding(.top, 54 + 8)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine).accessibilityIdentifier("connectionNote")
    }
}
