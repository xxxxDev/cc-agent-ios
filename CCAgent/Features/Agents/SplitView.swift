import SwiftUI

/// The admin's split view on a computer (SplitView.vue, "實驗"): rows × columns chosen on a
/// 4 × 4 picker, each cell one agent's chat with its own bar, panels and terminal. The
/// dividers share the width or height between their neighbours (12% at least), a double tap
/// evens them out; the layout and the agents are kept on this device (cc-split-layout).
struct SplitView: View {
    @Environment(AppState.self) private var app
    /// Back to the Agents list; with an id, that agent's chat on its own.
    let leave: (String?) -> Void

    struct Layout: Codable { var rows = 1; var cols = 2; var cells: [String?] = []; var colSizes: [Double]? = nil; var rowSizes: [Double]? = nil }
    static let key = "cc-split-layout", maxN = 4, minShare = 0.12

    /// Kept outside the view: the cover's content can be made again while it shows.
    @MainActor @Observable final class Store {
        static let shared = Store()
        var layout = SplitView.saved()
        var picking = false
        /// The cell last touched: Esc is its.
        var active: Int?
        /// Each cell's question about an unsaved Agent Profile; it runs what follows at once when there is none.
        /// Each view with a token of its own: one coming into a cell (another agent, or the same one
        /// in a new column) appears before the one it replaces goes.
        final class Token {}
        @ObservationIgnored private var asks: [Int: (token: Token, ask: (@escaping () -> Void) -> Void)] = [:]
        func register(_ cell: Int, _ token: Token, _ ask: @escaping (@escaping () -> Void) -> Void) { asks[cell] = (token, ask) }
        func unregister(_ cell: Int, _ token: Token) { if asks[cell]?.token === token { asks[cell] = nil } }
        func mayClose(_ cells: [Int], then go: @escaping () -> Void) {
            guard let first = cells.first else { return go() }
            guard let ask = asks[first]?.ask else { return mayClose(Array(cells.dropFirst()), then: go) }
            ask { self.mayClose(Array(cells.dropFirst()), then: go) }
        }
    }
    @State private var store = Store.shared
    private var layout: Layout { get { store.layout } nonmutating set { store.layout = newValue } }
    private var picking: Bool { get { store.picking } nonmutating set { store.picking = newValue } }
    @State private var agents: [Agent] = []
    @State private var hover: (r: Int, c: Int)?
    @State private var dragFrom: [Double]?

