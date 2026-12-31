import SwiftUI

/// Mesh 组网：通过扩展控制面调用 yamabiko 314.03 的 /mesh、/mesh/join、/mesh/leave、/mesh/new。
/// 仅在隧道运行（TUN 适配器模式）时可用；成员信息保存在扩展的 Application Support/yamabiko/mesh。
struct MeshView: View {
    @EnvironmentObject var tunnel: TunnelManager
    @State private var info: MeshInfo?
    @State private var line = ""
    @State private var machineName = ""
    @State private var message = ""
    @State private var isError = false
    @State private var loading = false
    @State private var busy = false

    private var running: Bool { tunnel.status == .connected }

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack {
                        Text("状态")
                        Spacer()
                        Text(stateLabel(info?.state))
                            .foregroundStyle(info?.state == "in" ? Color.green : Color.secondary)
                    }
                    if let me = info?.selfNode {
                        if let name = me.name, !name.isEmpty {
                            HStack { Text("本机名称"); Spacer(); Text(name).foregroundStyle(.secondary) }
                        }
                        if let inside = me.inside, !inside.isEmpty {
                            HStack { Text("Mesh 地址"); Spacer(); Text(inside).foregroundStyle(.secondary) }
                        }
                    }
                    if let dir = info?.meshDir, !dir.isEmpty {
                        HStack { Text("目录"); Spacer(); Text(dir).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    }
                    if let err = info?.error, !err.isEmpty {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                    Button {
                        Task { await refresh() }
                    } label: {
                        if loading { ProgressView() } else { Text("刷新 Mesh 状态") }
                    }
                    .disabled(loading)
                } header: {
                    Text("Mesh 组网（自有机器 / 多 VPS）")
                }

                Section {
                    TextEditor(text: $line)
                        .frame(minHeight: 80)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("本机名称（可选，如 iphone）", text: $machineName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("加入组网") {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { show("请粘贴邀请码 / 分享码。", true); return }
                        Task { await post("/mesh/join", body: ["line": trimmed, "name": machineName.trimmingCharacters(in: .whitespaces)]) }
                    }
                    .disabled(!running || busy)
                    Button("创建新网络") {
                        let name = machineName.trimmingCharacters(in: .whitespaces)
                        guard !name.isEmpty else { show("创建新网络需要填写本机名称。", true); return }
                        Task { await post("/mesh/new", body: ["name": name]) }
                    }
                    .disabled(!running || busy)
                    Button(role: .destructive) {
                        Task { await post("/mesh/leave", body: [:]) }
                    } label: { Text("离开当前网络") }
                    .disabled(!running || busy)
                } header: {
                    Text("加入 / 创建 / 离开")
                } footer: {
                    Text("邀请码来自服务端：./install.sh mesh invite；分享码来自：./install.sh mesh share。加入后重启隧道仍保持。")
                }

                Section {
                    if let msg = info?.message, !msg.isEmpty {
                        Text(msg).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let nodes = info?.nodes, !nodes.isEmpty {
                        ForEach(Array(nodes.enumerated()), id: \.offset) { _, n in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(n.name ?? "?").font(.headline)
                                    if n.isSelf { Text("本机").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(Color.green.opacity(0.2)).cornerRadius(6) }
                                    Spacer()
                                    if n.isExit && !n.isSelf {
                                        Button("设为出口") {
                                            Task { await switchExit(n.name ?? "") }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(busy)
                                    }
                                }
                                if let inside = n.inside, !inside.isEmpty { Text("Mesh 地址：\(inside)").font(.caption).foregroundStyle(.secondary) }
                                if let can = n.can, !can.isEmpty { Text("权限：\(can)").font(.caption).foregroundStyle(.secondary) }
                                if let runs = n.runs, !runs.isEmpty { Text("运行：\(runs)").font(.caption).foregroundStyle(.secondary) }
                                if let at = n.at, !at.isEmpty { Text("公网：\(at.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary) }
                            }
                            .padding(.vertical, 2)
                        }
                    } else {
                        Text(info?.state == "in" || info?.state == "coming" ? "网络里还没有成员信息" : "尚未加入任何 Mesh 网络")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("网络成员 / 出口")
                }

                if !message.isEmpty {
                    Section {
                        Text(message).font(.footnote).foregroundStyle(isError ? Color.red : Color.secondary)
                    }
                }
            }
            .navigationTitle("组网")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("刷新") { Task { await refresh() } }
                }
            }
            .task { await refresh() }
            .onChange(of: tunnel.status) { _ in Task { await refresh() } }
        }
    }

