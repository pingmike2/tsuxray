import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var tunnel: TunnelManager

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
    }
}

// MARK: - 主页

struct HomeView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var tunnel: TunnelManager
    @State private var showLog = false

    var body: some View {
        NavigationView {
            List {
                Section {
                    if let node = state.activeNode {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(node.title).font(.headline)
                            Text("\(node.typeLabel) · \(node.endpoint)")
                                .font(.subheadline).foregroundColor(.secondary)
                            if node.isTsubasa {
                                Text("FEC \(node.fec ? "开" : "关") · 混淆 \(node.obfs ? "开" : "关")"
                                     + " · 传输 \(node.transport) · paths \(node.paths)")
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
                        Text(tunnel.connecting ? "连接中…" : tunnel.statusText)
                            .foregroundColor(tunnel.connected ? .green : .secondary)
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
                    if let problem = tunnel.problem {
                        Text(problem).font(.footnote).foregroundColor(.red)
                    }
                    if tunnel.connected && !tunnel.channel.isEmpty && tunnel.channel != "ok" {
                        Text("读不到隧道状态：\(tunnel.channel)（模式 \(tunnel.activeMode.isEmpty ? "?" : tunnel.activeMode)）")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if !tunnel.warnings.isEmpty {
                        Text(tunnel.warnings.joined(separator: "\n"))
                            .font(.caption).foregroundColor(.orange)
                    }
                }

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

    /// 点一行就把这个节点设为当前节点；正在连着的话给一个"断开并重连"
    private func select(_ node: Node) {
        state.activeNodeID = node.id
        if tunnel.connected || tunnel.connecting {
            switchedWhileConnected = node
        }
    }

    var body: some View {
        NavigationView {
            List {
                ForEach(state.nodes) { node in
                    HStack(spacing: 6) {
                        Button {
                            select(node)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: state.activeNode?.id == node.id
                                      ? "largecircle.fill.circle" : "circle")
                                    .foregroundColor(.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(node.title).foregroundColor(.primary)
                                    Text("\(node.typeLabel) · \(node.endpoint)")
                                        .font(.caption).foregroundColor(.secondary)
                                    if let ms = tunnel.nodeLatency[node.id] {
                                        Text(ms > 0 ? "\(ms) ms" : (node.isTsubasa ? "超时" : "未测（只支持 tsubasa 节点）"))
                                            .font(.caption)
                                            .foregroundColor(ms > 0 ? .green : .secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button {
                            editing = node
                        } label: {
                            Image(systemName: "pencil")
                                .foregroundColor(.accentColor)
                                .padding(.leading, 4)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .onDelete { indexSet in
                    for index in indexSet { state.remove(state.nodes[index]) }
                }
            }
            .navigationTitle("节点")
            .alert(item: $switchedWhileConnected) { node in
                Alert(
                    title: Text("已切换到 \(node.title)"),
                    message: Text("VPN 正在连接，断开并按新节点重连？"),
                    primaryButton: .default(Text("断开并重连")) {
                        tunnel.disconnect()
                        let settings = state.settings
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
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
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button(tunnel.probing ? "测速中…" : "节点测速") {
                            Task { await tunnel.probeNodes(state.nodes) }
                        }
                        .disabled(tunnel.probing || state.nodes.isEmpty)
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
