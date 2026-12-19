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
    private let transports = ["auto", "udp", "tcp"]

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
                        Toggle("Streams (TCP 绕 FEC)", isOn: $node.streams)
                        Toggle("Copa 拥塞控制", isOn: $node.cc)
                        Picker("传输", selection: $node.transport) {
                            ForEach(transports, id: \.self) { Text($0).tag($0) }
                        }
                        Stepper("多路径 paths: \(node.paths)", value: $node.paths, in: 1...16)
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

                Section(header: Text("IPv6")) {
                    Picker("IPv6", selection: $state.settings.ipv6Mode) {
                        ForEach(0..<Settings.ipv6Modes.count, id: \.self) {
                            Text(Settings.ipv6Modes[$0]).tag($0)
                        }
                    }
                }

                Section(header: Text("手动分流规则（Clash 语法，每行一条）"),
                        footer: Text("""
                        DOMAIN,example.com,DIRECT
                        DOMAIN-SUFFIX,example.com,PROXY
                        DOMAIN-KEYWORD,ads,REJECT
                        IP-CIDR,1.2.3.0/24,DIRECT[,no-resolve]
                        IP-CIDR6,2400::/12,DIRECT
                        GEOIP,CN,DIRECT
                        GEOSITE,category-ads-all,REJECT
                        MATCH,PROXY（兜底）
                        动作 DIRECT / PROXY / REJECT。从上往下先命中先用。
                        旧写法 suffix,域名,direct / cidr,网段,block 也认。
                        GEOIP / GEOSITE / MATCH 只对普通节点（Xray）生效；tsubasa 核心只认
                        DOMAIN / DOMAIN-SUFFIX / DOMAIN-KEYWORD 与「直连」的 IP-CIDR。
                        """)) {
                    TextEditor(text: $state.settings.manualRules)
                        .frame(minHeight: 120)
                        .font(.system(.footnote, design: .monospaced))
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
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

                Section(header: Text("关于")) {
                    HStack { Text("隧道核心"); Spacer(); Text("yamabiko \(TsuxrayTsubasaVersion())") }
                    HStack { Text("普通节点核心"); Spacer(); Text("Xray \(TsuxrayXrayVersion())") }
                }
            }
            .navigationTitle("设置")
        }
        .navigationViewStyle(.stack)
    }
}