    static func saved() -> Layout {
        guard let d = UserDefaults.standard.data(forKey: key), var l = try? JSONDecoder().decode(Layout.self, from: d) else { return Layout() }
        l.rows = min(maxN, max(1, l.rows)); l.cols = min(maxN, max(1, l.cols))
        return l
    }
    private func persist() {
        var l = layout; l.cells = cells
        if let d = try? JSONEncoder().encode(l) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
    private var cells: [String?] { (0..<(layout.rows * layout.cols)).map { $0 < layout.cells.count ? layout.cells[$0] : nil } }
    private func sizes(_ list: [Double]?, _ n: Int) -> [Double] {
        if let list, list.count == n, list.allSatisfy({ $0 > 0 && $0.isFinite }) { return list }
        return Array(repeating: 1, count: n)
    }
    private var colSizes: [Double] { sizes(layout.colSizes, layout.cols) }
    private var rowSizes: [Double] { sizes(layout.rowSizes, layout.rows) }

    var body: some View {
        VStack(spacing: 0) {
            bar
            if app.user?.isAdmin == true && app.wide {
                GeometryReader { g in grid(g.size) }
            } else {
                Text(L.t("分割畫面只提供給管理員，在電腦寬度使用。", "The split view is for admins, on a desktop width."))
                    .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        // The 4 × 4 picker under the size button (split-picker), over the cells.
        .overlay(alignment: .topTrailing) {
            if picking {
                picker
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DP.cardSolid))
                    .shadow(color: .black.opacity(0.45), radius: 15, y: 10)
                    .padding(.top, 50).padding(.trailing, 16)
            }
        }
        .background(DP.page.ignoresSafeArea())
        // The app's own layers are under this cover: a cell's menus and toasts show here.
        .overlay { if let c = app.cover { c } }
        .overlay(alignment: .bottom) { if let t = app.toast { ToastView(text: t).padding(.bottom, 32).allowsHitTesting(false) } }
        .overlay { if app.glassMenu != nil { GlassMenuLayer(menu: Bindable(app).glassMenu) } }
        .foregroundStyle(DP.text)
        .task {
            while !Task.isCancelled {
                if let r: ConversationsReply = try? await app.client.get("conversations") { agents = r.conversations ?? [] }
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onAppear { app.splitOpen = true; store.active = nil }
        // Another agent in the touched cell: not touched yet.
        .onChange(of: cells) { was, now in
            if let i = store.active, i >= now.count || i >= was.count || was[i] != now[i] { store.active = nil }
        }
        .onDisappear { app.splitOpen = false }
    }

    // MARK: bar

    private var bar: some View {
        HStack(spacing: 16) {
            Button { leave(nil) } label: {
                HStack(spacing: 4) { F7("chevron_left", size: 20); Text("Agents") }
            }
            .buttonStyle(.plain).accessibilityLabel(L.t("返回 Agents 清單", "Back to Agents")).accessibilityIdentifier("split.back")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L.t("分割畫面", "Split view")).fontWeight(.semibold)
                Text(L.t("實驗", "experimental")).font(.system(size: 12)).foregroundStyle(DP.text2)
                    .padding(.horizontal, 6).overlay(RoundedRectangle(cornerRadius: 6).stroke(DP.text2, lineWidth: 1))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { picking.toggle() } label: {
                HStack(spacing: 8) { F7("square_grid_2x2", size: 18); Text("\(layout.rows) × \(layout.cols)") }
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Capsule().fill(DP.text.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L.t("選擇分割方式", "Choose the layout")).accessibilityIdentifier("split.size")
        }
        .padding(.horizontal, 16).frame(height: 52)
        .overlay(alignment: .bottom) { Rectangle().fill(DP.text.opacity(0.12)).frame(height: 1) }
    }

    private var picker: some View {
        let shown = hover ?? (layout.rows, layout.cols)
        return VStack(spacing: 4) {
            ForEach(1...Self.maxN, id: \.self) { r in
                HStack(spacing: 4) {
                    ForEach(1...Self.maxN, id: \.self) { c in
                        let lit = r <= shown.r && c <= shown.c
                        RoundedRectangle(cornerRadius: 5).fill(lit ? DP.accentBlue : .clear)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(lit ? .clear : DP.text.opacity(0.25), lineWidth: 1))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                            .onTapGesture { choose(r, c) }
                            .onHover { h in if h { hover = (r, c) } }
                            .accessibilityElement()
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { choose(r, c) }
                        .accessibilityLabel("\(r) × \(c)").accessibilityIdentifier("split.pick.\(r)x\(c)")
                    }
                }
            }
            Text("\(shown.r) × \(shown.c)").font(.system(size: 13)).padding(.top, 4)
        }
        .padding(12)
        .onHover { h in if !h { hover = nil } }
    }

    private func choose(_ r: Int, _ c: Int) {
        store.mayClose(Array(cells.indices)) { resize(r, c) }
    }
    private func resize(_ r: Int, _ c: Int) {
        layout.cells = cells
        layout.rows = r; layout.cols = c; layout.colSizes = nil; layout.rowSizes = nil
        picking = false; hover = nil
        persist()
    }

    // MARK: grid

    private func grid(_ size: CGSize) -> some View {
        let cs = colSizes, rs = rowSizes
        let ct = cs.reduce(0, +), rt = rs.reduce(0, +)
        let widths = cs.map { size.width * $0 / ct }, heights = rs.map { size.height * $0 / rt }
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 1) {
                ForEach(Array(0..<layout.rows), id: \.self) { r in
                    HStack(spacing: 1) {
                        ForEach(Array(0..<layout.cols), id: \.self) { c in
                            cellView(r * layout.cols + c).frame(width: max(0, (c < widths.count ? widths[c] : 0) - 1), height: max(0, (r < heights.count ? heights[r] : 0) - 1))
                        }
                    }
                }
            }
            .background(DP.text.opacity(0.14))
            // The dividers, over the cells' edges.
            ForEach(Array(0..<max(0, layout.cols - 1)), id: \.self) { i in
                divider(vertical: true).offset(x: widths.prefix(i + 1).reduce(0, +) - 5)
                    .gesture(drag(col: true, i, total: size.width))
                    .onTapGesture(count: 2) { evenOut(col: true, i) }
            }
            ForEach(Array(0..<max(0, layout.rows - 1)), id: \.self) { i in
                divider(vertical: false).offset(y: heights.prefix(i + 1).reduce(0, +) - 5)
                    .gesture(drag(col: false, i, total: size.height))
                    .onTapGesture(count: 2) { evenOut(col: false, i) }
            }
        }
    }

    private func divider(vertical: Bool) -> some View {
        DividerGrip(vertical: vertical)
            .frame(width: vertical ? 10 : nil, height: vertical ? nil : 10)
            .frame(maxWidth: vertical ? nil : .infinity, maxHeight: vertical ? .infinity : nil)
            .accessibilityLabel(vertical ? L.t("拖曳調整欄寬", "Drag to change the column widths") : L.t("拖曳調整列高", "Drag to change the row heights"))
    }

