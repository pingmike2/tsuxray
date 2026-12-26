import SwiftUI

/// 分流诊断：直接问核心的 /names 与 /names/try（官方 docs/routing.md 里那两页）。
///
/// 规则到底把某个域名判成了直连还是隧道，以前只能靠猜。核心的 /names 给出
/// 最近被问过的域名、各自走了哪条路、是哪条规则（或 probe）定的；/names/try
/// 可以单独问一个名字的走向，不问任何人（用的是已经记住的判定）。
struct DiagnosticsView: View {
    @EnvironmentObject var tunnel: TunnelManager

    @State private var enabled = true
    @State private var stats: [String: Any] = [:]
    @State private var recent: [NameDecision] = []
    @State private var query = ""
    @State private var tried: String = ""
    @State private var loading = false
    @State private var failure: String?

    var body: some View {
        List {
            Section(header: Text("问一个域名")) {
                HStack {
                    TextField("douyinvod.com", text: $query)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button("查") { Task { await tryName() } }
                        .disabled(query.isEmpty || loading)
                }
                if !tried.isEmpty {
                    Text(tried).font(.footnote).foregroundColor(.secondary)
                }
            }

            if !enabled {
                Section { Text("核心没开名字 DNS（names desk off）").foregroundColor(.secondary) }
            }

            if !recent.isEmpty {
                Section(header: Text("最近的域名（\(recent.count) 条）")) {
                    ForEach(recent) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(item.name).font(.footnote)
                                Spacer()
                                Text(item.verdictText)
                                    .font(.footnote)
                                    .foregroundColor(item.verdictColor)
                            }
                            if !item.by.isEmpty {
                                Text("判定：\(item.by)").font(.caption2).foregroundColor(.secondary)
                            }
                            if !item.asked.isEmpty {
                                Text("问的解析器：\(item.asked)").font(.caption2).foregroundColor(.secondary)
                            }
                            if !item.addrs.isEmpty {
                                Text(item.addrs.joined(separator: ", "))
                                    .font(.caption2).foregroundColor(.secondary).lineLimit(2)
                            }
                            if !item.routed.isEmpty {
                                Text("路由：\(item.routed)").font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            if !stats.isEmpty {
                Section(header: Text("计数器")) {
                    ForEach(stats.keys.sorted(), id: \.self) { key in
                        HStack {
                            Text(key).font(.caption)
                            Spacer()
                            Text("\(stats[key] ?? "")").font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            }

            if let failure {
                Section { Text(failure).font(.footnote).foregroundColor(.secondary) }
            }
        }
        .navigationTitle("分流诊断")
        .onAppear { Task { await load() } }
        .refreshable { await load() }
        .toolbar {
            Button("刷新") { Task { await load() } }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        guard let answer = await tunnel.controlPublic("GET", "/names") else {
            failure = "扩展没回（隧道没连上？）"
            return
        }
        failure = nil
        guard answer.status == 200,
              let data = answer.body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            failure = "核心回了 HTTP \(answer.status)"
            return
        }
        enabled = (json["enabled"] as? Bool) ?? false
        stats = (json["stats"] as? [String: Any]) ?? [:]
        if let rows = json["recent"] as? [[String: Any]] {
            recent = rows.compactMap { NameDecision(json: $0) }
        }
    }

    private func tryName() async {
        guard let answer = await tunnel.controlPublic("GET", "/names/try?name=\(query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query)") else {
            tried = "扩展没回"
            return
        }
        guard answer.status == 200,
              let data = answer.body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            tried = "核心回了 HTTP \(answer.status)"
            return
        }
        let verdict = (json["verdict"] as? String) ?? ""
        let by = (json["by"] as? String) ?? ""
        tried = verdict.isEmpty && by.isEmpty
            ? "还没有判定过这个域名（没被问过，也没有规则覆盖）"
            : "\(query) → \(verdict.isEmpty ? "未定" : verdict)（\(by.isEmpty ? "无规则" : by)）"
    }
}

/// /names 的 recent 一行
struct NameDecision: Identifiable {
    let id = UUID()
    let name: String
    let verdict: String
    let by: String
    let asked: String
    let addrs: [String]
    let routed: String

    init?(json: [String: Any]) {
        guard let name = json["name"] as? String, !name.isEmpty else { return nil }
        self.name = name
        verdict = (json["verdict"] as? String) ?? ""
        by = (json["by"] as? String) ?? ""
        asked = (json["asked"] as? String) ?? ""
        addrs = (json["addrs"] as? [String]) ?? []
        routed = (json["routed"] as? String) ?? ""
    }

    var verdictText: String {
        switch verdict {
        case "direct": return "直连"
        case "proxy": return "隧道"
        case "block": return "拦截"
        case "domestic": return "国内(probe)"
        case "foreign": return "国外(probe)"
        default: return verdict.isEmpty ? "未定" : verdict
        }
    }

    var verdictColor: Color {
        switch verdict {
        case "direct", "domestic": return .green
        case "proxy", "foreign": return .orange
        case "block": return .red
        default: return .secondary
        }
    }
}
