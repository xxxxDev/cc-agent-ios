import SwiftUI

/// AttachmentPreview.vue: a panel as large as what it shows, over a dimmed page.
struct AttachmentViewer: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var scheme
    @State var file: PreviewFile
    let close: () -> Void

    @State private var loaded: Loaded?
    @State private var error: String?
    /// Fetched so far, while it is being shown, and while it is being saved.
    @State private var loading: (Int, Int)?
    @State private var saving: (Int, Int)?
    @State private var zoom = ImageZoom()
    @State private var asSource = false
    @State private var videoSize = CGSize(width: 300, height: 150)
    @AppStorage("cc-agent-text-preview-size") private var keptSize = ""
    @State private var dragFrom: CGSize?
    @State private var resizedAt = Date.distantPast
    @State private var saveTask: Task<Void, Never>?

    enum Loaded { case image(PreviewImage), text(String, cut: Bool), page(Data), media(URL), stream(URL) }

    private var siblings: [PreviewFile] { file.siblings }
    private var place: Int { siblings.firstIndex(of: file) ?? -1 }
    private var asPage: Bool { file.isHTML && !asSource }
    private var isText: Bool { file.kind == .text }
    private var panel: Color { scheme == .dark ? .black : Color(hex: 0xEFEFF4) }
    private var line: Color { DP.text }

    var body: some View {
        GeometryReader { g in
            let room = CGSize(width: max(0, g.size.width - 32), height: max(0, g.size.height + g.safeAreaInsets.bottom - 16 - max(16, g.safeAreaInsets.bottom)))
            ZStack(alignment: .top) {
                Color.black.opacity(0.86).ignoresSafeArea(edges: [.bottom, .horizontal])
                    .contentShape(Rectangle())
                    .onTapGesture { if Date().timeIntervalSince(resizedAt) > 0.3 { close() } }
                    .accessibilityHidden(true)
                body(room)
                    .frame(width: room.width, height: room.height)
                    .padding(.top, 16)
            }
            .frame(width: g.size.width)
        }
        .presentationBackground(.clear)
        .background { keys }
        .task(id: file.id) { await load() }
        // Closed: what was being saved has nowhere to be shown.
        .onDisappear { saveTask?.cancel() }
        .onChange(of: asSource) { _, _ in if isText, loaded != nil { showText() } }
        .accessibilityAddTraits(.isModal)
        .tint(DP.accent)
    }

    @ViewBuilder private func body(_ room: CGSize) -> some View {
        let text = textSize(room)
        PanelLayout(fixed: isText ? text : nil, least: file.kind == .audio ? 420 : 320) {
            VStack(spacing: 0) {
                bar
                if let saving { saveBar(saving) }
            }
            stage(CGSize(width: room.width - 2, height: max(60, room.height - 56 - (saving == nil ? 0 : 28))))
        }
        .background(panel)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .circular))
        .overlay { steps }
        .padding(1)
        .background { RoundedRectangle(cornerRadius: 16, style: .circular).fill(panel).shadow(color: .black.opacity(0.45), radius: 20, y: 10) }
        .overlay { RoundedRectangle(cornerRadius: 16, style: .circular).strokeBorder(line.opacity(0.18), lineWidth: 1).allowsHitTesting(false) }
        .overlay { if isText { resizers(text, room) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preview.panel")
    }

    // MARK: the bar

    private var bar: some View {
        HStack(spacing: 10) {
            Text(file.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading).help(file.name)
            Text(file.sizeText).font(.system(size: 11.67)).foregroundStyle(DP.text2).fixedSize()
            if siblings.count > 1 {
                Text("\(place + 1) / \(siblings.count)").font(.system(size: 11.67)).monospacedDigit().foregroundStyle(DP.text2).fixedSize()
                    .accessibilityIdentifier("preview.count")
            }
            if file.kind == .image {
                act("minus", L.t("縮小", "Zoom out"), off: zoom.scale <= 1) { zoom.step(-1) }
                act("plus", L.t("放大", "Zoom in"), off: zoom.scale >= ImageZoom.most) { zoom.step(1) }
            }
            if file.isHTML {
                act(asPage ? "chevron_left_slash_chevron_right" : "globe", asPage ? L.t("看原始碼", "Show source") : L.t("看網頁", "Show page")) { asSource.toggle() }
            }
            if file.local == nil { act("arrow_down_circle", L.t("下載檔案", "Download file")) { save() } }
            act("xmark", L.t("關閉", "Close")) { close() }
                // Close stands apart from download, so a tap meant for one does not hit the other.
                .padding(.leading, 14)
                .background(alignment: .leading) { Rectangle().fill(line.opacity(0.22)).frame(width: 1, height: 18).offset(x: 6) }
                .accessibilityIdentifier("preview.close")
        }
        .foregroundStyle(DP.text)
        .padding(.vertical, 10).padding(.leading, 16).padding(.trailing, 12)
    }

    private func act(_ icon: String, _ label: String, off: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            F7(icon, size: 18).frame(width: 34, height: 34).background(Circle().fill(line.opacity(0.1))).contentShape(Circle())
        }
        .buttonStyle(.plain).allowsHitTesting(!off).opacity(off ? 0.35 : 1)
        .help(label).accessibilityLabel(label)
    }

    private func saveBar(_ p: (Int, Int)) -> some View {
        HStack(spacing: 8) {
            Text(downloadText(p.0, p.1)).font(.system(size: 13)).monospacedDigit().foregroundStyle(DP.text2).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Capsule().fill(line.opacity(0.15)).frame(width: 96, height: 4)
                .overlay(alignment: .leading) { Capsule().fill(DP.accent).frame(width: 96 * (p.1 > 0 ? min(1, CGFloat(p.0) / CGFloat(p.1)) : 0), height: 4) }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.bottom, 10)
    }

    // MARK: what it shows

    @ViewBuilder private func stage(_ most: CGSize) -> some View {
        if let error { message(error).frame(minHeight: file.kind == .audio ? 64 : 120).frame(maxHeight: isText ? .infinity : nil, alignment: .top) }
        else {
            switch loaded {
            case .image(let i): ImageStage(image: i, zoom: zoom, most: most, swipe: { step($0) })
            case .text(let t, let cut):
                TextStage(file: file, text: t, cut: cut) { code in
                    UIPasteboard.general.string = code; app.say(L.t("已複製", "Copied"))
                }
            case .page(let d): PageView(data: d, key: file.id).background(.white).clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
            case .media(let u):
                if file.kind == .video {
                    let fit = min(1, most.width / max(1, videoSize.width), most.height / max(1, videoSize.height))
                    MediaView(url: u, video: true, size: { videoSize = $0 }, failed: { error = L.t("無法播放此影片", "Cannot play this video") })
                        .frame(width: videoSize.width * fit, height: videoSize.height * fit)
                        .frame(minHeight: 120).frame(maxWidth: .infinity).background(.black)
                } else {
                    MediaView(url: u, video: false, failed: { error = L.t("無法播放此音訊", "Cannot play this audio") })
                        .frame(height: 31).frame(maxWidth: .infinity)
                        .padding(.top, 36).padding(.bottom, 41).padding(.horizontal, siblings.count > 1 ? 56 : 16)
                }
            case .stream(let u): StreamedVideo(url: u, client: app.client).frame(width: most.width, height: min(most.height, most.width * 9 / 16)).background(.black)
            case nil:
                VStack(spacing: 10) {
                    ProgressView()
                    if let loading { Text(downloadText(loading.0, loading.1)).font(.system(size: 13)).monospacedDigit().foregroundStyle(DP.text2) }
                }
                .padding(isText ? 40 : 0)
                .frame(maxWidth: .infinity, minHeight: file.kind == .audio ? 64 : 120)
                .frame(maxHeight: isText ? .infinity : nil, alignment: .top)
            }
        }
    }
    private func message(_ t: String) -> some View {
        Text(t).font(.system(size: 14)).foregroundStyle(DP.text).frame(maxWidth: .infinity).padding(16)
    }

    @ViewBuilder private var steps: some View {
        if siblings.count > 1 {
            HStack {
                arrow("chevron_left", L.t("上一個檔案", "Previous file"), place > 0) { step(-1) }
                Spacer()
                arrow("chevron_right", L.t("下一個檔案", "Next file"), place < siblings.count - 1) { step(1) }
            }
            .padding(.horizontal, 8)
        }
    }
    private func arrow(_ icon: String, _ label: String, _ on: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { F7(icon, size: 20).foregroundStyle(.white).frame(width: 40, height: 40).background(Circle().fill(.black.opacity(0.55))).contentShape(Circle()) }
            .buttonStyle(.plain).opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on).accessibilityLabel(label)
    }

    /// ← → step, Esc closes.
    private var keys: some View {
        Group {
            Button("") { close() }.keyboardShortcut(.escape, modifiers: [])
            Button("") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
        }
        .opacity(0).accessibilityHidden(true)
    }

    private func step(_ d: Int) {
        let i = place + d
        guard place >= 0, siblings.indices.contains(i) else { return }
        var next = siblings[i]
        next.group = file.group
        zoom = ImageZoom(); asSource = false; loaded = nil; error = nil; loading = nil; saving = nil
        videoSize = CGSize(width: 300, height: 150)
        file = next
    }

    private func load() async {
        let f = file
        loaded = nil; error = nil; loading = nil
        if f.streams { loaded = .stream(app.client.url(f.path)); return }
        let failed: String = switch f.kind {
        case .video: L.t("無法播放此影片", "Cannot play this video")
        case .audio: L.t("無法播放此音訊", "Cannot play this audio")
        case .image: L.t("無法預覽此圖片", "Unable to preview this image")
        default: L.t("無法預覽此檔案", "Unable to preview this file")
        }
        do {
            let url = try await f.fetchToShow(app) { got, total in if f == file { loading = (got, total) } }
            guard !Task.isCancelled, f == file else { return }
            switch f.kind {
            case .image:
                guard let i = await PreviewImage.read(url, svg: f.ext == "svg") else { error = failed; return }
                guard f == file else { return }
                loaded = .image(i)
            case .text:
                // Only the first megabyte: a large log would otherwise be read whole to show a page of it.
                let (head, whole) = try await Task.detached {
                    let h = try FileHandle(forReadingFrom: url)
                    defer { try? h.close() }
                    return (try h.read(upToCount: 1 << 20) ?? Data(), (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
                }.value
                guard f == file else { return }
                source = (f.id, String(decoding: head, as: UTF8.self), whole > 1 << 20)
                page = f.isHTML ? try await Task.detached { try Data(contentsOf: url) }.value : nil
                guard f == file else { return }
                showText()
            default: loaded = .media(url)
            }
        } catch { if f == file, !Task.isCancelled { self.error = failed } }
    }
    @State private var source = ("", "", false)
    @State private var page: Data?
    private func showText() {
        if asPage, let page { loaded = .page(page) } else { loaded = .text(source.1, cut: source.2) }
    }

    private func save() {
        let f = file
        guard saving == nil else { return }
        if let u = f.onDevice { presentShareSheet(u); return }
        saving = (0, f.size)
        saveTask = Task {
            do {
                let u = try await f.fetch(app) { got, total in if f == file, saving != nil { saving = (got, total) } }
                if f == file, !Task.isCancelled { saving = nil; presentShareSheet(u) }
            } catch { if f == file, !Task.isCancelled { saving = nil; self.error = (error as? APIError)?.message ?? error.localizedDescription } }
        }
    }

    // MARK: a text panel's own size, dragged by any edge or corner

    private func textSize(_ room: CGSize) -> CGSize {
        let kept = keptSize.split(separator: "x").compactMap { Double($0) }
        if kept.count == 2 { return CGSize(width: min(kept[0], room.width) - 2, height: min(kept[1], room.height) - 2) }
        return CGSize(width: min(980, room.width) - 2, height: min(screenHeight * 0.86, room.height) - 2)
    }

    private var screenHeight: CGFloat { topController()?.view.window?.bounds.height ?? UIScreen.main.bounds.height }

    private func resizers(_ size: CGSize, _ room: CGSize) -> some View {
        ZStack {
            edge(.top, 0, -1, size, room); edge(.bottom, 0, 1, size, room); edge(.leading, -1, 0, size, room); edge(.trailing, 1, 0, size, room)
            edge(.topLeading, -1, -1, size, room); edge(.topTrailing, 1, -1, size, room); edge(.bottomLeading, -1, 1, size, room)
            edge(.bottomTrailing, 1, 1, size, room)
                .overlay(alignment: .bottomTrailing) {
                    Path { p in p.move(to: CGPoint(x: 10, y: 0)); p.addLine(to: CGPoint(x: 10, y: 10)); p.addLine(to: CGPoint(x: 0, y: 10)) }
                        .stroke(line.opacity(0.35), lineWidth: 2).frame(width: 11, height: 11).padding(.trailing, 3.5).padding(.bottom, 3.5).allowsHitTesting(false)
                }
        }
        .accessibilityHidden(true)
    }
    private func edge(_ at: Alignment, _ x: CGFloat, _ y: CGFloat, _ size: CGSize, _ room: CGSize) -> some View {
        Color.clear
            .frame(width: x == 0 ? nil : y == 0 ? 10 : 16, height: y == 0 ? nil : x == 0 ? 10 : 16)
            .contentShape(Rectangle())
            .padding(.horizontal, x == 0 ? 14 : -3).padding(.vertical, y == 0 ? 14 : -3)
            .gesture(
                // The panel stays centred: the opposite edge moves with the one dragged.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        let from = dragFrom ?? CGSize(width: size.width + 2, height: size.height + 2)
                        dragFrom = from
                        let w = max(min(320, room.width), min(from.width + 2 * x * v.translation.width, room.width))
                        let h = max(min(220, room.height), min(from.height + 2 * y * v.translation.height, room.height))
                        keptSize = "\(Int(w))x\(Int(h))"
                    }
                    .onEnded { _ in dragFrom = nil; resizedAt = Date() }
            )
            .onTapGesture(count: 2) { keptSize = "" }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: at)
    }
}

