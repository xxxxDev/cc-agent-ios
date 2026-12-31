import SwiftUI

/// The sources the Agents list is split by (agent-models.js SOURCES, agent-chat.js listSources):
/// every agent runs on native Claude Code, beside All and Recent.
enum AgentSource {
    static let order = ["native"]
    static func name(_ id: String) -> String {
        switch id {
        case "all": return L.t("全部", "All")
        case "recent": return L.t("最近活動", "Recent")
        case "native": return "Claude Code"
        default: return id
        }
    }
    /// The logo in the asset catalogue (public/sources).
    static func icon(_ id: String) -> String? {
        switch id {
        case "all": return "src-all"
        case "recent": return "src-recent"
        case "native": return "src-anthropic-native"
        default: return nil
        }
    }
    /// agentSections.js: by source, then its groups, the ones in no group first.
    static func sections(_ agents: [Agent], _ groups: [ListGroup]) -> [(String, [Agent])] {
        var out: [(String, [Agent])] = []
        for src in order {
            let mine = agents.filter { of($0) == src }
            guard !mine.isEmpty else { continue }
            let own = groups.filter { ($0.source ?? "native") == src }, known = Set(own.map(\.id))
            let loose = mine.filter { $0.listGroup == nil || !known.contains($0.listGroup!) }
            if !loose.isEmpty { out.append((name(src), loose)) }
            for g in own {
                let inside = mine.filter { $0.listGroup == g.id }
                if !inside.isEmpty { out.append((name(src) + " · " + (g.name ?? ""), inside)) }
            }
        }
        return out
    }
    /// agent-chat.js sourceOfAgent: the server's source, else native.
    static func of(_ a: Agent) -> String {
        if let s = a.source, !s.isEmpty { return s }
        return "native"
    }
}

extension Agent {
    var listSource: String { AgentSource.of(self) }
    /// Starting, compacting or handing over: the orange spinner (agentActivity.js).
    var activity: Bool { pendingRotation == true || compacting == true || phase == "starting" || phase == "handing-off" || (phase == "ready" && connected != true && phase != "stopped") }
    /// Answering, or work left running in the background: the green spinner.
    var thinking: Bool { connected == true && (phase == "busy" || (background ?? 0) > 0) && !activity }
    var presenceLabel: String {
        activity ? L.t("Agent 正在處理", "Agent maintenance in progress") :
        thinking ? (phase == "busy" ? L.t("Agent 思考中", "Agent is thinking") : L.t("Agent 背景工作中", "Agent is working in the background")) :
        connected == true ? L.t("Agent 在線", "Agent online") : L.t("Agent 離線", "Agent offline")
    }
}

/// One row of the one list: a title row, a group's row, an empty group's slot or an agent.
enum ListRow: Identifiable, Hashable {
    case pins
    case source(String)
    case group(ListGroup, members: [Agent], collapsed: Bool)
    case slot(String)
    /// In Edit mode, the room over a group's box and the box's last bit: rows of their own, so that
    /// the title's and the cards' drag handles stay in their middle.
    case gap(String), tail(String)
    case agent(Agent, group: String?, pinned: Bool, inSource: Bool, last: Bool)

    var id: String {
        switch self {
        case .pins: return "pins"
        case .source(let s): return "source:" + s
        case .group(let g, _, _): return "group:" + g.id
        case .slot(let g): return "slot:" + g
        case .gap(let g): return "gap:" + g
        case .tail(let g): return "tail:" + g
        case .agent(let a, _, _, _, _): return "agent:" + a.id
        }
    }
    var agent: Agent? { if case .agent(let a, _, _, _, _) = self { return a }; return nil }
    var isPinned: Bool { if case .agent(_, _, let p, _, _) = self { return p }; return false }
}

