import SwiftUI

/// One machine of the Terminal tab over the list (TerminalHostPage.vue with HostPanel.vue):
/// back, the name, the switch between its terminals and its files once one is chosen; before
/// that what the machine is and the two ways in.
struct TerminalHostPage: View {
    @Environment(AppState.self) private var app
    let route: HostRoute
    @State private var mode: String
    @State private var hosts: [TerminalHostItem] = []
    @State private var status = ""
    @State private var error: String?
    @State private var loaded = false
    @Environment(\.closeDetail) private var closeDetail

    init(route: HostRoute) {
        self.route = route
        _mode = State(initialValue: route.mode)
    }

    private var host: TerminalHostItem? { hosts.first { $0.id == route.id } }
    private var localName: String { hosts.first { $0.isLocal }?.name ?? "" }

    var body: some View {
        Group {
            if let host {
                switch mode {
                case "ssh": TerminalTabs(host: host).ignoresSafeArea(.container, edges: .bottom)
                case "sftp": HostSftpView(hostId: host.id, hostName: host.title, localName: localName)
                default: overview(host)
                }
            } else if let error {
                Text(error).font(.system(size: 17)).foregroundStyle(DP.text2).padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(DP.page.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(host?.title ?? "")
        .toolbar(.hidden, for: .tabBar)
        .coversTabBar(app)
        .toolbar {
            if let closeDetail {
                ToolbarItem(placement: .topBarLeading) {
                    Button { closeDetail() } label: { F7("chevron_left") }.accessibilityLabel(L.t("返回", "Back")).accessibilityIdentifier("host.back")
                }
            }
            if let host, !mode.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { modeSwitch(host) }
            }
        }
        .task { await load() }
    }

    /// The navbar's segmented switch; a phone shows the icons only, a computer the names too.
    private func modeSwitch(_ host: TerminalHostItem) -> some View {
        HStack(spacing: 0) {
            ForEach([("ssh", host.isLocal ? L.t("終端機", "Terminal") : "SSH", "terminal"),
                     ("sftp", host.isLocal ? L.t("檔案", "Files") : "SFTP", "folder")], id: \.0) { m, label, icon in
                Button { mode = m } label: {
                    HStack(spacing: 6) {
                        F7(icon, size: 18)
                        if app.wide { Text(label).font(.system(size: 14, weight: .medium)) }
                    }
                    .foregroundStyle(DP.text)
                        .frame(minWidth: 48).padding(.horizontal, app.wide ? 12 : 0).frame(height: 30)
                        .background { if mode == m { Capsule().fill(Color.mode(0xFFFFFF, 0xFFFFFF, alpha: 0.18, 1)).shadow(color: .black.opacity(0.12), radius: 2, y: 1) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityAddTraits(mode == m ? .isSelected : [])
                .accessibilityIdentifier("host.mode." + m)
            }
        }
        .padding(2)
    }

    /// .host-overview: the 72 pt icon box with its light, the name, the address, how many
    /// terminals are open, and the two buttons.
    private func overview(_ host: TerminalHostItem) -> some View {
        VStack(spacing: 6) {
            F7(host.isLocal ? "device_laptop" : "desktopcomputer", size: 36).foregroundStyle(DP.text)
                .frame(width: 72, height: 72)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.gray.opacity(0.18)))
                .overlay(alignment: .bottomTrailing) {
                    if !status.isEmpty {
                        Circle().fill(status == "online" ? DP.green : DP.grey).frame(width: 16, height: 16)
                            .overlay(Circle().stroke(DP.page, lineWidth: 3)).offset(x: 3, y: 3)
                            .accessibilityLabel(status == "online" ? L.t("已連線", "Connected") : L.t("未連線", "Not connected"))
                    }
                }
                .padding(.bottom, 8)
            Text(host.title).font(.system(size: 20, weight: .bold)).foregroundStyle(DP.text)
            Text(host.address).font(.system(size: 14)).foregroundStyle(DP.grey)
            if let n = host.tabs?.count, n > 0 {
                Text(SftpText.fmt("{n} 個終端機開著", "{n} terminals open", ["n": "\(n)"])).font(.system(size: 14)).foregroundStyle(DP.grey)
            }
            HStack(spacing: 10) {
                Button { mode = "ssh" } label: {
                    HStack(spacing: 8) { F7("terminal", size: 20); Text(host.isLocal ? L.t("開啟終端機", "Open the terminal") : L.t("SSH 連線", "Connect with SSH")) }
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.page)
                        .padding(.horizontal, 22).frame(height: 44)
                        .background(Capsule().fill(DP.text))
                }
                .accessibilityIdentifier("host.open.ssh")
                Button { mode = "sftp" } label: {
                    HStack(spacing: 8) { F7("folder", size: 20); Text(host.isLocal ? L.t("瀏覽檔案", "Browse files") : L.t("SFTP 檔案", "SFTP files")) }
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(DP.text)
                        .padding(.horizontal, 22).frame(height: 44)
                        .background(Capsule().fill(DP.text.opacity(0.15)))
                }
                .accessibilityIdentifier("host.open.sftp")
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16).padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        do {
            let r: HostsReply = try await app.client.get("hosts")
            hosts = r.hosts ?? []
            error = host == nil ? hostMessage("找不到這台主機") : nil
        } catch { self.error = hostMessage(errorText(error)) }
        loaded = true
        if let host, !host.isLocal, let r = try? await app.client.get("hosts/status", as: JSONValue.self) {
            status = r["status"]?[route.id]?.string ?? ""
        }
    }
}