    private func drag(col: Bool, _ i: Int, total: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                let list = dragFrom ?? (col ? colSizes : rowSizes)
                dragFrom = list
                let sum = list.reduce(0, +)
                let before = list[0..<i].reduce(0, +) / sum, pair = (list[i] + list[i + 1]) / sum
                let start = before + list[i] / sum
                let at = start + Double((col ? v.translation.width : v.translation.height) / total)
                let share = min(pair - Self.minShare, max(Self.minShare, at - before))
                var next = list; next[i] = share * sum; next[i + 1] = (pair - share) * sum
                if col { layout.colSizes = next } else { layout.rowSizes = next }
            }
            .onEnded { _ in dragFrom = nil; persist() }
    }

    private func evenOut(col: Bool, _ i: Int) {
        var list = col ? colSizes : rowSizes
        let half = (list[i] + list[i + 1]) / 2; list[i] = half; list[i + 1] = half
        if col { layout.colSizes = list } else { layout.rowSizes = list }
        persist()
    }

    // MARK: a cell

    @ViewBuilder private func cellView(_ index: Int) -> some View {
        // A smaller split can ask once more for a cell that is going away.
        if index < cells.count, let id = cells[index] {
            ConversationView(agentId: id, cell: .init(picker: AnyView(agentPicker(index)), openAlone: { leave(id) }, index: index))
                .background(TouchedHere { if store.active != index { store.active = index } })
                .id(index.description + ":" + id)
        } else {
            VStack(spacing: 0) {
                HStack { agentPicker(index); Spacer() }.padding(.horizontal, 10).frame(height: 40)
                    .overlay(alignment: .bottom) { Rectangle().fill(DP.text.opacity(0.12)).frame(height: 1) }
                Text(L.t("從上方選一個 Agent", "Choose an agent above")).font(.system(size: 15)).foregroundStyle(DP.text2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(DP.page)
        }
    }

    /// The cell's agent, chosen from the list grouped by where the agents come from.
    private func agentPicker(_ index: Int) -> some View {
        let current = index < cells.count ? cells[index] : nil
        let bySource = Dictionary(grouping: agents, by: \.listSource)
        let order = (AgentSource.order + bySource.keys.filter { !AgentSource.order.contains($0) }.sorted()).filter { bySource[$0] != nil }
        return Menu {
            Button(L.t("選擇 Agent", "Choose an agent")) { assign(index, nil) }
            ForEach(order, id: \.self) { src in
                Section(AgentSource.name(src)) {
                    ForEach(bySource[src] ?? []) { a in
                        Button { assign(index, a.id) } label: {
                            if a.id == current { Label(a.name, systemImage: "checkmark") } else { Text(a.name) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(agents.first { $0.id == current }?.name ?? L.t("選擇 Agent", "Choose an agent"))
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                F7("chevron_down", size: 11).foregroundStyle(DP.text2)
            }
        }
        .accessibilityLabel(L.t("這一格顯示的 Agent", "Agent in this cell"))
        .accessibilityIdentifier("split.cell.\(index)")
    }

    private func assign(_ index: Int, _ id: String?) {
        guard index < cells.count, id != cells[index] else { return }
        store.mayClose([index]) { put(index, id) }
    }
    private func put(_ index: Int, _ id: String?) {
        var next = cells
        guard index < next.count else { return }
        next[index] = id
        layout.cells = next
        persist()
    }
}

/// Told when a touch or a click begins within it, taking nothing from what is there (a tap gesture
/// on the cell closed its menus).
private struct TouchedHere: UIViewRepresentable {
    let run: () -> Void
    func makeUIView(context: Context) -> Area { let v = Area(); v.isUserInteractionEnabled = false; v.run = run; return v }
    func updateUIView(_ v: Area, context: Context) { v.run = run }

    final class Area: UIView {
        var run: () -> Void = {}
        private var watch: Watch?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let w = watch { w.view?.removeGestureRecognizer(w); watch = nil }
            guard let window else { return }
            let w = Watch()
            w.began = { [weak self] t in
                guard let self, bounds.contains(t.location(in: self)) else { return }
                run()
            }
            window.addGestureRecognizer(w)
            watch = w
        }
    }
    final class Watch: UIGestureRecognizer {
        var began: (UITouch) -> Void = { _ in }
        init() { super.init(target: nil, action: nil); cancelsTouchesInView = false; delaysTouchesEnded = false }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let t = touches.first { began(t) }
            state = .failed
        }
    }
}
