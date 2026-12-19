import Foundation
import NetworkExtension
import TsuxrayCore

/// 系统里这一份 VPN 配置：节点与设置变成程序配置放进去，起停它，问它日志与状态。
@MainActor
final class TunnelManager: ObservableObject {
    @Published private(set) var status: NEVPNStatus = .invalid
    @Published private(set) var busy = false
    @Published var problem: String?
    @Published private(set) var log: [String] = []
    @Published private(set) var bytesUp: Int64 = 0
    @Published private(set) var bytesDown: Int64 = 0
    @Published private(set) var activeMode = ""
    @Published var warnings: [String] = []

    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?
    private var poll: Task<Void, Never>?

    var connected: Bool { status == .connected }
    var connecting: Bool { status == .connecting || status == .reasserting }
    var statusText: String {
        switch status {
        case .connected: return "已连接"
        case .connecting: return "连接中"
        case .reasserting: return "重连中"
        case .disconnecting: return "断开中"
        case .disconnected: return "未连接"
        case .invalid: return "未配置"
        @unknown default: return "未知"
        }
    }

    func load() async {
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            manager = all.first
            if let manager { follow(manager) }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func follow(_ manager: NETunnelProviderManager) {
        status = manager.connection.status
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange, object: manager.connection, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.statusChanged() }
        }
        statusChanged()
    }

    private func statusChanged() {
        guard let manager else { return }
        status = manager.connection.status
        poll?.cancel()
        poll = nil
        switch status {
        case .connected:
            poll = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        case .disconnected, .invalid:
            bytesUp = 0
            bytesDown = 0
        default:
            break
        }
    }

    /// 起隧道。节点是 tsubasa 就在 App 里先把密码密钥派生好（要 64 MiB，
    /// 扩展没有这么多内存）；普通节点生成 Xray 配置并挑一个回环端口。
    func connect(node: Node, settings: Settings, nodes: [Node] = [], groups: [NodeGroup] = []) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        warnings = []
        log = []
        activeMode = node.isTsubasa ? "tsubasa" : "xray"

        var rules: [ManualRule]
        do {
            let parsed = try RuleParser.parse(settings.manualRules)
            let expanded = RuleExpander.expand(parsed, providers: settings.providers)
            rules = expanded.rules
            if !expanded.warnings.isEmpty {
                warnings = expanded.warnings
            }
        } catch {
            problem = error.localizedDescription
            return
        }

        // 规则里写到的分组：没建组/组里没节点都只给提示，规则退回 PROXY。
        let groupPlan = ConfigBuilder.resolveGroups(rules: rules, groups: groups, nodes: nodes)
        warnings += groupPlan.warnings

        var provider: [String: Any] = [Shared.modeKey: node.isTsubasa ? "tsubasa" : "xray"]
        var serverAddress = node.endpoint
        if node.isTsubasa {
            let toml = ConfigBuilder.yamabikoConfig(
                node: node, nodes: nodes, groups: groups, settings: settings, rules: rules)
            let derived = await Task.detached(priority: .userInitiated) { () -> (String, String?) in
                var error: NSError?
                let keys = TsuxrayDeriveTsubasaKeys(toml, &error)
                return (keys, error?.localizedDescription)
            }.value
            if let failed = derived.1 {
                problem = "密钥派生失败: \(failed)"
                return
            }
            provider[Shared.configKey] = toml
            provider[Shared.keysKey] = derived.0
            serverAddress = "tsubasa \(node.endpoint)"
        } else {
            var portError: NSError?
            let port = TsuxrayFreePorts(1, &portError)
            if let portError {
                problem = "找不到空闲端口: \(portError.localizedDescription)"
                return
            }
            guard let socksPort = Int(port) else {
                problem = "端口不对: \(port)"
                return
            }
            let json = ConfigBuilder.xrayConfig(
                node: node, nodes: nodes, groups: groups, settings: settings,
                rules: rules, socksPort: socksPort)
            provider[Shared.xrayKey] = json
            provider[Shared.socksPortKey] = socksPort
            serverAddress = "\(node.type) \(node.endpoint)"
        }

        do {
            let manager = self.manager ?? NETunnelProviderManager()
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Shared.tunnelBundleID
            proto.serverAddress = serverAddress
            proto.providerConfiguration = provider
            manager.protocolConfiguration = proto
            manager.localizedDescription = "TsuXray"
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            self.manager = manager
            follow(manager)
            try manager.connection.startVPNTunnel()
        } catch {
            problem = error.localizedDescription
        }
    }

    func disconnect() {
        manager?.connection.stopVPNTunnel()
    }

    // MARK: 问隧道

    private func send(_ request: TunnelRequest) async -> Data? {
        guard let session = manager?.connection as? NETunnelProviderSession,
              let data = try? JSONEncoder().encode(request)
        else { return nil }
        return await withCheckedContinuation { continuation in
            do {
                try session.sendProviderMessage(data) { continuation.resume(returning: $0) }
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }

    private func control(_ method: String, _ target: String) async -> TunnelAnswer? {
        guard let data = await send(TunnelRequest(op: "control", method: method, target: target))
        else { return nil }
        return try? JSONDecoder().decode(TunnelAnswer.self, from: data)
    }

    func refresh() async {
        if activeMode == "tsubasa",
           let answer = await control("GET", "/status"), answer.status == 200 {
            take(status: answer.body)
        }
        if let data = await send(TunnelRequest(op: "logs")),
           let text = String(data: data, encoding: .utf8), !text.isEmpty {
            let lines = text.split(separator: "\n").map(String.init)
            log.append(contentsOf: lines)
            if log.count > 400 { log.removeFirst(log.count - 400) }
        }
    }

    private func take(status body: String) {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        let stats = json["stats"] as? [String: Any] ?? [:]
        bytesUp = (stats["bytes_up"] as? NSNumber)?.int64Value ?? 0
        bytesDown = (stats["bytes_down"] as? NSNumber)?.int64Value ?? 0
    }
}