@MainActor @Observable
final class AgentListModel {
    var agents: [Agent] = []
    var prefs = AgentListPrefs()
    var error: String?
    var loaded = false
    var busyIds: Set<String> = []
    var search = ""
    var editMode = false
    var chosen: Set<String> = []
    var bulkBusy = false
    /// The agents a bulk action did not reach, said in a dialog.
    var bulkFailed: String?
    var orderBusy = false
    var retentionDays: Int?
    private var prefsRead = Date.distantPast
    /// Counts the order saves: a list asked for before one is not shown after it.
    private var orderSaves = 0
    var source: String = UserDefaults.standard.string(forKey: "agentListSource") ?? "all" {
        didSet { UserDefaults.standard.set(source, forKey: "agentListSource"); chosen = [] }
    }
    var collapsed: [String] = (UserDefaults.standard.array(forKey: "collapsedGroups") as? [String]) ?? [] {
        didSet { UserDefaults.standard.set(collapsed, forKey: "collapsedGroups") }
    }

    /// When each agent was opened here: a list asked for before that still counts its replies as
    /// unread, and would put the number back until the next read (agent-chat.js readAt).
    @ObservationIgnored private var readAt: [String: Date] = [:]
    /// Its unread count goes the moment it is tapped; the server marks it read with the chat's read.
    func opened(_ app: AppState, _ id: String) {
        readAt[id] = Date()
        if let i = agents.firstIndex(where: { $0.id == id }), (agents[i].unread ?? 0) > 0 { agents[i].unread = 0; app.unreadTotal = unreadTotal }
    }

