import SwiftUI
import UIKit
import TsuxrayCore

struct NodeEditorView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var node: Node
    @State private var isNew: Bool
    @State private var shareText: String?
    @State private var customSNI: Bool
    private let customSNITag = "__custom__"

    private let types = ["tsubasa"]
    private let transports = ["udp", "faketcp", "faketcp-auto"]

    init(node: Node) {
        _node = State(initialValue: node)
        _isNew = State(initialValue: node.server.isEmpty)
        _customSNI = State(initialValue: !node.sni.isEmpty && !Node.builtinSNIs.contains(node.sni))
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
                        Toggle("Streams (TCP 绕 FEC)", isOn: $node.streams)
                        Picker("传输", selection: $node.transport) {
                            ForEach(transports, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Section(
                        header: Text("look 伪装 / 313 服务端"),
                        footer: Text("""
                        look：QUIC 伪装，313.71 一键脚本固定开启。
                        伪装域名默认「自动」：客户端按密码+服务器从 29 个 Akamai HTTP/3 站点选站并在被拦时换站/换端口；
                        也可从下拉列表固定一个 Akamai 站点，或选「自定义…」填写其它 HTTP/3 域名。
                        """)) {
                        Picker("伪装 look", selection: $node.look) {
                            Text("关").tag("")
                            Text("quic (UDP，推荐)").tag("quic")
                            Text("tls (TCP)").tag("tls")
                        }
                        Picker("伪装域名 (sni)", selection: Binding(
                            get: { customSNI ? customSNITag : node.sni },
                            set: { v in
                                if v == customSNITag {
                                    customSNI = true
                                    if Node.builtinSNIs.contains(node.sni) { node.sni = "" }
                                } else {
                                    customSNI = false
                                    node.sni = v
                                }
                            })) {
                            Text("自动").tag("")
                            ForEach(Node.builtinSNIs, id: \.self) { Text($0).tag($0) }
                            Text("自定义…").tag(customSNITag)
                        }
                        .disabled(node.look.isEmpty)
                        if customSNI && !node.look.isEmpty {
                            TextField("自定义 sni 域名（勿用 google/youtube/facebook）", text: $node.sni)
                                .autocapitalization(.none).disableAutocorrection(true)
                        }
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
