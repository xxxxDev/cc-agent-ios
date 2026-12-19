import SwiftUI

/// Messages appended after the list was drawn rise into place (MessageList.vue message-arrival):
/// an earlier page or another conversation does not.
@MainActor final class Arrivals {
    private var seen: Set<String> = []
    private var coming: Set<String> = []
    func note(_ ids: [String]) {
        if seen.isEmpty || !ids.contains(where: seen.contains) { seen = Set(ids); coming = []; return }
        // One that came while out of sight does not rise when scrolled to later.
        if ids.contains(where: { !seen.contains($0) }) { coming = [] }
        var pastKnown = false
        for id in ids {
            if seen.contains(id) { pastKnown = true; continue }
            seen.insert(id)
            if pastKnown { coming.insert(id) }
        }
    }
    func take(_ id: String) -> Bool { coming.remove(id) != nil }
}

struct ArrivalRise: ViewModifier {
    let id: String
    let arrivals: Arrivals
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var away = false
    func body(content: Content) -> some View {
        content.opacity(away ? 0 : 1).offset(y: away ? 12 : 0)
            .onAppear {
                guard arrivals.take(id), !still else { return }
                away = true
                withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 2)) { away = false }
            }
    }
}

/// Files dragged onto a chat (FileDropOverlay.vue): whom they go to and how many. With the
/// terminal beside the chat there are two places to let go, each over its own part; the one
/// the files would go to is framed, the other only named.
struct FileDropOverlay: View {
    enum Zone { case whole, chat, terminal }
    var zone = Zone.whole
    /// The files would go here.
    var on = true
    /// The terminal cannot take files: they go to the chat.
    var off = false
    var name = ""
    var count: Int
    private let blue = Color(hex: 0x2F6FFF)
    private var title: String {
        switch zone {
        case .whole: return L.t("放開即可附加", "Drop to attach")
        case .chat: return L.t("放到聊天室", "Drop into the chat")
        case .terminal: return L.t("放到終端機", "Drop into the terminal")
        }
    }
    private var sub: String {
        if zone == .terminal {
            if off { return L.t("這個 Agent 讀不到存放檔案的資料夾，檔案會放到聊天室", "This agent cannot read the folder files are kept in, so they go to the chat") }
            return on ? L.t("存到 Agent 讀得到的地方，把路徑打進終端機，不會按 Enter", "Saved where the agent can read it, its path typed into the terminal without Enter") : ""
        }
        return on && !name.isEmpty ? L.t("附加到給 \(name) 的訊息，送出前可以再刪", "They go with your message to \(name); you can remove them before sending") : ""
    }
    var body: some View {
        ZStack {
            if zone == .terminal { Color(red: 18/255, green: 18/255, blue: 18/255).opacity(on ? 0.62 : 0.78) }
            else if on { Rectangle().fill(.ultraThinMaterial).overlay(DP.page.opacity(zone == .whole ? 0.62 : 0.58)) }
            else { DP.page.opacity(0.72) }
            if on {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(blue.opacity(0.06))
                    .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(blue, style: StrokeStyle(lineWidth: 2, dash: [8, 6])) }
                    .padding(14)
            }
            VStack(spacing: 10) {
                if on {
                    Circle().fill(blue).frame(width: 76, height: 76).shadow(color: blue.opacity(0.35), radius: 15, y: 10)
                        .overlay { Image(systemName: zone == .terminal ? "terminal" : "square.and.arrow.up").font(.system(size: 30, weight: .medium)).foregroundStyle(.white) }
                }
                Text(title).font(.system(size: on ? 22 : 17, weight: .semibold)).strikethrough(off).padding(.top, 6)
                if !sub.isEmpty { Text(sub).font(.system(size: 14)).opacity(0.7).frame(maxWidth: zone == .whole ? nil : 340) }
                if on && count > 0 { Text(L.t("\(count) 個檔案", "\(count) files")).font(.system(size: 13)).padding(.horizontal, 14).padding(.vertical, 6).background(Capsule().fill(DP.text.opacity(0.1))).padding(.top, 4) }
            }
            .foregroundStyle(zone == .terminal ? .white : DP.text).multilineTextAlignment(.center).padding(.horizontal, 24)
            .opacity(on ? 1 : 0.6)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// Files dragged over a terminal beside its chat, told to the page, which draws both parts.
    @Entry var terminalDrag: Binding<Int?>? = nil
}

/// The drop itself, counting what is dragged.
struct ChatFileDrop: DropDelegate {
    @Binding var count: Int?
    var take: ([URL]) -> Void
    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.item]) }
    func dropEntered(info: DropInfo) { count = info.itemProviders(for: [.item]).count }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func dropExited(info: DropInfo) { count = nil }
    func performDrop(info: DropInfo) -> Bool {
        count = nil
        Self.accept(info.itemProviders(for: [.item]), take: take)
        return true
    }
    /// The dropped items read, then handed to `take` (bound before they were read).
    static func accept(_ providers: [NSItemProvider], take: @escaping @MainActor ([URL]) -> Void) {
        nonisolated(unsafe) let items = providers
        Task { @MainActor in let urls = await DroppedFiles.load(items); if !urls.isEmpty { take(urls) } }
    }
}
