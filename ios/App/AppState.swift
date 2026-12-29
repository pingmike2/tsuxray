import Foundation

/// 节点、设置、当前选中的节点：存在 UserDefaults 里。
@MainActor
final class AppState: ObservableObject {
    @Published var nodes: [Node] { didSet { saveNodes() } }
    @Published var settings: Settings { didSet { saveSettings() } }
    @Published var activeNodeID: UUID? { didSet { saveActive() } }
    @Published var groups: [NodeGroup] { didSet { saveGroups() } }

    private let defaults = UserDefaults.standard

    init() {
        if let data = UserDefaults.standard.data(forKey: "nodes"),
           let decoded = try? JSONDecoder().decode([Node].self, from: data) {
            nodes = decoded
        } else {
            nodes = []
        }
        if let data = UserDefaults.standard.data(forKey: "settings"),
           let decoded = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = decoded
        } else {
            settings = Settings()
        }
        if let text = UserDefaults.standard.string(forKey: "activeNode"),
           let id = UUID(uuidString: text) {
            activeNodeID = id
        } else {
            activeNodeID = nil
        }
        if let data = UserDefaults.standard.data(forKey: "groups"),
           let decoded = try? JSONDecoder().decode([NodeGroup].self, from: data) {
            groups = decoded
        } else {
            groups = []
        }
        if activeNodeID == nil { activeNodeID = nodes.first?.id }
        // paths 迁移：旧版每节点一份，现全局一份。首次升级取当前节点的值，
        // 之后只认设置；导入链接里的 paths 不再覆盖。
        if !UserDefaults.standard.bool(forKey: "pathsGlobalMigrated") {
            if let active = nodes.first(where: { $0.id == activeNodeID }) ?? nodes.first {
                settings.paths = max(1, min(4, active.paths))
            }
            UserDefaults.standard.set(true, forKey: "pathsGlobalMigrated")
        }
        // build53：旧 Loyalsoldier providers 换成分组版并落盘，
        // 规则页立刻能看到 tsuxray-* 分组表，不用等连接时才迁移。
        OnlineRuleGroups.migrate(settings: &settings)
        saveSettings()
        seedOnlineGroups()
    }

    /// 在线分流的策略组自动建好（成员=全部节点，默认选当前节点），
    /// 用户在「分组」页给每组换节点或改直连；只补缺的，不动已有的选择。
    func seedOnlineGroups() {
        // build62/v9: IP检测 / 节点选择已去掉，旧的同名在线组一并移除
        // build64/v10: 漏网之鱼兜底组去掉，未命中走首页节点，同名组移除
        // build67/v11: 谷歌FCM去掉（iOS 推送走 APNs），同名组移除
        // build73/v13: Antigravity 分组去掉，同名组移除
        groups.removeAll { $0.name == "IP检测" || $0.name == "节点选择" || $0.name == "漏网之鱼" || $0.name == "谷歌FCM" || $0.name == "Antigravity" }
        for name in OnlineRuleGroups.selectableNames
        where !groups.contains(where: { $0.name == name }) {
            groups.append(NodeGroup(name: name, nodeIDs: nodes.map(\.id),
                                    selectedNodeID: activeNodeID ?? nodes.first?.id,
                                    useDirect: name == "苹果服务" ? true : nil))
        }
        // 新节点自动进各在线组，选节点时不用先勾成员
        for index in groups.indices where OnlineRuleGroups.selectableNames.contains(groups[index].name) {
            for node in nodes where !groups[index].nodeIDs.contains(node.id) {
                groups[index].nodeIDs.append(node.id)
            }
            if groups[index].selectedNodeID == nil {
                groups[index].selectedNodeID = activeNodeID ?? nodes.first?.id
            }
        }
    }

    var activeNode: Node? {
        nodes.first { $0.id == activeNodeID } ?? nodes.first
    }

    func add(_ node: Node) {
        var copy = node
        if copy.name.isEmpty { copy.name = "\(copy.server):\(copy.port)" }
        nodes.append(copy)
        if activeNodeID == nil { activeNodeID = copy.id }
        seedOnlineGroups()
    }

    func update(_ node: Node) {
        if let index = nodes.firstIndex(where: { $0.id == node.id }) {
            nodes[index] = node
        }
    }

    func remove(_ node: Node) {
        nodes.removeAll { $0.id == node.id }
        if activeNodeID == node.id { activeNodeID = nodes.first?.id }
        pruneGroups()
    }

    private func saveNodes() {
        if let data = try? JSONEncoder().encode(nodes) {
            defaults.set(data, forKey: "nodes")
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: "settings")
        }
    }

    private func saveGroups() {
        if let data = try? JSONEncoder().encode(groups) {
            defaults.set(data, forKey: "groups")
        }
    }

    /// 节点删掉时把它从分组里摘掉
    func pruneGroups() {
        let alive = Set(nodes.map { $0.id })
        for index in groups.indices {
            groups[index].nodeIDs.removeAll { !alive.contains($0) }
            if let selected = groups[index].selectedNodeID, !alive.contains(selected) {
                groups[index].selectedNodeID = nil
            }
        }
    }

    private func saveActive() {
        defaults.set(activeNodeID?.uuidString, forKey: "activeNode")
    }
}