/// The bar over the stage: as wide as the wider of the two, never past the room there is.
private struct PanelLayout: Layout {
    var fixed: CGSize?
    var least: CGFloat

    private func sizes(_ p: ProposedViewSize, _ v: Subviews) -> (width: CGFloat, bar: CGFloat, stage: CGFloat) {
        let room = CGSize(width: (p.width ?? 396) , height: p.height ?? 800)
        if let fixed {
            let bar = v[0].sizeThatFits(ProposedViewSize(width: fixed.width, height: nil)).height
            return (fixed.width, bar, max(0, fixed.height - bar))
        }
        let barWidth = v[0].sizeThatFits(.unspecified).width
        let stageIdeal = v[1].sizeThatFits(ProposedViewSize(width: 0, height: nil))
        let width = min(room.width, max(min(least, room.width), barWidth, stageIdeal.width))
        let bar = v[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        return (width, bar, min(max(0, room.height - bar), v[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let s = sizes(proposal, subviews)
        return CGSize(width: s.width, height: s.bar + s.stage)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let s = sizes(proposal, subviews)
        subviews[0].place(at: b.origin, proposal: ProposedViewSize(width: s.width, height: s.bar))
        subviews[1].place(at: CGPoint(x: b.midX, y: b.minY + s.bar), anchor: .top, proposal: ProposedViewSize(width: s.width, height: s.stage))
    }
}
