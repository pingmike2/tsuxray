import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var tunnel: TunnelManager
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("主页", systemImage: "bolt.horizontal.circle") }
            NodesView()
                .tabItem { Label("节点", systemImage: "list.bullet.rectangle") }
            GroupsView()
                .tabItem { Label("分组", systemImage: "square.stack.3d.up") }
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        // App 被杀过再打开、或从别的 VPN 切回来时，TunnelManager 手里的
        // coreNodeNames 是空的（它只在 connect 里填）。那样点节点会判成
        // 「不支持无感切换」而弹出断开重连。这里拿 AppState 的节点表补回来。
        .task { tunnel.rebuildNames(nodes: state.nodes, groups: state.groups,
                                    settings: state.settings, active: state.activeNode) }
        .onChange(of: state.nodes) { _ in
            tunnel.rebuildNames(nodes: state.nodes, groups: state.groups,
                                settings: state.settings, active: state.activeNode)
        }
        // 长时间后台回来：App 被挂起期间状态通知可能全错过，轮询也停过。
        // 回前台重新 load 一次系统配置并立刻刷新，别拿后台前的状态当现在。
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task {
                    await tunnel.load()
                    tunnel.rebuildNames(nodes: state.nodes, groups: state.groups,
                                        settings: state.settings, active: state.activeNode)
                    await tunnel.refresh()
                }
            }
        }
    }
}

// MARK: - 主页