    func load(_ app: AppState) async {
        let order = orderSaves
        let asked = Date()
        // Read of one server in one sign-in; another meanwhile, the same person's too, and nothing
        // of it is shown and nothing more is asked.
        let mine = app.thisSignIn, client = mine.seat.client
        do {
            var r: ConversationsReply = try await client.call("GET", "conversations", still: app.still(mine))
            guard app.holds(mine) else { return }
            r.conversations = r.conversations?.map { c in
                var c = c
                if (c.unread ?? 0) > 0, let at = readAt[c.id], at >= asked { c.unread = 0 }
                return c
            }
            // While sorting, the rows stay where they are: only what they say is brought up to date
            // (agent-chat.js keepRows); a save under way is not overtaken.
            if orderBusy || order != orderSaves { return }
            let fresh = r.conversations ?? []
            if editMode, !agents.isEmpty {
                let byId = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), known = Set(agents.map(\.id))
                agents = agents.compactMap { byId[$0.id] } + fresh.filter { !known.contains($0.id) }
            } else { agents = fresh }
            error = nil
            loaded = true
        } catch {
            guard app.holds(mine) else { return }
            if let e = error as? APIError, e.isSignedOut { app.sessionEnded() }
            else { self.error = (error as? APIError)?.message ?? error.localizedDescription }
        }
        let look = app.askSettings()
        let p: AgentListPrefs? = try? await client.call("GET", "agent-list", still: app.still(look))
        guard app.holds(look) else { return }
        if let p, !orderBusy, order == orderSaves {
            prefs = p
            app.takeTabs(groups: p.groupsTab, admin: p.adminTab, avatars: p.agentAvatars, asked: look)
            if let n = p.uploadMaxBytes, n > 0 { app.uploadMaxBytes = n }
        }
        app.unreadTotal = unreadTotal
        // How long a deleted agent is kept; at most once a minute.
        if app.user?.isAdmin == true, Date.now.timeIntervalSince(prefsRead) > 60, let p: JSONValue = try? await client.call("GET", "preferences", still: app.still(mine)), app.holds(mine) {
            prefsRead = .now
            retentionDays = p["archiveRetentionDays"]?.int ?? p["preferences"]?["archiveRetentionDays"]?.int
        }
    }

    // MARK: sources and sections (agent-chat.js:417-480)

    var sources: [String] { ["all", "recent"] + AgentSource.order }
    /// The chosen source, or All when it is not one of them (agent-chat.js listSource).
    var shownSource: String { sources.contains(source) ? source : "all" }
    private var mixed: Bool { ["all", "recent"].contains(shownSource) }
    var filtered: [Agent] {
        let q = search.lowercased()
        return agents.filter { (mixed || $0.listSource == shownSource) && (q.isEmpty || $0.name.lowercased().contains(q)) }
    }
    var pins: [String] { prefs.pins ?? [] }
    func isPinned(_ id: String) -> Bool { pins.contains(id) }
    var groups: [ListGroup] { prefs.groups ?? [] }

    private struct Section { var id: String?; var name: String; var items: [Agent]; var pins = false; var source: String? }

    private func sourceSections(_ src: String, unpinned: [Agent]) -> [Section] {
        let gs = groups.filter { ($0.source ?? "native") == src }
        let known = Set(gs.map(\.id))
        let items = unpinned.filter { $0.listSource == src }
        var out = [Section(id: nil, name: "", items: items.filter { $0.listGroup == nil || !known.contains($0.listGroup!) })]
        out += gs.map { g in Section(id: g.id, name: g.name ?? "", items: items.filter { $0.listGroup == g.id }) }
        return out.filter { !$0.items.isEmpty || ($0.id == nil ? gs.isEmpty : editMode && search.isEmpty) }
    }

    var rows: [ListRow] {
        let shown = filtered
        let unpinned = shown.filter { !isPinned($0.id) }
        let byId = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pinned = pins.compactMap { byId[$0] }
        var sections: [Section] = []
        if !pinned.isEmpty { sections.append(Section(id: nil, name: "", items: pinned, pins: true)) }
        switch shownSource {
        case "recent":
            sections.append(Section(id: nil, name: "", items: unpinned.sorted { ($0.activeAt ?? "") > ($1.activeAt ?? "") }))
        case "all":
            for src in AgentSource.order {
                let own = sourceSections(src, unpinned: unpinned).filter { !$0.items.isEmpty || $0.id != nil }
                if own.contains(where: { !$0.items.isEmpty }) { sections.append(Section(id: nil, name: "", items: [], source: src)); sections += own }
            }
        default:
            sections += sourceSections(shownSource, unpinned: unpinned)
        }
        let inSource = shownSource == "all"
        var out: [ListRow] = []
        for s in sections {
            if s.pins {
                out.append(.pins)
                out += s.items.map { .agent($0, group: nil, pinned: true, inSource: false, last: false) }
            } else if let src = s.source {
                out.append(.source(src))
            } else {
                if let gid = s.id {
                    let g = groups.first { $0.id == gid } ?? ListGroup(id: gid)
                    let folded = !editMode && search.isEmpty && collapsed.contains(gid)
                    if editMode { out.append(.gap(gid)) }
                    out.append(.group(g, members: s.items, collapsed: folded))
                    if folded { continue }
                    if s.items.isEmpty { out.append(.slot(gid)); if editMode { out.append(.tail(gid)) }; continue }
                }
                out += s.items.enumerated().map { i, a in .agent(a, group: s.id, pinned: false, inSource: inSource, last: i == s.items.count - 1) }
                if editMode, let gid = s.id { out.append(.tail(gid)) }
            }
        }
        return out
    }

    var unreadTotal: Int { agents.reduce(0) { $0 + ($1.unread ?? 0) } }

    // MARK: actions

    func act(_ app: AppState, _ a: Agent, _ action: String, body: [String: Any] = [:]) async {
        busyIds.insert(a.id)
        defer { busyIds.remove(a.id) }
        do {
            let d: AgentDetail = try await app.client.call("POST", "conversations/\(a.id)/\(action)", json: JSONBody(body))
            if let i = agents.firstIndex(where: { $0.id == a.id }) { agents[i] = d.agent }
            if action == "archive" { agents.removeAll { $0.id == a.id } }
            await load(app)
        } catch { await failed(app, error) }
    }

    func toggleCollapse(_ id: String) {
        if collapsed.contains(id) { collapsed.removeAll { $0 == id } } else { collapsed.append(id) }
    }

    /// PATCH /agent-list with groups or pins; the reply is the whole preference.
    func savePrefs(_ app: AppState, _ body: [String: Any]) async {
        do {
            let p: AgentListPrefs = try await app.client.call("PATCH", "agent-list", json: JSONBody(body))
            prefs = p
            await load(app)
        } catch { await failed(app, error) }
    }
    /// Said after the list is read again, which would clear it.
    private func failed(_ app: AppState, _ e: Error) async {
        await load(app)
        if (e as? APIError)?.isSignedOut != true { error = (e as? APIError)?.message ?? e.localizedDescription }
    }

    private func groupBodies(_ gs: [ListGroup]) -> [[String: Any]] {
        gs.map { g in
            var d: [String: Any] = ["id": g.id, "name": g.name ?? ""]
            if let s = g.source { d["source"] = s }
            return d
        }
    }

    func addGroup(_ app: AppState, name: String, source: String) async {
        let body: [[String: Any]] = [["name": String(name.prefix(40)), "source": source]] + groupBodies(groups)
        await savePrefs(app, ["groups": body])
    }
    func renameGroup(_ app: AppState, _ id: String, _ name: String) async {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        await savePrefs(app, ["groups": groupBodies(groups.map { $0.id == id ? ListGroup(id: $0.id, name: String(n.prefix(40)), source: $0.source) : $0 })])
    }
    func deleteGroup(_ app: AppState, _ id: String) async {
        await savePrefs(app, ["groups": groupBodies(groups.filter { $0.id != id })])
    }

    var chosenList: [Agent] { agents.filter { chosen.contains($0.id) } }
    var chosenPinned: Bool { !chosenList.isEmpty && chosenList.allSatisfy { isPinned($0.id) } }
    func togglePins(_ app: AppState) async {
        let ch = chosenList
        guard !ch.isEmpty else { return }
        let drop = Set(ch.map(\.id))
        let next = chosenPinned ? pins.filter { !drop.contains($0) } : pins + ch.filter { !isPinned($0.id) }.map(\.id)
        await savePrefs(app, ["pins": next])
    }
    func togglePin(_ app: AppState, _ a: Agent) async {
        await savePrefs(app, ["pins": isPinned(a.id) ? pins.filter { $0 != a.id } : pins + [a.id]])
    }

    func markAllRead(_ app: AppState) async {
        guard unreadTotal > 0 else { return }
        do { _ = try await app.client.call("POST", "conversations/read-all"); await load(app) } catch { await failed(app, error) }
    }

    var allChosen: Bool { !filtered.isEmpty && filtered.allSatisfy { chosen.contains($0.id) } }
    func toggleAll() { chosen = allChosen ? [] : Set(filtered.map(\.id)) }
    func chosenByPresence(_ online: Bool) -> Bool {
        let ids = Set(filtered.filter { ($0.connected == true) == online }.map(\.id))
        return !ids.isEmpty && ids == chosen
    }
    func chooseByPresence(_ online: Bool) {
        chosen = chosenByPresence(online) ? [] : Set(filtered.filter { ($0.connected == true) == online }.map(\.id))
    }
    func toggleChosen(_ id: String) { if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) } }

    /// Pause, start or restart the chosen agents, or every Claude agent shown.
    func every(_ app: AppState, _ kind: String) async -> String {
        let targets = (chosen.isEmpty ? filtered : chosenList).filter { $0.mode == "claude" }
        guard !targets.isEmpty else { return "" }
        bulkBusy = true
        var done = 0
        var failed: [String] = []
        for a in targets {
            do { _ = try await app.client.call("POST", "conversations/\(a.id)/\(kind)"); done += 1 }
            catch { failed.append(a.name + "：" + ((error as? APIError)?.message ?? error.localizedDescription)) }
        }
        bulkBusy = false
        await load(app)
        let label = kind == "stop" ? L.t("已暫停", "Paused") : kind == "restart" ? L.t("已送出重啟", "Restart requested") : L.t("已送出啟動", "Start requested")
        if !failed.isEmpty { bulkFailed = failed.joined(separator: "\n") }
        return label + " \(done)/\(targets.count)"
    }

    var canSort: Bool { editMode && search.isEmpty && !orderBusy && shownSource != "recent" && (prefs.autoSort != true || !groups.isEmpty) }

    /// A row was dragged (agent-chat.js reorderChats): an agent takes the group of the
    /// title above it; a group's title moves the group among its source's groups.
    /// The row whose drop did not take: it shakes once (sourceFence.js refuseDrop).
    var refused: String?
    /// The row under the finger that took the handle, and the source it belongs to: the rows of
    /// the others are dimmed until it is let go.
    var held: String?
    private func refuse(_ id: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refused = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in if self?.refused == id { self?.refused = nil } }
    }
    /// The part of the list a row is in: a source, or the pins.
    private func section(_ list: [ListRow], at i: Int) -> String? {
        var s: String?
        for r in list[...i] {
            switch r {
            case .pins: s = "pins"
            case .source(let x): s = x
            default: break
            }
        }
        return s
    }
    /// Rows outside the source of the row being dragged, in All.
    func fenced(_ row: ListRow) -> Bool {
        guard shownSource == "all", let h = held else { return false }
        let list = rows
        guard let a = list.firstIndex(where: { $0.id == h }), let b = list.firstIndex(where: { $0.id == row.id }) else { return false }
        if case .source = row { return true }
        if case .pins = row { return true }
        return section(list, at: a) != section(list, at: b)
    }
    func move(_ app: AppState, from: IndexSet, to: Int) async {
        guard canSort, let f = from.first else { return }
        var list = rows
        let moved = list[f]
        list.move(fromOffsets: from, toOffset: to)
        let dest = list.firstIndex(of: moved) ?? 0
        if case .group(let g, _, _) = moved {
            let src = g.source ?? "native"
            if shownSource == "all", section(list, at: dest) != src { refuse(moved.id); await load(app); return }
            let order = list.compactMap { r -> String? in if case .group(let x, _, _) = r, (x.source ?? "native") == src { return x.id }; return nil }
            let mine = groups.filter { ($0.source ?? "native") == src }.sorted { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
            var k = 0
            let next = groups.map { x -> ListGroup in if (x.source ?? "native") == src { defer { k += 1 }; return mine[k] }; return x }
            orderBusy = true; orderSaves += 1
            await savePrefs(app, ["groups": groupBodies(next)])
            orderBusy = false; orderSaves += 1
            return
        }
        guard let a = moved.agent, !moved.isPinned else { return }
        let pinnedEnd = list.lastIndex { if case .pins = $0 { return true }; return $0.isPinned } ?? -1
        if dest <= pinnedEnd { refuse(moved.id); await load(app); return }
        var part = list
        if shownSource == "all" {
            guard let start = list[..<dest].lastIndex(where: { if case .source = $0 { return true }; return false }),
                  case .source(let s) = list[start], s == a.listSource else { refuse(moved.id); await load(app); return }
            let end = list[(start + 1)...].firstIndex { if case .source = $0 { return true }; return false } ?? list.count
            part = Array(list[(start + 1)..<end])
        }
        var group: String?
        var ids: [String] = []
        var groupsOf: [String: Any] = [:]
        for r in part {
            switch r {
            case .group(let g, let members, let folded):
                group = g.id
                // A folded group's agents keep their place under its title.
                if folded { for m in members { ids.append(m.id); groupsOf[m.id] = g.id } }
            case .agent(let x, _, let p, _, _) where !p:
                ids.append(x.id); groupsOf[x.id] = group ?? NSNull()
            default: break
            }
        }
        let shown = Set(ids)
        var all = ids + agents.filter { !shown.contains($0.id) && !isPinned($0.id) }.map(\.id)
        for (i, x) in agents.enumerated() where !shown.contains(x.id) && isPinned(x.id) { all.insert(x.id, at: min(i, all.count)) }
        orderBusy = true; orderSaves += 1
        do {
            let r: ConversationsReply = try await app.client.call("POST", "conversations/reorder", json: JSONBody(["ids": all, "groups": groupsOf]))
            if let c = r.conversations { agents = c }
            orderBusy = false; orderSaves += 1
            await load(app)
        } catch { orderBusy = false; orderSaves += 1; await failed(app, error) }
    }
}
