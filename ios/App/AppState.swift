import Foundation

/// 节点、设置、当前选中的节点：存在 UserDefaults 里。
@MainActor
final class AppState: ObservableObject {
    @Published var nodes: [Node] { didSet { saveNodes() } }
    @Published var settings: Settings { didSet { saveSettings() } }
    @Published var activeNodeID: UUID? { didSet { saveActive() } }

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
        if activeNodeID == nil { activeNodeID = nodes.first?.id }
    }

    var activeNode: Node? {
        nodes.first { $0.id == activeNodeID } ?? nodes.first
    }

    func add(_ node: Node) {
        var copy = node
        if copy.name.isEmpty { copy.name = "\(copy.server):\(copy.port)" }
        nodes.append(copy)
        if activeNodeID == nil { activeNodeID = copy.id }
    }

    func update(_ node: Node) {
        if let index = nodes.firstIndex(where: { $0.id == node.id }) {
            nodes[index] = node
        }
    }

    func remove(_ node: Node) {
        nodes.removeAll { $0.id == node.id }
        if activeNodeID == node.id { activeNodeID = nodes.first?.id }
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

    private func saveActive() {
        defaults.set(activeNodeID?.uuidString, forKey: "activeNode")
    }
}