struct HomeView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var tunnel: TunnelManager
    @State private var showLog = false
    @State private var switchedWhileConnected: Node?
    @State private var speedTesting = false
    @State private var speedResult = ""

    var body: some View {
        NavigationView {
            List {
                Section {
                    if let node = state.activeNode {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(node.title).font(.headline)
                                if tunnel.connected, !tunnel.liveActive.isEmpty,
                                   tunnel.liveActive != tunnel.coreName(of: node) {
                                    // 无感切换还没落地 / 失败：显示核心实际在用的
                                    Text("实际：\(tunnel.liveActive)")
                                        .font(.caption).foregroundColor(.orange)
                                }
                            }
                            Text("\(node.typeLabel) · \(node.endpoint)")
                                .font(.subheadline).foregroundColor(.secondary)
                            if node.isTsubasa {
                                Text(node.coreSummary + " · FEC \(node.fec ? "开" : "关") · paths \(node.paths)")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        Text("还没有节点，去「节点」页粘贴 tsubasa:// 或 vless:// 链接")
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    if state.nodes.count > 1 {
                        Menu {
                            ForEach(state.nodes) { node in
                                Button("\(node.title) ‹\(node.typeLabel)›") {
                                    state.activeNodeID = node.id
                                    if tunnel.connected {
                                        if !tunnel.switchLive(to: node, settings: state.settings,
                                                              nodes: state.nodes, groups: state.groups) {
                                            // 普通节点（Xray）没有热切换：只能重连
                                            switchedWhileConnected = node
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Label("切换节点", systemImage: "arrow.left.arrow.right.circle")
                                Spacer()
                                Text(state.activeNode?.title ?? "")
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    HStack {
                        Text("状态")
                        Spacer()
                        // 系统说已连接但状态已过期/核心无响应：不能再显示绿色「已连接」
                        Text(tunnel.connected && tunnel.tunnelStale ? "已连接（无响应）"
                             : (tunnel.connecting ? "连接中…" : tunnel.statusText))
                            .foregroundColor(tunnel.connected && tunnel.tunnelStale ? .red
                                             : (tunnel.connected ? .green : .secondary))
                    }
                    if tunnel.connected && tunnel.bytesDown > 0 {
                        HStack {
                            Text("流量")
                            Spacer()
                            Text("↑ \(bytes(tunnel.bytesUp))  ↓ \(bytes(tunnel.bytesDown))")
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                    if tunnel.connected && (tunnel.speedDown > 0 || tunnel.speedUp > 0) {
                        HStack {
                            Text("速率")
                            Spacer()
                            Text("↑ \(rate(tunnel.speedUp))/s  ↓ \(rate(tunnel.speedDown))/s")
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                    if tunnel.connected && tunnel.rttMs > 0 {
                        HStack {
                            Text("延迟")
                            Spacer()
                            Text(String(format: "%.0f ms", tunnel.rttMs)
                                 + (tunnel.minRttMs > 0 ? String(format: "（最低 %.0f）", tunnel.minRttMs) : ""))
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                    if tunnel.connected && tunnel.btlbwMbps > 0 {
                        HStack {
                            Text("估计带宽")
                            Spacer()
                            Text(String(format: "%.1f Mbps", tunnel.btlbwMbps))
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                    if tunnel.connected && tunnel.lossPct > 0.05 {
                        HStack {
                            Text("丢包")
                            Spacer()
                            Text(String(format: "%.1f%%", tunnel.lossPct))
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                    if tunnel.connected, let delay = tunnel.tunnelDelayMs {
                        HStack {
                            Text("延迟")
                            Spacer()
                            Text("\(delay) ms")
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                    if tunnel.connected && tunnel.lossPct > 1, let node = state.activeNode,
                       node.isTsubasa, !node.cc, state.settings.autoCC {
                        Button("丢包 \(String(format: "%.1f", tunnel.lossPct))%：开 Copa 并重连") {
                            applyCC(node)
                        }
                        .font(.footnote)
                    }
                    if tunnel.connected {
                        Button(speedTesting ? "测速中…" : "测速（下载 10 MB）") { runSpeedTest() }
                            .disabled(speedTesting)
                        if !speedResult.isEmpty {
                            Text(speedResult).font(.footnote).foregroundColor(.secondary)
                        }
                    }
                    Button(action: toggle) {
                        HStack {
                            Spacer()
                            Text(tunnel.connected || tunnel.connecting ? "断开" : "连接")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .disabled(tunnel.busy || state.activeNode == nil || state.settings.ruleMode == 2)
                    if state.settings.ruleMode == 2 {
                        Text("「全局直连」不连 VPN，流量直接走本地网络。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    if tunnel.connected, let problem = tunnel.problem {
                        Text(problem).font(.footnote).foregroundColor(.red)
                    }
                    if let notice = tunnel.switchNotice {
                        Text(notice).font(.footnote).foregroundColor(.secondary)
                    }
                    if tunnel.connected && !tunnel.channel.isEmpty && tunnel.channel != "ok" {
                        Text(tunnel.channel)
                            .font(.caption).foregroundColor(.secondary)
                    }
                    if !tunnel.warnings.isEmpty {
                        Text(tunnel.warnings.joined(separator: "\n"))
                            .font(.caption).foregroundColor(.orange)
                    }
                }

                Section("多路径") { ForEach(Array(tunnel.paths.enumerated()), id: \.offset) { i, p in let sent=(p["sent"] as? NSNumber)?.doubleValue ?? 0; let recv=(p["received"] as? NSNumber)?.doubleValue ?? 0; let total=max(1,tunnel.paths.reduce(0.0){$0+(($1["sent"] as? NSNumber)?.doubleValue ?? 0)+(($1["received"] as? NSNumber)?.doubleValue ?? 0)}); HStack { Text("\(i+1)"); Circle().fill((p["active"] as? Bool)==true ? Color.green : Color.gray).frame(width:8,height:8); Text((p["active"] as? Bool)==true ? "活跃" : "待命"); ProgressView(value:(sent+recv)/total).tint(.green).frame(maxWidth:.infinity); Text("\((p["rtt_ms"] as? NSNumber)?.intValue ?? 0) ms"); Spacer(); Text(String(format:"%.0f|%.0f",(sent+recv)/total*100,((p["loss"] as? NSNumber)?.doubleValue ?? 0)*100)) } } }
                Section {
                    Button("日志") { showLog = true }
                    let recent = tunnel.log.suffix(3)
                    if !recent.isEmpty {
                        Text(recent.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(4)
                    }
                }
            }
            .navigationTitle("TsuXray")
            .sheet(isPresented: $showLog) {
                LogView().environmentObject(tunnel)
            }
            .alert(item: $switchedWhileConnected) { node in
                Alert(
                    title: Text("切换到 \(node.title)"),
                    message: Text("这个节点所在的核心不支持无感切换，需要断开重连。"),
                    primaryButton: .default(Text("断开并重连")) {
                        tunnel.disconnect()
                        let settings = state.settings
                        let nodes = state.nodes
                        let groups = state.groups
                        Task {
                            // 等旧隧道真正停下再连，固定 sleep 猜时间会撞上
                            // 还没断开的 session，start 是空操作、实际还是旧节点
                            _ = await tunnel.waitDisconnected()
                            await tunnel.connect(node: node, settings: settings,
                                                 nodes: nodes, groups: groups)
                        }
                    },
                    secondaryButton: .cancel(Text("取消")) {
                        state.activeNodeID = state.nodes.first { $0.title == tunnel.liveActive }?.id
                    }
                )
            }
        }
        .navigationViewStyle(.stack)
    }

    private func toggle() {
        if tunnel.connected || tunnel.connecting {
            tunnel.disconnect()
            return
        }
        guard let node = state.activeNode else { return }
        let settings = state.settings
        Task { await tunnel.connect(node: node, settings: settings, nodes: state.nodes, groups: state.groups) }
    }

    /// 丢包高时一键开 Copa：改节点 → 重连生效。
    private func applyCC(_ node: Node) {
        var copy = node
        copy.cc = true
        state.update(copy)
        if tunnel.connected { tunnel.disconnect() }
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            await tunnel.connect(node: copy, settings: state.settings, nodes: state.nodes, groups: state.groups)
        }
    }

    /// 走当前隧道下载 10MB 测真实速度（在 App 里跑，流量本来就过 VPN）。
    private func runSpeedTest() {
        speedTesting = true
        speedResult = ""
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=10000000") else {
            speedTesting = false
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let start = Date()
        URLSession.shared.dataTask(with: req) { data, _, err in
            DispatchQueue.main.async {
                let dt = Date().timeIntervalSince(start)
                if let d = data, dt > 0 {
                    speedResult = String(format: "实测 %.2f MB/s（%.1f Mbps）",
                                         Double(d.count) / dt / 1_048_576,
                                         Double(d.count) * 8 / dt / 1_000_000)
                } else {
                    speedResult = "测速失败：\(err?.localizedDescription ?? "超时")"
                }
                speedTesting = false
            }
        }.resume()
    }

    private func rate(_ value: Int64) -> String { bytes(value) }

    private func bytes(_ value: Int64) -> String {
        let units = ["B", "KB", "MB", "GB"]
        var size = Double(value)
        var index = 0
        while size >= 1024 && index < units.count - 1 {
            size /= 1024
            index += 1
        }
        return String(format: "%.1f%@", size, units[index])
    }
}

struct LogView: View {
    @EnvironmentObject var tunnel: TunnelManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List(tunnel.log, id: \.self) { line in
                Text(line).font(.system(.caption, design: .monospaced))
            }
            .navigationTitle("日志")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 节点

struct NodesView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var tunnel: TunnelManager
    @State private var showImport = false
    @State private var editing: Node?
    @State private var showNewMenu = false
    @State private var switchedWhileConnected: Node?

    /// 点卡片把这个节点设为当前节点。连着的时候：tsubasa 无感切换；普通节点才重连。
    private func select(_ node: Node) {
        state.activeNodeID = node.id
        if tunnel.connected,
           !tunnel.switchLive(to: node, settings: state.settings,
                              nodes: state.nodes, groups: state.groups) {
            switchedWhileConnected = node
        }
    }

    var body: some View {
        NavigationView {
            List {
                if state.nodes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有节点")
                            .font(.headline)
                        Text("左上角「导入」粘贴分享链接，或右上角 + 手动添加。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .padding(.vertical, 8)
                }
                ForEach(state.nodes) { node in
                    NodeCard(node: node, isActive: state.activeNode?.id == node.id,
                             latency: tunnel.nodeLatency[node.id])
                        .contentShape(Rectangle())
                        .onTapGesture { select(node) }
                        .contextMenu {
                            Button("编辑") { editing = node }
                            Button("设为当前节点") { select(node) }
                            if let index = state.nodes.firstIndex(where: { $0.id == node.id }) {
                                Button("删除", role: .destructive) { state.remove(state.nodes[index]) }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                if let index = state.nodes.firstIndex(where: { $0.id == node.id }) {
                                    state.remove(state.nodes[index])
                                }
                            } label: { Label("删除", systemImage: "trash") }
                            Button { editing = node } label: { Label("编辑", systemImage: "pencil") }
                                .tint(.blue)
                        }
                        .padding(.vertical, 4)
                }
            }
            .navigationTitle("节点")
            .task {
                // 进页面时还没测过就自动测一次，省得手动找按钮
                if tunnel.nodeLatency.isEmpty, !state.nodes.isEmpty, !tunnel.probing {
                    await tunnel.probeNodes(state.nodes)
                }
            }
            .alert(item: $switchedWhileConnected) { node in
                Alert(
                    title: Text("已切换到 \(node.title)"),
                    message: Text("VPN 正在连接，断开并按新节点重连？"),
                    primaryButton: .default(Text("断开并重连")) {
                        tunnel.disconnect()
                        let settings = state.settings
                        Task {
                            _ = await tunnel.waitDisconnected()
                            await tunnel.connect(node: node, settings: settings, nodes: state.nodes, groups: state.groups)
                        }
                    },
                    secondaryButton: .cancel(Text("稍后"))
                )
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("导入") { showImport = true }
                }
                // 测速是常用操作，做成导航栏上的常驻按钮，不藏在菜单里
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await tunnel.probeNodes(state.nodes) }
                    } label: {
                        if tunnel.probing {
                            ProgressView()
                        } else {
                            Text("测速")
                        }
                    }
                    .disabled(tunnel.probing || state.nodes.isEmpty)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button("清除延迟结果") { tunnel.clearLatency() }
                        Button("手动添加") { editing = Node() }
                        ForEach(["tsubasa", "vless", "vmess", "trojan", "ss", "socks"], id: \.self) { type in
                            Button(type.uppercased()) {
                                var node = Node()
                                node.type = type
                                node.port = type == "tsubasa" ? 20000 : (type == "ss" ? 8388 : 443)
                                editing = node
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showImport) {
                ImportView().environmentObject(state)
            }
            .sheet(item: $editing) { node in
                NodeEditorView(node: node).environmentObject(state)
            }
        }
        .navigationViewStyle(.stack)
    }
}

/// 节点卡片：当前节点有高亮边框，右侧是延迟（按快慢着色）
struct NodeCard: View {
    let node: Node
    let isActive: Bool
    let latency: Int64?

    private var latencyColor: Color {
        guard let latency, latency > 0 else { return .secondary }
        if latency < 150 { return .green }
        if latency < 400 { return .orange }
        return .red
    }

    private var latencyText: String? {
        guard let latency else { return nil }
        return latency > 0 ? "\(latency) ms" : "超时"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundColor(isActive ? .accentColor : .secondary)

            VStack(alignment: .leading, spacing: 3) {
                Text(node.title)
                    .font(.headline)
                    .foregroundColor(.primary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 3) {
                if let latencyText {
                    Text(latencyText)
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .foregroundColor(latencyColor)
                    Text("")
                        .font(.caption2)
                        .foregroundColor(.accentColor)
                } else {
                    Text(isActive ? "" : "未测速")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)

    }
}

struct ImportView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var subscription = ""
    @State private var message: String?
    @State private var fetching = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("粘贴链接（可多行，也可以是 base64 订阅内容）")) {
                    TextEditor(text: $text)
                        .frame(minHeight: 140)
                        .font(.system(.footnote, design: .monospaced))
                }
                Section(header: Text("订阅链接（http/https）")) {
                    TextField("https://…", text: $subscription)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                    Button(fetching ? "拉取中…" : "拉取并导入") { fetchSubscription() }
                        .disabled(fetching || subscription.isEmpty)
                }
                if let message {
                    Section { Text(message).font(.footnote).foregroundColor(.secondary) }
                }
                Section {
                    Button("导入上面的文本") { importText() }
                        .disabled(text.isEmpty)
                }
            }
            .navigationTitle("导入节点")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func importText() {
        do {
            let nodes = try LinkCodec.parse(text)
            for node in nodes { state.add(node) }
            message = "导入 \(nodes.count) 个节点"
            text = ""
        } catch {
            message = error.localizedDescription
        }
    }

    private func fetchSubscription() {
        guard let url = URL(string: subscription.trimmingCharacters(in: .whitespaces)) else {
            message = "订阅链接不对"
            return
        }
        fetching = true
        message = nil
        URLSession.shared.dataTask(with: url) { data, _, error in
            Task { @MainActor in
                fetching = false
                if let error {
                    message = error.localizedDescription
                    return
                }
                guard let data, let body = String(data: data, encoding: .utf8) else {
                    message = "订阅内容为空"
                    return
                }
                do {
                    let nodes = try LinkCodec.parse(body)
                    for node in nodes { state.add(node) }
                    message = "从订阅导入 \(nodes.count) 个节点"
                } catch {
                    message = error.localizedDescription
                }
            }
        }.resume()
    }
}
