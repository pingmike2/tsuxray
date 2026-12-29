import SwiftUI
import UIKit
import TsuxrayCore

struct NodeEditorView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var node: Node
    @State private var isNew: Bool
    @State private var shareText: String?

    private let types = ["tsubasa", "vless", "vmess", "trojan", "ss", "socks"]
    private let networks = ["tcp", "ws", "grpc", "http"]
    private let securities = ["", "tls", "reality"]
    private let transports = ["auto", "udp", "faketcp", "faketcp-auto"] // 312 无 tcp 通道，旧 tcp 导入时归一 faketcp

    init(node: Node) {
        _node = State(initialValue: node)
        _isNew = State(initialValue: node.server.isEmpty)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("基本")) {
                    TextField("备注", text: $node.name)
                    TextField("服务器", text: $node.server)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    HStack {
                        Text("端口")
                        TextField("20000", value: $node.port, formatter: NumberFormatter())
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("类型", selection: $node.type) {
                        ForEach(types, id: \.self) { Text($0.uppercased()).tag($0) }
                    }
                }

                if node.isTsubasa {
                    Section(header: Text("tsubasa 隧道")) {
                        SecureField("密码", text: $node.password)
                        Toggle("FEC 前向纠错", isOn: $node.fec)
                        Toggle("混淆 obfs", isOn: $node.obfs)
                            .disabled(!node.look.isEmpty)
                        if !node.look.isEmpty {
                            Text("开着 look 伪装时混淆不生效（两者不共用）")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Toggle("Streams (TCP 绕 FEC)", isOn: $node.streams)
                        Picker("Copa 拥塞控制", selection: Binding(
                            get: { node.ccMode }, set: { node.ccMode = $0 })) {
                            Text("自动").tag("auto")
                            Text("开").tag("on")
                            Text("关").tag("off")
                        }
                        if node.ccMode == "auto" {
                            Text("自动：按上次实测丢包决定，丢包 ≥2% 开 Copa，没数据关（默认关）")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Picker("传输", selection: $node.transport) {
                            ForEach(transports, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Section(
                        header: Text("look 伪装 / 313 服务端"),
                        footer: Text("""
                        look：QUIC 伪装。开着时混淆不生效（两者不共用），服务端 313.43 一键脚本默认开启。
                        伪装域名可留空：313.43 客户端按密码+服务器自动从 16 个 HTTP/3 站点选站并在被拦时换站/换端口。
                        """)) {
                        Picker("伪装 look", selection: $node.look) {
                            Text("关").tag("")
                            Text("quic (UDP，推荐)").tag("quic")
                            Text("tls (TCP)").tag("tls")
                        }
                        Toggle("浏览器 hello (hello=browser)", isOn: Binding(
                            get: { node.helloBrowser }, set: { node.helloBrowser = $0 }))
                            .disabled(node.look.isEmpty)
                        if node.look.isEmpty {
                            Text("hello 只在 look 伪装开着时生效；服务端升到 313 后打开")
                                .font(.caption).foregroundColor(.secondary)
                        } else if node.helloBrowser {
                            Text("连接与节点探测都按浏览器式 hello 握手（服务端需 313）")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        TextField("伪装域名 (sni，留空=自动选站)", text: $node.sni)
                            .autocapitalization(.none).disableAutocorrection(true)
                            .disabled(node.look.isEmpty)
                        if node.look == "quic" && node.effectiveSNI != node.sni {
                            Text("313.43: google/youtube/facebook 域名易被拦截，连接时改用自动选站（留空）")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        TextField("端口跳跃 hop（如 10m，空=关）", text: $node.hop)
                            .autocapitalization(.none).disableAutocorrection(true)
                        TextField("上行限速 max-rate（如 30M，空=不限）", text: $node.maxRate)
                            .autocapitalization(.none).disableAutocorrection(true)
                        SecureField("中转密码 via（空=直连）", text: $node.via)
                    }
                }

                if node.type == "vless" || node.type == "vmess" || node.type == "trojan" {
                    Section(header: Text("协议")) {
                        if node.type != "trojan" {
                            TextField("UUID", text: $node.uuid)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }
                        if node.type == "trojan" {
                            SecureField("密码", text: $node.password)
                        }
                        if node.type == "vmess" {
                            HStack {
                                Text("alterId")
                                TextField("0", value: $node.alterId, formatter: NumberFormatter())
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                            }
                            TextField("加密 (auto / aes-128-gcm …)", text: $node.method)
                                .autocapitalization(.none)
                        }
                        if node.type == "vless" {
                            TextField("flow (xtls-rprx-vision)", text: $node.flow)
                                .autocapitalization(.none)
                        }
                        Picker("传输层", selection: $node.network) {
                            ForEach(networks, id: \.self) { Text($0).tag($0) }
                        }
                        Picker("安全", selection: $node.security) {
                            ForEach(securities, id: \.self) { Text($0.isEmpty ? "none" : $0).tag($0) }
                        }
                        TextField("SNI", text: $node.sni)
                            .autocapitalization(.none)
                        TextField("path / serviceName", text: $node.path)
                            .autocapitalization(.none)
                        TextField("Host", text: $node.host)
                            .autocapitalization(.none)
                        if node.security == "reality" {
                            TextField("publicKey (pbk)", text: $node.publicKey)
                                .autocapitalization(.none)
                            TextField("shortId (sid)", text: $node.shortId)
                                .autocapitalization(.none)
                            TextField("fingerprint (fp)", text: $node.fingerprint)
                                .autocapitalization(.none)
                        }
                    }
                }

                if node.type == "ss" {
                    Section(header: Text("Shadowsocks")) {
                        TextField("method", text: $node.method)
                            .autocapitalization(.none)
                        SecureField("密码", text: $node.password)
                    }
                }

                if node.type == "socks" {
                    Section(header: Text("SOCKS")) {
                        TextField("用户名（可空）", text: $node.username)
                            .autocapitalization(.none)
                        SecureField("密码（可空）", text: $node.password)
                    }
                }

                Section {
                    Button("复制分享链接") {
                        UIPasteboard.general.string = node.link
                        shareText = "已复制"
                    }
                }
                if let shareText {
                    Section { Text(shareText).font(.footnote).foregroundColor(.secondary) }
                }
            }
            .navigationTitle(isNew ? "添加节点" : "编辑节点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(node.server.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() {
        if node.name.isEmpty { node.name = "\(node.server):\(node.port)" }
        node.server = node.server.trimmingCharacters(in: .whitespaces)
        if isNew || !state.nodes.contains(where: { $0.id == node.id }) {
            state.add(node)
            if state.activeNodeID == nil { state.activeNodeID = node.id }
        } else {
            state.update(node)
        }
        dismiss()
    }
}

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var tunnel: TunnelManager

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("分词规则")) {
                    Picker("规则模式", selection: $state.settings.ruleMode) {
                        ForEach(0..<Settings.ruleModes.count, id: \.self) {
                            Text(Settings.ruleModes[$0]).tag($0)
                        }
                    }
                    Text("分流规则下一级：手动规则优先于规则模式。")
                        .font(.caption).foregroundColor(.secondary)
                }

                Section(header: Text("多路径并发")) {
                    Stepper("paths: \(state.settings.paths)", value: $state.settings.paths, in: 1...4)
                        .onChange(of: state.settings.paths) { _ in
                            // 连接中改全局 paths：顶层配置只有重启核心才生效，强制重启隧道。
                            if tunnel.connected, let node = state.activeNode {
                                tunnel.restartForPathsChange(node: node, settings: state.settings,
                                                             nodes: state.nodes, groups: state.groups)
                            }
                        }
                    Text("全局设置，所有节点共用；连接中修改会自动重连生效。")
                        .font(.caption).foregroundColor(.secondary)
                }

                Section(header: Text("IPv6")) {
                    Picker("IPv6", selection: $state.settings.ipv6Mode) {
                        ForEach(0..<Settings.ipv6Modes.count, id: \.self) {
                            Text(Settings.ipv6Modes[$0]).tag($0)
                        }
                    }
                }

                Section(header: Text("分流规则（Clash 语法 / 在线规则）")) {
                    NavigationLink(destination: RulesView()) {
                        HStack {
                            Text("规则与在线规则")
                            Spacer()
                            Text("\(ruleCountText)")
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section(header: Text("DNS（仅普通节点用）")) {
                    TextField("国内 DNS", text: $state.settings.dnsDirect)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("国外 DNS", text: $state.settings.dnsProxy)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }

                Section(header: Text("tsubasa FEC 残余丢包预算")) {
                    TextField("0.0005", text: $state.settings.fecTarget)
                        .keyboardType(.decimalPad)
                }


                Section(header: Text("分流诊断")) {
                    NavigationLink("看域名走了哪条路（抖音/短剧慢先查这里）") {
                        DiagnosticsView()
                    }
                }

                Section(
                    header: Text("调试"),
                    footer: Text("打开后核心写入详细日志（路径试探、握手、FEC、重连等），日志页会保留更多行数；关闭保持默认简报日志。会增加日志量和耗电，排查完建议关闭。连接中切换会自动重连生效。")
                ) {
                    Toggle("详细日志（调试）", isOn: $state.settings.debugLog)
                        .onChange(of: state.settings.debugLog) { _ in
                            if tunnel.connected, let node = state.activeNode {
                                tunnel.restartForDebugLogChange(node: node, settings: state.settings,
                                                                nodes: state.nodes, groups: state.groups)
                            }
                        }
                }

                Section(header: Text("共享目录（自签证书排查）")) {
                    if tunnel.sharedGroups.isEmpty {
                        Text("一个 App Group 都没有").foregroundColor(.secondary)
                    }
                    ForEach(tunnel.sharedGroups) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(row.group).font(.footnote)
                                Spacer()
                                Text(!row.ok ? "打不开" : (row.current ? "在用" : "可用"))
                                    .font(.footnote).foregroundColor(.secondary)
                            }
                            if !row.container.isEmpty {
                                Text(row.container).font(.caption2).foregroundColor(.secondary)
                            }
                            if !row.files.isEmpty {
                                Text(row.files).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                    Text(SharedDirectory.diagnosis)
                        .font(.caption).foregroundColor(.secondary)
                }

                Section(header: Text("关于")) {
                    HStack { Text("隧道核心"); Spacer(); Text("yamabiko \(TsuxrayTsubasaVersion())") }
                    HStack { Text("普通节点核心"); Spacer(); Text("Xray \(TsuxrayXrayVersion())") }
                }
            }
            .navigationTitle("设置")
        }
        .navigationViewStyle(.stack)
        .onAppear { tunnel.refreshSharedGroups() }
    }

    /// 规则行数 + 在线规则数，给入口一个概览
    private var ruleCountText: String {
        let lines = state.settings.manualRules
            .split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
            .count
        let providers = state.settings.providers.count
        return providers > 0 ? "\(lines) 行 · \(providers) 个在线规则" : "\(lines) 行"
    }
}
