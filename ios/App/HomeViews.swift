import SwiftUI
import UIKit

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
            MeshView()
                .tabItem { Label("组网", systemImage: "network") }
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
                                Text(node.coreSummary + " · FEC \(node.fec ? "开" : "关") · paths \(state.settings.paths)")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        Text("还没有节点，去「节点」页粘贴 tsubasa:// 链接")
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
                    // 固定显示：不随采样值/连接状态增删行，没数据时显示占位，
                    // 避免连接成功后流量、延迟、带宽、丢包等项一闪一闪。
                    statRow("流量", sessionActive ? "↑ \(bytes(tunnel.bytesUp))  ↓ \(bytes(tunnel.bytesDown))" : "—")
                    statRow("速率", sessionActive ? "↑ \(rate(tunnel.speedUp))/s  ↓ \(rate(tunnel.speedDown))/s" : "—")
                    statRow("延迟", latencyText)
                    statRow("估计带宽", sessionActive && tunnel.btlbwMbps > 0
                            ? String(format: "%.1f Mbps", tunnel.btlbwMbps) : "—")
                    statRow("丢包", sessionActive ? String(format: "%.1f%%", tunnel.lossPct) : "—")
                    Button(speedTesting ? "测速中…" : "测速（下载 10 MB）") { runSpeedTest() }
                        .disabled(speedTesting || !tunnel.connected)
                    if !speedResult.isEmpty {
                        Text(speedResult).font(.footnote).foregroundColor(.secondary)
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
                    // 没连上也要显示：connect() 提前返回（节点校验不过 / 密钥派生失败）
                    // 时只设 problem，以前这里要 connected 才显示，看起来就是点连接毫无反应。
                    if let problem = tunnel.problem {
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

                Section("多路径") {
                    // 行数始终按配置的 paths 固定：未连接时全部灰色「待命」，
                    // 连上后逐路更新为活跃/待命、延迟、占比与丢包。
                    ForEach(pathRows) { row in
                        pathRow(row)
                    }
                }
                Section {
                    Button("日志") { showLog = true }
                    let recent = Array(tunnel.log.suffix(3).reversed())
                    if !recent.isEmpty {
                        Text(recent.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(4)
                    }
                }
            }
            .navigationTitle("TsuBasa")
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

    private var sessionActive: Bool { tunnel.connected || tunnel.connecting }

    private func statRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .font(.system(.footnote, design: .monospaced))
                .foregroundColor(value == "—" ? .secondary : .primary)
        }
    }

    private var latencyText: String {
        guard sessionActive else { return "—" }
        if tunnel.rttMs > 0 {
            return String(format: "%.0f ms", tunnel.rttMs)
                + (tunnel.minRttMs > 0 ? String(format: "（最低 %.0f）", tunnel.minRttMs) : "")
        }
        if let delay = tunnel.tunnelDelayMs { return "\(delay) ms" }
        return "—"
    }

    private struct PathRow: Identifiable {
        let id: Int
        let active: Bool
        let dead: Bool
        let rttMs: Int?
        let sent: Double
        let received: Double
        let loss: Double?
    }

    private var configuredPaths: Int { max(1, min(4, state.settings.paths)) }

    private var pathRows: [PathRow] {
        let configured = configuredPaths
        let live = tunnel.connected ? tunnel.paths : []
        let count = max(configured, live.count)
        return (0..<count).map { i in
            if i < live.count {
                let p = live[i]
                return PathRow(
                    id: i,
                    active: (p["active"] as? Bool) == true,
                    dead: (p["dead"] as? Bool) == true,
                    rttMs: (p["rtt_ms"] as? NSNumber)?.intValue,
                    sent: (p["sent"] as? NSNumber)?.doubleValue ?? 0,
                    received: (p["received"] as? NSNumber)?.doubleValue ?? 0,
                    loss: (p["loss"] as? NSNumber)?.doubleValue)
            }
            // paths == 1 时核心不返回逐路数组，用整体统计作为唯一通道；
            // 刚连上还没拿到首份逐路状态时也先让第 1 路顶上。
            if i == 0 && tunnel.connected {
                return PathRow(
                    id: i, active: true, dead: false,
                    rttMs: tunnel.rttMs > 0 ? Int(tunnel.rttMs.rounded()) : nil,
                    sent: Double(tunnel.bytesUp),
                    received: Double(tunnel.bytesDown),
                    loss: tunnel.lossPct)
            }
            return PathRow(id: i, active: false, dead: false, rttMs: nil,
                           sent: 0, received: 0, loss: nil)
        }
    }

    private var pathTotal: Double {
        max(1, pathRows.reduce(0.0) { $0 + $1.sent + $1.received })
    }

    private func pathRow(_ row: PathRow) -> some View {
        let color: Color = row.dead ? .red : (row.active ? .green : .gray)
        let label = row.dead ? "断开" : (row.active ? "活跃" : "待命")
        let share = min(1, (row.sent + row.received) / pathTotal)
        let hasStats = row.active || row.sent + row.received > 0 || row.loss != nil
        let loss = (row.loss ?? 0) * 100
        return HStack {
            Text("\(row.id + 1)")
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .foregroundColor(row.active ? .primary : .secondary)
            ProgressView(value: share)
                .tint(color)
                .frame(maxWidth: .infinity)
            Text(row.rttMs.map { "\($0) ms" } ?? "— ms")
                .foregroundColor(row.active ? .primary : .secondary)
            Spacer()
            Text(hasStats ? String(format: "%.0f|%.0f", share * 100, loss) : "—|—")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
        }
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
    @State private var copied = false

    private var displayedText: String {
        // 列表里是倒序显示的（最新在上），复制保持与屏幕看到的一致
        tunnel.log.reversed().joined(separator: "\n")
    }

    var body: some View {
        NavigationView {
            List(Array(tunnel.log.reversed()), id: \.self) { line in
                Text(line).font(.system(.caption, design: .monospaced))
            }
            .navigationTitle("日志")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = displayedText
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copied = false
                        }
                    }
                    .disabled(tunnel.log.isEmpty)
                }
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
                        ForEach(["tsubasa"], id: \.self) { type in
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