    private func stateLabel(_ state: String?) -> String {
        switch state ?? "" {
        case "in": return "已加入网络"
        case "coming": return "正在加入网络…"
        case "off": return "未加入网络"
        case "none": return "当前模式不支持 Mesh"
        case "out": return "已被移出网络"
        case "late": return "邀请已失效或过期"
        default: return "未连接"
        }
    }

    private func show(_ text: String, _ err: Bool) {
        message = text
        isError = err
    }

    private func refresh() async {
        guard running else { info = nil; return }
        loading = true
        defer { loading = false }
        guard let answer = await tunnel.controlPublic("GET", "/mesh"), answer.status == 200 else {
            info = nil
            return
        }
        let data = Data(answer.body.utf8)
        if var decoded = try? JSONDecoder().decode(MeshInfo.self, from: data) {
            if let sid = decoded.selfId, var ns = decoded.nodes {
                for i in ns.indices where ns[i].id == sid { ns[i].isSelf = true }
                decoded.nodes = ns
            }
            info = decoded
        } else {
            show("解析 Mesh 状态失败：\(answer.body.prefix(120))", true)
        }
    }

    private func post(_ path: String, body: [String: String]) async {
        busy = true
        defer { busy = false }
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        let text = String(data: data, encoding: .utf8) ?? "{}"
        guard let answer = await tunnel.controlPublic("POST", path, body: text) else {
            show("扩展没有回应（请确认隧道已连接）。", true); return
        }
        guard answer.status == 200 else {
            show("Mesh 操作失败：\(answer.body)", true); return
        }
        if path == "/mesh/new" {
            if let obj = try? JSONSerialization.jsonObject(with: Data(answer.body.utf8)) as? [String: Any],
               let key = obj["key"] as? String {
                show("已创建 Mesh 网络，网络密钥（请妥善保存）：\(key)", false)
            } else {
                show("已创建 Mesh 网络。", false)
            }
        } else if path == "/mesh/join" {
            show("已加入 Mesh 网络。", false)
            line = ""
        } else if path == "/mesh/leave" {
            show("已离开 Mesh 网络。", false)
        }
        await refresh()
    }

    private func switchExit(_ name: String) async {
        guard !name.isEmpty else { return }
        busy = true
        defer { busy = false }
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        guard let answer = await tunnel.controlPublic("POST", "/switch?exit=\(encoded)") else {
            show("扩展没有回应。", true); return
        }
        if answer.status == 200 {
            show("已切换到 Mesh 出口 \(name).internal。", false)
            await tunnel.refresh()
            await refresh()
        } else {
            show("切换出口失败：\(answer.body)", true)
        }
    }
}

struct MeshInfo: Decodable {
    var state: String?
    var error: String?
    var selfId: String?
    var meshDir: String?
    var message: String?
    var nodes: [MeshNodeInfo]?

    enum CodingKeys: String, CodingKey {
        case state, error, selfId = "self", meshDir = "mesh_dir", message, nodes
    }

    var selfNode: MeshNodeInfo? { nodes?.first { $0.id == selfId } }
}

struct MeshNodeInfo: Decodable {
    var id: String?
    var name: String?
    var can: String?
    var inside: String?
    var runs: String?
    var at: [String]?
    var isSelf: Bool = false
    var isExit: Bool = false

    enum CodingKeys: String, CodingKey { case id, name, can, inside, runs, at }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try? c.decode(String.self, forKey: .id)
        name = try? c.decode(String.self, forKey: .name)
        can = try? c.decode(String.self, forKey: .can)
        inside = try? c.decode(String.self, forKey: .inside)
        runs = try? c.decode(String.self, forKey: .runs)
        at = try? c.decode([String].self, forKey: .at)
        isExit = (can ?? "").split(separator: ",").contains("exit")
    }
}
