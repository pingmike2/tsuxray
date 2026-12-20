import SwiftUI

/// 分流规则：Clash 语法的规则文本 + 在线规则（rule-providers）+ 预设。
struct RulesView: View {
    @EnvironmentObject var state: AppState
    @State private var editing: RuleProvider?
    @State private var message: String?
    @State private var updating = false

    var body: some View {
        Form {
            Section(
                header: Text("分流规则（Clash 语法，每行一条）"),
                footer: Text("""
                DOMAIN,example.com,DIRECT
                DOMAIN-SUFFIX,example.com,PROXY
                DOMAIN-KEYWORD,ads,REJECT
                IP-CIDR,1.2.3.0/24,DIRECT[,no-resolve]
                IP-CIDR6,2400::/12,DIRECT
                GEOIP,CN,DIRECT
                GEOSITE,category-ads-all,REJECT
                RULE-SET,cncidr,DIRECT
                MATCH,PROXY（兜底）
                策略可以写 DIRECT / PROXY / REJECT，也可以写「分组」页里建的分组名：
                命中后走那个组选中的节点（油管走 A、奈飞走 B）。组名不存在时按 PROXY 走。
                从上往下先命中先用。
                GEOIP / GEOSITE / RULE-SET / MATCH 只对普通节点（Xray）生效；tsubasa 核心只认
                DOMAIN / DOMAIN-SUFFIX / DOMAIN-KEYWORD 与「直连」的 IP-CIDR。
                """)) {
                TextEditor(text: $state.settings.manualRules)
                    .frame(minHeight: 220)
                    .font(.system(.footnote, design: .monospaced))
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }

            Section(
                header: Text("在线规则（Clash rule-providers）"),
                footer: Text("单条规则上限 \(RuleExpander.maxPerProvider) 条、总数 \(RuleExpander.maxTotal) 条（扩展内存有限）。")
            ) {
                ForEach(state.settings.providers) { provider in
                    Button {
                        editing = provider
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(provider.name) · \(provider.behavior)")
                                .foregroundColor(.primary)
                            Text(provider.entries > 0
                                 ? "\(provider.entries) 条 · \(timeText(provider.updatedAt))"
                                 : "未下载")
                                .font(.caption).foregroundColor(.secondary)
                            Text(provider.url)
                                .font(.caption2).foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .onDelete { indexSet in
                    for index in indexSet.sorted(by: >) {
                        let provider = state.settings.providers[index]
                        RuleProviderStore.remove(provider.name)
                        state.settings.providers.remove(at: index)
                    }
                }
                Button(updating ? "更新中…" : "下载/更新全部规则") { updateAll() }
                    .disabled(updating || state.settings.providers.isEmpty)
                Button("添加在线规则") {
                    editing = RuleProvider(name: "", url: "", behavior: "domain")
                }
            }

            Section(header: Text("预设")) {
                Button("套用 Loyalsoldier/clash-rules（推荐）") { applyPreset() }
                Button("清空规则") { state.settings.manualRules = "" }
            }

            if let message {
                Section { Text(message).font(.footnote).foregroundColor(.secondary) }
            }
        }
        .navigationTitle("分流规则")
        .sheet(item: $editing) { provider in
            ProviderEditor(provider: provider).environmentObject(state)
        }
    }

    private func timeText(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// Loyalsoldier/clash-rules 的规则表：reject(6MB) / direct(2MB) / proxy(0.6MB)
    /// 太大，手机内存装不下，默认只放小的四张 + geosite 广告拦截。
    private func applyPreset() {
        let base = "https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/"
        state.settings.providers = [
            RuleProvider(name: "apple", url: base + "apple.txt", behavior: "domain"),
            RuleProvider(name: "icloud", url: base + "icloud.txt", behavior: "domain"),
            RuleProvider(name: "lancidr", url: base + "lancidr.txt", behavior: "ipcidr"),
            RuleProvider(name: "cncidr", url: base + "cncidr.txt", behavior: "ipcidr"),
        ]
        state.settings.manualRules = """
        # Loyalsoldier/clash-rules 精简版（reject / direct / proxy 三张表超过 iOS 版上限，先不装）
        RULE-SET,apple,DIRECT
        RULE-SET,icloud,DIRECT
        RULE-SET,lancidr,DIRECT
        RULE-SET,cncidr,DIRECT
        GEOSITE,category-ads-all,REJECT
        GEOSITE,cn,DIRECT
        GEOIP,cn,DIRECT
        MATCH,PROXY
        """
        message = "已套用 Loyalsoldier 规则，正在下载在线规则…"
        updateAll()
    }

    private func updateAll() {
        updating = true
        message = nil
        let providers = state.settings.providers
        guard !providers.isEmpty else {
            updating = false
            return
        }
        var remaining = providers.count
        var failed: [String] = []

        for provider in providers {
            guard let url = URL(string: provider.url) else {
                failed.append(provider.name)
                remaining -= 1
                continue
            }
            URLSession.shared.dataTask(with: url) { data, _, error in
                DispatchQueue.main.async {
                    if let data, let content = String(data: data, encoding: .utf8) {
                        do {
                            try RuleProviderStore.write(provider.name, content)
                            let entries = RuleProviderStore.count(content)
                            if let index = state.settings.providers.firstIndex(where: { $0.id == provider.id }) {
                                state.settings.providers[index].entries = entries
                                state.settings.providers[index].updatedAt = Date()
                            }
                            if entries > RuleExpander.maxPerProvider {
                                failed.append("\(provider.name): \(entries) 条超过上限")
                            }
                        } catch {
                            failed.append("\(provider.name): \(error.localizedDescription)")
                        }
                    } else {
                        failed.append(provider.name)
                    }
                    remaining -= 1
                    if remaining <= 0 {
                        updating = false
                        message = failed.isEmpty
                            ? "规则已更新"
                            : "这些没成功: " + failed.joined(separator: "、")
                    }
                    _ = error
                }
            }.resume()
        }
    }
}

struct ProviderEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var provider: RuleProvider
    @State private var isNew: Bool

    private let behaviors = ["domain", "ipcidr", "classical"]

    init(provider: RuleProvider) {
        _provider = State(initialValue: provider)
        _isNew = State(initialValue: provider.name.isEmpty)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("名字（RULE-SET 里用）", text: $provider.name)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("https://…/rules.txt", text: $provider.url)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Picker("行为", selection: $provider.behavior) {
                        ForEach(behaviors, id: \.self) { Text($0).tag($0) }
                    }
                }
                Section(footer: Text("domain: 每行一个域名（+.example.com = 后缀，example.com = 域名本身）；ipcidr: 每行一个 CIDR；classical: 每行一条 Clash 规则（DOMAIN-SUFFIX,xxx 这类，带不带最后一栏策略都行，策略用 RULE-SET 里写的那个）。")) {
                    EmptyView()
                }
            }
            .navigationTitle(isNew ? "添加在线规则" : "编辑在线规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(provider.name.isEmpty || provider.url.isEmpty)
                }
            }
        }
    }

    private func save() {
        provider.name = provider.name.trimmingCharacters(in: .whitespaces)
        if isNew {
            state.settings.providers.append(provider)
        } else if let index = state.settings.providers.firstIndex(where: { $0.id == provider.id }) {
            state.settings.providers[index] = provider
        }
        dismiss()
    }
}
