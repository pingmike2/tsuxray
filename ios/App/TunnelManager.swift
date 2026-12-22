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
    /// 共享目录候选（组名 / 容器路径 / 能不能打开 / 里面有没有我们的文件）：
    /// 自签证书的描述文件里只有证书卖家的槽位组，取不到 group.cc.bgb.tsuxray 时
    /// 就得靠这个看实际用的是哪个组（设置页「共享目录」诊断块）。
    @Published var paths: [[String: Any]] = []
    // 隧道质量（/status 的 stats）+ 每个分组的延迟（lanes）
    @Published private(set) var rttMs: Double = 0
    @Published private(set) var minRttMs: Double = 0
    @Published private(set) var btlbwMbps: Double = 0
    @Published private(set) var lossPct: Double = 0
    @Published private(set) var laneRtt: [String: Int64] = [:]
    @Published private(set) var laneProblem: [String: String] = [:]
    @Published private(set) var laneConnections: [String: Int] = [:]
    @Published private(set) var laneUp: [String: Int64] = [:]       // 轨道名 → 这条轨道走了多少字节
    @Published private(set) var laneDown: [String: Int64] = [:]     // （该轨道出口客户端自己的累计）
    @Published private(set) var laneTags: [String: String] = [:]   // 分组名 → lane 名（g1…）
    @Published private(set) var nodeLatency: [UUID: Int64] = [:]   // 节点 id → 毫秒（0 = 不通）
    @Published private(set) var speedUp: Int64 = 0                 // 字节/秒，按两次采样的差算
    @Published private(set) var speedDown: Int64 = 0
    @Published private(set) var probing = false
    /// 普通节点没有 /status，就经隧道打一次 204 看看延迟
    @Published private(set) var tunnelDelayMs: Int?
    /// 最近一次无感切换的结果提示（成功/失败的文字，界面显示一下）
    @Published var switchNotice: String?
    /// 隧道此刻真正在用的节点 / 各分组用的节点（来自 /status，无感切换后跟着变）
    @Published private(set) var liveActive: String = ""
    @Published private(set) var liveExits: [String] = []
    /// 本次连接生成配置时的核心节点名（id → 名字），发切换指令要用
    private var coreNodeNames: [UUID: String] = [:]
    private var coreNodeList: [Node] = []
    private var lastReplyID = ""

    /// 扩展回消息的情况：ok / HTTP xxx / 扩展没有回应（给界面排查用）
    @Published private(set) var channel = ""
    /// 点「连接」的时刻：掉回 disconnected 时据此判断"这次尝试失败了"，并去读扩展的快照
    private var connectStartedAt: Date?

    private var manager: NETunnelProviderManager?

    init() { refreshPaths() }

    /// 重新探测一次共享目录候选（设置页出现时也调一次）
    func refreshPaths() {
        paths = SharedDirectory.pathReport
    }
    private var sampleAt: Date?
    private var sampleUp: Int64 = 0
    private var sampleDown: Int64 = 0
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

    /// 只认我们自己的 VPN 配置（providerBundleIdentifier 是 TsuXray 的隧道扩展）。
    /// 设备上可能还装着别的代理 App，它们的 manager 也是 NETunnelProviderManager，
    /// 按「正在连的那条」去挑会挑到别人的：不但状态/消息对不上，还会把我们的配置当
    /// 「多余的」删掉，结果连我们自己的 IPA 还是走上一个 App 的出口。
    private func ours(_ m: NETunnelProviderManager) -> Bool {
        (m.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
            == Shared.tunnelBundleID
    }

    func load() async {
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            let mine = all.filter { ours($0) }
            // 我们自己的配置装新包、重复连接可能留下好几条：挑正在连的那条，
            // 否则挑任意一条，剩下的删掉。
            let live = mine.first {
                $0.connection.status != .disconnected && $0.connection.status != .invalid
            }
            let chosen = live ?? mine.first
            for extra in mine where extra !== chosen {
                try? await extra.removeFromPreferences()
            }
            manager = chosen
            if let manager { follow(manager) }
            adoptMode()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// 隧道开着、但 App 是重新启动的时候（装新包、被杀）activeMode 还是空的，
    /// 那样 refresh() 就不会去要 /status，延迟流量永远显示不出来。从 VPN 配置里读回来。
    private func adoptMode() {
        guard let proto = manager?.protocolConfiguration as? NETunnelProviderProtocol,
              let conf = proto.providerConfiguration,
              let mode = conf[Shared.modeKey] as? String
        else { return }
        if activeMode != mode { activeMode = mode }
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
        adoptMode()
        status = manager.connection.status
        poll?.cancel()
        poll = nil
        // 只要不是「已断开/无效」就把轮询开着，不再只认 .connected。
        // iOS 17 + 自签（TrollStore 之外）的包上，系统可能把已经在转发流量的
        // VPN 报成 .connecting / .reasserting —— 那样 poll 永不启动，
        // refresh() 一次都不跑，界面上的流量、网速、日志就全是空的。
        // 隧道真活着没有，由 refresh() 自己问核心判断。
        if status != .disconnected && status != .invalid {
            poll = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
        switch status {
        case .connected:
            break
        case .disconnected, .invalid:
            // 连接刚试过就掉回 disconnected：把扩展留下的原因显示出来（此前这里什么都不显示）
            if let started = connectStartedAt {
                connectStartedAt = nil
                if Date().timeIntervalSince(started) < 90 {
                    // 核心日志和扩展轨迹都要显示：之前 coreLog 非空就把 trace 整个
                    // 吃掉，数据面计数（go: data read=.. wrote=..）永远看不到。
                    if let log = Self.takeCoreLog() {
                        let trace = Self.takeTrace() ?? ""
                        problem = "轨迹：\(trace)\n核心日志：\(log)"
                    } else if let trace = Self.takeTrace() {
                        problem = "扩展走到：\(trace)"
                    } else if let crash = Self.takeCrashReport() {
                        problem = "扩展崩溃了：\(crash)"
                    } else if let err = Self.takeStderr() {
                        problem = "核心输出：\(err)"
                    } else if let m = MirrorStore.read() {
                        if !m.coreError.isEmpty {
                            problem = "扩展报错：\(m.coreError)"
                        } else if m.time >= started, !m.logs.isEmpty {
                            problem = "扩展：\(String(m.logs.suffix(300)))"
                        } else if m.time >= started {
                            problem = "扩展启动了（\(m.mode)）但隧道没起来"
                        } else {
                            problem = "扩展没有响应：快照停在 \(m.time)（可能被系统终止/没进新包）"
                        }
                    } else {
                        problem = "扩展没有留下任何记录（可能被系统终止）"
                    }
                }
            }
            bytesUp = 0
            bytesDown = 0
            speedUp = 0
            speedDown = 0
            sampleAt = nil
            rttMs = 0
            minRttMs = 0
            btlbwMbps = 0
            lossPct = 0
            tunnelDelayMs = nil
            laneRtt = [:]
            laneProblem = [:]
            laneConnections = [:]
            laneUp = [:]
            laneDown = [:]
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
        messageTimeouts = 0      // 新会话重新试一次消息通道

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
        var tags: [String: String] = [:]
        for item in groupPlan.resolved { tags[item.name] = item.tag }
        if node.isTsubasa {
            let named = ConfigBuilder.coreNames(node: node, nodes: nodes, plan: groupPlan.resolved)
            coreNodeNames = named.names
            coreNodeList = named.ordered
        } else {
            coreNodeNames = [:]
            coreNodeList = []
        }
        laneTags = tags
        laneRtt = [:]
        laneProblem = [:]
        laneConnections = [:]
        laneUp = [:]
        laneDown = [:]
        rttMs = 0
        minRttMs = 0
        btlbwMbps = 0
        lossPct = 0
        tunnelDelayMs = nil

        var provider: [String: Any] = [Shared.modeKey: node.isTsubasa ? "tsubasa" : "xray"]
        var serverAddress = node.endpoint
        if node.isTsubasa {
            // 当前节点本身会被核心拒收（整份配置会被拒，报错只说第一个坏节点）——先说清楚
            if let why = node.tsubasaInvalidReason {
                problem = "节点「\(node.title)」\(why)，核心会拒绝整份配置。到节点编辑页补上 sni，或重新导入链接。"
                return
            }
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
            var loaded = self.manager
            if loaded == nil {
                // 同样按 bundle id 挑我们自己的，不能拿 first（可能是别的代理 App 的）
                loaded = (try? await NETunnelProviderManager.loadAllFromPreferences())?
                    .first { (m: NETunnelProviderManager) -> Bool in
                        (m.protocolConfiguration as? NETunnelProviderProtocol)?
                            .providerBundleIdentifier == Shared.tunnelBundleID
                    }
            }
            let manager = loaded ?? NETunnelProviderManager()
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
            connectStartedAt = Date()
            try manager.connection.startVPNTunnel()
        } catch {
            problem = error.localizedDescription
        }
    }

    func disconnect() {
        // 手动断开是我们自己要停的：statusChanged 的 .disconnected 分支靠 connectStartedAt
        // 来分辨「刚连上就掉了（要弹诊断）」，这里不清就会把整个轨迹/coreLog 拼成
        // 几百字红字甩到界面上（用户点一次断开就中一次）。先清标记，再停隧道。
        connectStartedAt = nil
        problem = nil
        manager?.connection.stopVPNTunnel()
    }

    // MARK: 问隧道

    /// 无签名（自签）的包上 sendProviderMessage 送不到扩展：连续几次超时之后
    /// 就不要再每次都白等 4 秒了 —— 那会把 2 秒的刷新周期拖成 6 秒，界面还卡着。
    /// 超过这个次数就只走 App Group 快照，连上成功后清零重来。
    private var messageTimeouts = 0
    private var messagesDead: Bool { messageTimeouts >= 3 }

    /// 问扩展。扩展万一不回（被系统挂起），4 秒后放弃，不能把整条轮询卡死。
    private func send(_ request: TunnelRequest) async -> Data? {
        if messagesDead { return nil }
        guard let session = manager?.connection as? NETunnelProviderSession,
              let data = try? JSONEncoder().encode(request)
        else { return nil }
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var done = false
            func finish(_ value: Data?) {
                lock.lock()
                if done { lock.unlock(); return }
                done = true
                lock.unlock()
                continuation.resume(returning: value)
            }
            do {
                try session.sendProviderMessage(data) { value in
                    // 回调不在主线程：@MainActor 的属性要用 Task 回主线程改
                    Task { @MainActor in self.messageTimeouts = 0 }
                    finish(value)
                }
            } catch {
                Task { @MainActor in self.messageTimeouts += 1 }
                finish(nil)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                if !done {
                    Task { @MainActor in self.messageTimeouts += 1 }
                }
                finish(nil)
            }
        }
    }

    private func control(_ method: String, _ target: String) async -> TunnelAnswer? {
        guard let data = await send(TunnelRequest(op: "control", method: method, target: target))
        else { return nil }
        return try? JSONDecoder().decode(TunnelAnswer.self, from: data)
    }

    func refresh() async {
        if activeMode.isEmpty { adoptMode() }
        if activeMode == "tsubasa" {
            if let answer = await control("GET", "/status") {
                channel = answer.status == 200 ? "ok" : "隧道回了 HTTP \(answer.status)"
                if answer.status == 200 { take(status: answer.body) }
            } else if let mirror = MirrorStore.read() {
                // 消息没送到：读扩展落在 App Group 的快照
                // 快照在，但要看核心是不是真在跑：核心挂了快照文件还在
                channel = mirror.running ? "ok"
                    : "隧道核心没有在运行" + (mirror.coreError.isEmpty ? "" : "：\(mirror.coreError)")
                if mirror.running, !mirror.statusBody.isEmpty { take(status: mirror.statusBody) }
                if !mirror.logs.isEmpty { appendLog(mirror.logs) }
                take(reply: mirror.reply)
            } else {
                channel = "拿不到隧道状态（消息和快照都没有）· \(SharedDirectory.diagnosis)"
            }
        } else if activeMode == "xray" {
            await measureTunnelDelay()
            if let mirror = MirrorStore.read() {
                channel = mirror.running ? "ok"
                    : "隧道核心没有在运行" + (mirror.coreError.isEmpty ? "" : "：\(mirror.coreError)")
                if !mirror.logs.isEmpty { appendLog(mirror.logs) }
            } else {
                channel = tunnelDelayMs == nil ? "扩展没有回应" : "ok"
            }
        } else {
            channel = "不知道隧道是什么模式"
        }
        if let data = await send(TunnelRequest(op: "logs")) {
            appendLog(String(data: data, encoding: .utf8) ?? "")
        }
    }

    private func appendLog(_ text: String) {
        guard !text.isEmpty else { return }
        let known = Set(log)
        for line in text.split(separator: "\n").map(String.init) where !known.contains(line) {
            log.append(line)
        }
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    /// 扩展写了崩溃信号就取走（取走后删除，避免下次重复报）
    private static func takeCrashReport() -> String? {
        guard let dir = SharedDirectory.url,
              let text = try? String(contentsOf: dir.appendingPathComponent("tunnel-crash.txt"),
                                     encoding: .utf8),
              !text.isEmpty
        else { return nil }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("tunnel-crash.txt"))
        return text
    }

    /// 核心自己打的日志（落盘的，进程被杀也留得下）
    private static func takeCoreLog() -> String? {
        guard let dir = SharedDirectory.url,
              let text = try? String(contentsOf: dir.appendingPathComponent("core-log.txt"),
                                     encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return String(text.suffix(500))
    }

    /// 扩展一步一行的痕迹（崩溃/被系统杀掉也留得下，比快照可靠）
    private static func takeTrace() -> String? {
        guard let dir = SharedDirectory.url,
              let text = try? String(contentsOf: dir.appendingPathComponent("tunnel-trace.txt"),
                                     encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " | ")
    }

    /// 扩展 stderr（Go 的 panic/fatal error 落在这里）
    private static func takeStderr() -> String? {
        guard let dir = SharedDirectory.url,
              let text = try? String(contentsOf: dir.appendingPathComponent("tunnel-stderr.txt"),
                                     encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return String(text.suffix(400))
    }

    private func take(status body: String) {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        liveActive = (json["active"] as? String) ?? ""
        liveExits = (json["exits"] as? [String]) ?? []
        let stats = json["stats"] as? [String: Any] ?? [:]
        bytesUp = (stats["bytes_up"] as? NSNumber)?.int64Value ?? 0
        bytesDown = (stats["bytes_down"] as? NSNumber)?.int64Value ?? 0
        let now = Date()
        if let sampleAt {
            let seconds = now.timeIntervalSince(sampleAt)
            if seconds > 0.5 {
                speedUp = max(0, Int64(Double(bytesUp - sampleUp) / seconds))
                speedDown = max(0, Int64(Double(bytesDown - sampleDown) / seconds))
            }
        }
        sampleAt = now
        sampleUp = bytesUp
        sampleDown = bytesDown
        rttMs = (stats["rtt_ms"] as? NSNumber)?.doubleValue ?? 0
        minRttMs = (stats["min_rtt_ms"] as? NSNumber)?.doubleValue ?? 0
        btlbwMbps = (stats["btlbw_mbps"] as? NSNumber)?.doubleValue ?? 0
        lossPct = (stats["loss_pct"] as? NSNumber)?.doubleValue ?? 0
        var rtt: [String: Int64] = [:]
        var problem: [String: String] = [:]
        var connections: [String: Int] = [:]
        var up: [String: Int64] = [:]
        var down: [String: Int64] = [:]
        for lane in (json["lanes"] as? [[String: Any]]) ?? [] {
            guard let name = lane["name"] as? String else { continue }
            if let value = lane["rtt_ms"] as? NSNumber { rtt[name] = value.int64Value }
            if let text = lane["problem"] as? String, !text.isEmpty { problem[name] = text }
            if let value = lane["connections"] as? NSNumber { connections[name] = value.intValue }
            if let value = lane["up"] as? NSNumber { up[name] = value.int64Value }
            if let value = lane["down"] as? NSNumber { down[name] = value.int64Value }
        }
        laneRtt = rtt
        laneProblem = problem
        laneConnections = connections
        laneUp = up
        laneDown = down
    }

    /// 普通节点模式没有 /status：经隧道要一次 204，量个大概延迟（每 4 秒最多一次）。
    private var lastDelayTest = Date.distantPast
    private func measureTunnelDelay() async {
        guard Date().timeIntervalSince(lastDelayTest) >= 4 else { return }
        lastDelayTest = Date()
        guard let url = URL(string: "https://www.gstatic.com/generate_204") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let started = Date()
        do {
            _ = try await URLSession.shared.data(for: request)
            tunnelDelayMs = Int(Date().timeIntervalSince(started) * 1000)
        } catch {
            tunnelDelayMs = nil
        }
    }

    /// 扩展执行指令的回执：同一条只处理一次
    private func take(reply: CommandReply?) {
        guard let reply, reply.id != lastReplyID else { return }
        lastReplyID = reply.id
        switchNotice = reply.ok ? nil : "切换失败：\(reply.text)"
    }

    /// 给节点测延迟。tsubasa 节点用核心的 relay probe（派生密钥要 64 MiB，只能在 App 进程里做）；
    /// 探测走节点服务器地址，适配器把这些地址当成 outside（VPN 外），连着也能测。
    /// 能不能无感切换：tsubasa 隧道在跑，且目标节点在启动时的节点列表里。
    /// 普通节点（Xray 核心）没有热切换，只能重连。
    func canSwitchLive(to node: Node) -> Bool {
        guard activeMode == "tsubasa", connected, let name = coreNodeNames[node.id] else { return false }
        return !name.isEmpty
    }

    /// 无感切换当前节点：写一条指令，扩展 2 秒内执行 /switch。
    /// 旧连接在旧节点上跑完，新连接走新节点，隧道不断。
    /// 返回 false 表示这个节点不支持无感，调用方自己决定是否重连。
    @discardableResult
    func switchLive(to node: Node) -> Bool {
        guard let name = coreNodeNames[node.id] else { return false }
        guard CommandStore.write(Command(id: UUID().uuidString, op: "switch", exit: name, lane: nil)) else {
            switchNotice = "切换指令没写进去"
            return true
        }
        switchNotice = "正在切到 \(node.title)…"
        return true
    }

    /// 无感切换某个分组用的节点
    @discardableResult
    func switchLane(groupName: String, to node: Node) -> Bool {
        guard activeMode == "tsubasa", let name = coreNodeNames[node.id] else { return false }
        let lane = laneTags[groupName] ?? laneTags.first { $0.key.lowercased() == groupName.lowercased() }?.value
        guard let lane else {
            switchNotice = "规则里没用到分组「\(groupName)」，不用切"
            return true
        }
        guard CommandStore.write(Command(id: UUID().uuidString, op: "lane", exit: name, lane: lane)) else {
            switchNotice = "切换指令没写进去"
            return true
        }
        switchNotice = "正在把分组「\(groupName)」切到 \(node.title)…"
        return true
    }

    /// 用 App 现在的节点表把「核心里的节点名」补回来。
    /// coreNodeNames 只在 connect() 里填过，App 重启 / 从别的 VPN 切回来时是空的，
    /// 那时点节点会被判成不支持无感切换（弹「断开并重连」）。
    func rebuildNames(nodes: [Node], groups: [NodeGroup], settings: Settings, active: Node?) {
        guard activeMode == "tsubasa", let active, !nodes.isEmpty else { return }
        let plan = ConfigBuilder.resolveGroups(rules: [], groups: groups, nodes: nodes)
        let named = ConfigBuilder.coreNames(node: active, nodes: nodes, plan: plan.resolved)
        if coreNodeNames.isEmpty {
            coreNodeNames = named.names
            coreNodeList = named.ordered
        }
    }

    /// 节点在核心里的名字（没记就是空）
    func coreName(of node: Node) -> String { coreNodeNames[node.id] ?? "" }

    func clearLatency() { nodeLatency = [:] }

    func probeNodes(_ nodes: [Node]) async {
        guard !probing else { return }
        guard !nodes.isEmpty else { return }
        probing = true
        defer { probing = false }

        var result = nodeLatency

        // 普通节点：Xray 自带的 pingBatch——每个节点一份只含它一个 outbound 的配置，
        // 经它 HEAD 一个测速网址。xrayJson 必须是字符串，不是嵌套对象。
        let xrayNodes = nodes.filter { !$0.isTsubasa }
        if !xrayNodes.isEmpty {
            var configs: [[String: Any]] = []
            for node in xrayNodes {
                let out = ConfigBuilder.outbound(node)
                guard let json = try? JSONSerialization.data(
                    withJSONObject: ["outbounds": [out]]),
                    let text = String(data: json, encoding: .utf8) else { continue }
                configs.append(["xrayJson": text, "outboundTag": "proxy"])
            }
            if let data = try? JSONSerialization.data(withJSONObject: [
                "configs": configs, "timeout": 5,
                "url": "https://www.gstatic.com/generate_204",
            ]), let request = String(data: data, encoding: .utf8) {
                let answer = await Task.detached(priority: .userInitiated) {
                    TsuxrayXrayPing(request)
                }.value
                if let raw = answer.data(using: .utf8),
                   let rows = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] {
                    for (index, row) in rows.enumerated() where index < xrayNodes.count {
                        let ok = (row["success"] as? Bool) ?? false
                        let ms = (row["delay"] as? NSNumber)?.int64Value ?? 0
                        result[xrayNodes[index].id] = ok ? max(1, ms) : 0
                    }
                }
            }
        }

        // tsubasa 节点：核心的握手探测（真实 Handshake，顺带校验密码）。
        // 密钥派生要 64 MiB，只能在 App 进程里做；探测直接走本地网络，不连 VPN 也能测。
        var list: [[String: Any]] = []
        for node in nodes where node.isTsubasa {
            list.append([
                "name": node.id.uuidString,
                "server": node.endpoint,
                "password": node.password,
                "transport": node.transport == "tcp" ? "tcp" : "udp",
                "obfs": node.obfs,
                "sni": node.sni,
                "look": node.look,
                "via": node.via,
            ])
        }
        if !list.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: list),
           let request = String(data: data, encoding: .utf8) {
            let answer = await Task.detached(priority: .userInitiated) {
                TsuxrayTsubasaProbe(request)
            }.value
            if let raw = answer.data(using: .utf8),
               let rows = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] {
                for row in rows {
                    guard let name = row["name"] as? String,
                          let id = UUID(uuidString: name) else { continue }
                    let ok = (row["ok"] as? Bool) ?? false
                    let ms = (row["rtt_ms"] as? NSNumber)?.int64Value ?? 0
                    result[id] = ok ? max(1, ms) : 0
                }
            }
        }

        nodeLatency = result
    }
}
