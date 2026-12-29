import Foundation
import NetworkExtension
import UIKit
import TsuxrayCore

/// 系统里这一份 VPN 配置：节点与设置变成程序配置放进去，起停它，问它日志与状态。
@MainActor
final class TunnelManager: ObservableObject {
    @Published private(set) var status: NEVPNStatus = .invalid
    @Published private(set) var busy = false
    @Published var problem: String?
    @Published private(set) var log: [String] = []
    /// 日志上限：普通模式 400 行（保持原状），调试详细日志打开时多留一些方便复制
    private var logLimit = 400
    @Published private(set) var bytesUp: Int64 = 0
    @Published private(set) var bytesDown: Int64 = 0
    @Published private(set) var activeMode = ""
    @Published var warnings: [String] = []
    /// 共享目录候选（自签证书排查；名字避开 yamabiko 的 paths）
    @Published var sharedGroups: [SharedDirectory.GroupRow] = []
    // 隧道质量（/status 的 stats）+ 每个分组的延迟（lanes）
    @Published private(set) var rttMs: Double = 0
    @Published private(set) var paths: [[String: Any]] = []
    @Published private(set) var minRttMs: Double = 0
    @Published private(set) var btlbwMbps: Double = 0
    @Published private(set) var lossPct: Double = 0
    @Published private(set) var laneRtt: [String: Int64] = [:]
    @Published private(set) var laneProblem: [String: String] = [:]
    @Published private(set) var laneConnections: [String: Int] = [:]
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
    /// 生成配置时各节点的指纹：节点在连接后被改过（地址/密码/传输…），
    /// 无感切换切过去的还是旧参数，必须重启隧道重新生成配置。
    private var coreFingerprints: [UUID: String] = [:]
    private var lastReplyID = ""
    /// 状态新鲜度：最后一次拿到「新鲜」/status 的时刻（控制面直回或未过期的快照）。
    /// 系统报 .connected 只说明适配器在，不说明扩展/核心还活着——扩展被 jetsam
    /// 杀掉或核心卡死时 status 可以一直是 connected，流量却全黑洞。
    @Published private(set) var tunnelStale = false
    private var lastStatusAt: Date?
    /// 正在验证的无感切换：写了指令不等于切了，限时内 liveActive 没变成目标
    /// 就强制重启隧道（带上重启要用的上下文）。
    private var pendingSwitch: (id: String, name: String, node: Node,
                                settings: Settings?, nodes: [Node], groups: [NodeGroup])?

    /// 扩展回消息的情况：ok / HTTP xxx / 扩展没有回应（给界面排查用）
    @Published private(set) var channel = ""
    /// 点「连接」的时刻：掉回 disconnected 时据此判断"这次尝试失败了"，并去读扩展的快照
    private var connectStartedAt: Date?

    private var manager: NETunnelProviderManager?
    /// 连接代次：手动断开的异步关 On-Demand 不能落到随后新连接头上。
    private var connectGeneration = 0

    init() {
        refreshSharedGroups()
        foreground = UIApplication.shared.applicationState == .active
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.setForeground(true) } })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.setForeground(false) } })
    }

    // 不写 deinit：TunnelManager 随 App 生命周期存活，观察者不用摘。

    /// 前台/后台切换：回前台立刻刷新并进入短暂高频（状态可能已全变），
    /// 去后台停掉轮询——隧道死活由扩展自己的巡检管，App 不用在后台盯。
    private func setForeground(_ active: Bool) {
        guard foreground != active else { return }
        foreground = active
        if active {
            burstUntil = Date().addingTimeInterval(12)
            restartPoll()
        } else {
            poll?.cancel()
            poll = nil
        }
    }

    /// 用户动作（连接/切换/回前台/状态变化）后：12 秒内 2 秒一刷，
    /// 并立刻刷一次不等当前 sleep 睡完——切换验证只有 6 秒窗口，
    /// 轮询睡 10 秒会把验证拖到强制重启。
    private func noteUserAction() {
        burstUntil = Date().addingTimeInterval(12)
        restartPoll()
    }

    /// 当前轮询间隔：动作后 2 秒；连接中或有流量 4 秒（界面数字要跟手）；
    /// 稳态空闲 10 秒（只剩确认还活着，扩展那边也在退避）。
    private func pollInterval() -> TimeInterval {
        if Date() < burstUntil { return 2 }
        if connecting || speedUp + speedDown > 0 { return 4 }
        return 10
    }

    private func restartPoll() {
        poll?.cancel()
        poll = nil
        // 只要不是「已断开/无效」就把轮询开着，不再只认 .connected。
        // iOS 17 + 自签（TrollStore 之外）的包上，系统可能把已经在转发流量的
        // VPN 报成 .connecting / .reasserting —— 那样 poll 永不启动，
        // refresh() 一次都不跑，界面上的流量、网速、日志就全是空的。
        // 隧道真活着没有，由 refresh() 自己问核心判断。
        guard foreground, status != .disconnected, status != .invalid else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                guard let self, !Task.isCancelled else { return }
                try? await Task.sleep(
                    nanoseconds: UInt64(self.pollInterval() * 1_000_000_000))
            }
        }
    }

    /// 重新探测一次共享目录候选（设置页出现时也调一次）
    func refreshSharedGroups() {
        sharedGroups = SharedDirectory.groupReport
    }
    private var sampleAt: Date?
    private var sampleUp: Int64 = 0
    private var sampleDown: Int64 = 0
    private var observer: NSObjectProtocol?
    private var poll: Task<Void, Never>?
    // 自适应轮询：只在前台跑。后台/非活跃直接停（App 本来就会被挂起，
    // 轮询任务留着只会在回来时补跑一串过期刷新）；回前台立刻刷新一次。
    private var foreground = false
    private var burstUntil = Date.distantPast   // 用户动作后 12 秒内 2 秒一刷
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var lastMirrorTimeSeen: Date?       // 同一份快照只算一次「新鲜」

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
            if let manager {
                follow(manager)
                ensureOnDemand(manager)
            }
            adoptMode()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// 隧道开着、但 App 是重新启动的时候（装新包、被杀）activeMode 还是空的，
    /// 那样 refresh() 就不会去要 /status，延迟流量永远显示不出来。从 VPN 配置里读回来。
    /// 节点名映射/lane/指纹也一并读回：它们是生成运行中那份配置时定的，
    /// 现场按当前选中节点重算会在重名节点上算出另一套名字，切换切错节点。
    private func adoptMode() {
        guard let proto = manager?.protocolConfiguration as? NETunnelProviderProtocol,
              let conf = proto.providerConfiguration,
              let mode = conf[Shared.modeKey] as? String
        else { return }
        if activeMode != mode { activeMode = mode }
        if coreNodeNames.isEmpty, let raw = conf[Shared.coreNamesKey] as? [String: String] {
            var names: [UUID: String] = [:]
            for (key, value) in raw { if let id = UUID(uuidString: key) { names[id] = value } }
            if !names.isEmpty { coreNodeNames = names }
        }
        if laneTags.isEmpty, let raw = conf[Shared.laneTagsKey] as? [String: String] {
            laneTags = raw
        }
        if coreFingerprints.isEmpty, let raw = conf[Shared.fingerprintsKey] as? [String: String] {
            var prints: [UUID: String] = [:]
            for (key, value) in raw { if let id = UUID(uuidString: key) { prints[id] = value } }
            coreFingerprints = prints
        }
    }

    /// 清掉一切「活状态」：实际节点、流量、延迟、lane、模式、名字映射。
    /// 断开和新连接前都要清，否则旧 actual 会被当成新会话的实际节点显示，
    /// 旧名字映射会让切换指令发给一个已经不存在的核心。
    private func clearLiveState() {
        liveActive = ""
        liveExits = []
        paths = []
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
        laneTags = [:]
        coreNodeNames = [:]
        coreNodeList = []
        coreFingerprints = [:]
        activeMode = ""
        channel = ""
        tunnelStale = false
        lastStatusAt = nil
        lastMirrorTimeSeen = nil
        pendingSwitch = nil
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
        // 状态变化本身就是事件：立刻刷新 + 短暂高频，别等稳态 10 秒间隔。
        burstUntil = Date().addingTimeInterval(12)
        restartPoll()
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
            // 以前这里只清流量/延迟，liveActive/paths/activeMode/名字映射全留着：
            // 重连后第一份新状态到之前，界面显示的「实际」还是上一个节点；
            // 若新状态一直拿不到，就整场显示旧的。全部清掉。
            clearLiveState()
        default:
            break
        }
    }

    /// 连接前自动更新在线规则：并行拉取，单表 6 秒超时，
    /// 失败保留本地缓存。
    private static func refreshProviders(_ providers: [RuleProvider]) async {
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                guard let url = URL(string: provider.url) else { continue }
                group.addTask {
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 6
                    if let (data, _) = try? await URLSession.shared.data(for: request),
                       let content = String(data: data, encoding: .utf8), !content.isEmpty {
                        try? RuleProviderStore.write(provider.name, content)
                    }
                }
            }
        }
    }

    /// 起隧道。节点是 tsubasa 就在 App 里先把密码密钥派生好（要 64 MiB，
    /// 扩展没有这么多内存）；普通节点生成 Xray 配置并挑一个回环端口。
    func connect(node: Node, settings inputSettings: Settings, nodes: [Node] = [], groups: [NodeGroup] = []) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        burstUntil = Date().addingTimeInterval(12)
        problem = nil
        warnings = []
        log = []
        logLimit = inputSettings.debugLog ? 4000 : 400
        // 旧会话的实际节点/快照/指令一律作废，别让它们冒充新会话的状态，
        // 更别让残留指令在新隧道起来后把节点切回上一个。
        // 只清活数据不清名字映射：下面校验失败提前返回时旧隧道可能还在跑，
        // 名字映射清了就再也切不动它；成功路径里它们会被新值覆盖。
        liveActive = ""
        liveExits = []
        paths = []
        tunnelStale = false
        lastStatusAt = nil
        lastMirrorTimeSeen = nil
        pendingSwitch = nil
        CommandStore.clear()
        MirrorStore.clear()
        activeMode = node.isTsubasa ? "tsubasa" : "xray"
        messageTimeouts = 0      // 新会话重新试一次消息通道

        var settings = inputSettings
        // 在线分流（分组版）：旧 Loyalsoldier/旧三表整套换成分组版，
        // 已是分组版的补缺组。连接前自动拉取在线规则（6 秒超时，
        // 失败用本地缓存不阻断连接）。
        OnlineRuleGroups.migrate(settings: &settings)
        await Self.refreshProviders(settings.providers)
        var rules: [ManualRule]
        do {
            let parsed = try RuleParser.parse(settings.manualRules)
            let expanded = RuleExpander.expand(parsed, providers: settings.providers)
            rules = expanded.rules.map { rule in
                // 分组选了「直连」的，规则动作直接改 direct，不建 lane
                guard let name = rule.groupName,
                      let group = ConfigBuilder.findGroup(name, in: groups),
                      group.useDirect == true else { return rule }
                var copy = rule; copy.action = "direct"; return copy
            }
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
        rttMs = 0
        minRttMs = 0
        btlbwMbps = 0
        lossPct = 0
        tunnelDelayMs = nil

        var provider: [String: Any] = [Shared.modeKey: node.isTsubasa ? "tsubasa" : "xray"]
        // 名字映射/lane/指纹随配置存进系统：App 被杀重启后 adoptMode 读回同一套，
        // 不用现场重算（重算在重名/改名后会和运行中的核心对不上）。
        if !coreNodeNames.isEmpty {
            provider[Shared.coreNamesKey] = Dictionary(
                uniqueKeysWithValues: coreNodeNames.map { ($0.key.uuidString, $0.value) })
            coreFingerprints = Dictionary(uniqueKeysWithValues: coreNodeList.map { ($0.id, $0.fingerprintKey) })
            provider[Shared.fingerprintsKey] = Dictionary(
                uniqueKeysWithValues: coreFingerprints.map { ($0.key.uuidString, $0.value) })
        }
        if !laneTags.isEmpty { provider[Shared.laneTagsKey] = laneTags }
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
            // 旧隧道还连着/连着中/断开中时直接 save+start 是这批 bug 的主犯：
            // 对已连接的 session 调 startVPNTunnel() 是空操作，新配置根本没被
            // 扩展读过，UI 选了新节点、实际还是旧节点（且不报错）。
            // 先停旧的，等它真正落到 disconnected 再起新的。
            if manager.connection.status != .disconnected
                && manager.connection.status != .invalid {
                manager.connection.stopVPNTunnel()
                let deadline = Date().addingTimeInterval(10)
                while manager.connection.status != .disconnected
                        && manager.connection.status != .invalid
                        && Date() < deadline {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                if manager.connection.status != .disconnected
                    && manager.connection.status != .invalid {
                    problem = "旧隧道停不下来（状态 \(manager.connection.status.rawValue)），"
                        + "新配置没有生效。到系统设置 → VPN 里关掉 TsuXray 再连接。"
                    return
                }
            }
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Shared.tunnelBundleID
            proto.serverAddress = serverAddress
            proto.providerConfiguration = provider
            // includeAllNetworks/enforceRoutes 关：开了以后连本地/蜂窝服务
            // 流量也全进隧道，核心一死整机没网且无路可绕；
            // disconnectOnSleep 关：锁屏不断隧道，靠 On-Demand/自愈唤醒。
            proto.includeAllNetworks = false
            proto.excludeLocalNetworks = false
            proto.enforceRoutes = false
            proto.disconnectOnSleep = false
            manager.protocolConfiguration = proto
            manager.localizedDescription = "TsuXray"
            manager.isEnabled = true
            // On-Demand 开：锁屏后扩展被杀/核心 cancel，
            // 解锁后任意流量/网络变化由系统自动拉起，不用进 App。
            // 手动断开时 disconnect() 会先关掉它再停，不会被拉回来；
            // 扩展内自愈重启有次数上限，死节点不会无限拉起耗电。
            connectGeneration += 1
            let odRules = onDemandRules(settings: settings, rules: rules)
            manager.isOnDemandEnabled = !odRules.isEmpty
            manager.onDemandRules = odRules.isEmpty ? nil : odRules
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

    /// On-Demand 规则（build31 革命性唤醒）：先让系统按域名评估——
    /// 已知直连域名（.cn、内置国内视频后缀、用户 direct 域名规则）
    /// neverConnect，扩展被杀后这类请求不拉起隧道、不耗电；
    /// 其余任意流量落到 Connect 兜底拉起（隧道流量唤醒）。
    /// 这是 Apple WWDC20 的官方组合（EvaluateConnection+neverConnect
    /// 在前、Connect catch-all 在后）。局限：系统只认域名，
    /// 直连 IP/未知域名仍会拉起一次；connectIfNeeded 只在 DNS
    /// 解析失败时拉起，国外域名能解析时不拉起，不能反过来用。
    /// 全局代理档不设 neverConnect（一切走隧道）。
    private func onDemandRules(settings: Settings? = nil,
                               rules: [ManualRule] = []) -> [NEOnDemandRule] {
        if settings?.ruleMode == 2 { return [] }
        let connect = NEOnDemandRuleConnect()
        connect.interfaceTypeMatch = .any
        return [connect]
    }

    /// 已有配置（装新包升级上来、隧道还连着）补上 On-Demand，
    /// 不用等用户断开重连。手动断开过的配置 status 是 disconnected，
    /// 不在这里复活它。
    private func ensureOnDemand(_ manager: NETunnelProviderManager) {
        guard manager.connection.status != .disconnected,
              manager.connection.status != .invalid else { return }
        // Preserve rules written at connect time (they carry the user's
        // direct domains + rule mode); only fill in when missing, e.g.
        // upgraded from a build without On-Demand. Overwriting here used
        // to silently drop user direct domains on every app launch.
        if manager.isOnDemandEnabled, let existing = manager.onDemandRules, !existing.isEmpty {
            return
        }
        manager.isOnDemandEnabled = true
        manager.onDemandRules = onDemandRules()
        Task { try? await manager.saveToPreferences() }
    }

    func disconnect() {
        // 用户主动断开不是连接失败：清掉 connectStartedAt，
        // 不然 90 秒内断开会把扩展轨迹当错误弹出来。
        connectStartedAt = nil
        pendingSwitch = nil
        switchNotice = nil
        // 残留指令/快照清掉：指令会被下个扩展进程重放切回旧节点，
        // 快照会被当成活状态（running=true、actual=旧节点）。
        CommandStore.clear()
        MirrorStore.clear()
        clearLiveState()
        poll?.cancel()
        poll = nil
        // 手动断开必须先关 On-Demand 并落盘再停隧道，否则系统按规则
        // 立刻把刚断的隧道拉回来。save 是异步的，用代次防它落到
        // 随后 forceRestart 新连接的配置上（那时 connect 已 +1）。
        let generation = connectGeneration
        if let manager, manager.isOnDemandEnabled {
            manager.isOnDemandEnabled = false
            manager.onDemandRules = nil
            Task { @MainActor in
                try? await manager.saveToPreferences()
                if self.connectGeneration == generation {
                    manager.connection.stopVPNTunnel()
                }
            }
        } else {
            manager?.connection.stopVPNTunnel()
        }
    }

    /// 等隧道真正落到 disconnected（重启/重连前用，别靠固定 sleep 猜）。
    func waitDisconnected(timeout: TimeInterval = 10) async -> Bool {
        guard let manager else { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while manager.connection.status != .disconnected
                && manager.connection.status != .invalid {
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return true
    }

    // MARK: 问隧道

    /// 无签名（自签）的包上 sendProviderMessage 送不到扩展：连续几次超时之后
    /// 就不要再每次都白等 4 秒了 —— 那会把 2 秒的刷新周期拖成 6 秒，界面还卡着。
    /// 超过这个次数就只走 App Group 快照，连上成功后清零重来。
    private var messageTimeouts = 0
    private var messagesDead: Bool { messageTimeouts >= 3 }
    private var messagesDeadSince: Date?

    /// 问扩展。扩展万一不回（被系统挂起），4 秒后放弃，不能把整条轮询卡死。
    private func send(_ request: TunnelRequest) async -> Data? {
        if messagesDead {
            // 以前判死后整个会话不再试：扩展后来活了也只能读快照。
            // 每 60 秒放行一次探活，通了 messageTimeouts 自然清零。
            if let since = messagesDeadSince, Date().timeIntervalSince(since) < 60 {
                return nil
            }
            messagesDeadSince = Date()
            messageTimeouts = 2   // 只放行这一次，失败立刻回到判死
        }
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

    /// 给分流诊断页用：原样问核心控制面（GET /names、/names/try?name=…）。
    func controlPublic(_ method: String, _ target: String) async -> TunnelAnswer? {
        if let answer = await control(method, target) { return answer }
        // sendProviderMessage 在无签名/自签包上送不到扩展（分流诊断
        // 一直「扩展没回」就是这个）：改走指令文件 + 快照回执，
        // 和切节点同一条已验证通的路。
        let id = UUID().uuidString
        guard CommandStore.write(Command(id: id, op: "control", exit: "",
                                         lane: nil, method: method, target: target, body: "")) else { return nil }
        for _ in 0..<50 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if let reply = MirrorStore.read()?.reply, reply.id == id {
                return TunnelAnswer(status: reply.status ?? (reply.ok ? 200 : 503),
                                    body: reply.body ?? reply.text)
            }
        }
        return nil
    }

    /// 快照多久没更新算过期。扩展巡检自适应：空闲退避到 60 秒、快照
    /// 内容没变只写 40 秒心跳，最坏快照年龄约 60 秒间隔 + leeway ≈ 70 秒。
    /// 阈值按这个定 80 秒——再小会把正常退避误判成扩展已死。代价是扩展
    /// 真被杀时界面最迟 80 秒才标无响应；切换安全不靠这个阈值，靠
    /// switchLive 的 6 秒验证超时强制重启兜底。
    private static let mirrorStaleAfter: TimeInterval = 80
    /// 多久没拿到「新」状态算隧道无响应（界面标 stale、切换走强制重启）。
    /// 与快照阈值一致：控制面通时每轮询（≤10 秒）都算新，控制面不通时
    /// 靠快照心跳（≤约 70 秒一份新的）续命，两条路都断了才判无响应。
    private static let statusStaleAfter: TimeInterval = 80

    private func markFresh(at date: Date = Date()) {
        // 快照路径传快照自己的时刻：一份 70 秒前的快照不能把
        // 「最后新鲜时刻」刷新成现在，否则过期判定永远差 80 秒。
        if let last = lastStatusAt, last > date { return }
        lastStatusAt = date
        tunnelStale = false
    }

    /// 状态过期/核心已死：清掉实际节点等活数据，别再拿旧的冒充。
    /// 不在这里自动断开——App Group 读不到时隧道可能还好好的，
    /// 真死了由扩展自己的巡检 cancelTunnelWithError 释放路由。
    private func markStale(_ why: String) {
        channel = why
        tunnelStale = true
        liveActive = ""
        liveExits = []
        paths = []
        speedUp = 0
        speedDown = 0
        sampleAt = nil
    }

    func refresh() async {
        if status == .disconnected || status == .invalid { return }
        if activeMode.isEmpty { adoptMode() }
        // 快照先读出来：回执（切换成败）只在快照里，以前控制面一通就
        // 根本不读快照，切换失败的回执永远没人看。
        let mirror = MirrorStore.read()
        let mirrorAge = mirror.map { Date().timeIntervalSince($0.time) }
        let mirrorFresh = (mirrorAge ?? .infinity) <= Self.mirrorStaleAfter
        // 同一份快照反复读到不算状态在更新：只有 time 变了才续新鲜度，
        // 否则扩展死了、快照停在原地，界面还能靠反复读它装活 80 秒。
        let mirrorIsNew = mirror.map { $0.time != lastMirrorTimeSeen } ?? false
        if mirrorIsNew, let mirror { lastMirrorTimeSeen = mirror.time }
        if let mirror, mirrorFresh {
            take(reply: mirror.reply)
            if !mirror.logs.isEmpty { appendLog(mirror.logs) }
        }
        if activeMode == "tsubasa" {
            if let answer = await control("GET", "/status") {
                if answer.status == 200 {
                    channel = "ok"
                    take(status: answer.body)
                    markFresh()
                } else {
                    // 扩展活着但核心不在跑（503 no tunnel is running 等）：
                    // 这是明确的死，不是拿不到状态。
                    markStale("隧道核心没有在运行（HTTP \(answer.status)）")
                }
            } else if let mirror {
                if !mirrorFresh {
                    markStale("隧道状态已过期（\(Int(mirrorAge ?? 0)) 秒没更新），扩展可能已停止")
                } else if mirror.running {
                    channel = "ok"
                    if !mirror.statusBody.isEmpty { take(status: mirror.statusBody) }
                    if mirrorIsNew { markFresh(at: mirror.time) }
                } else {
                    markStale("隧道核心没有在运行"
                        + (mirror.coreError.isEmpty ? "" : "：\(mirror.coreError)"))
                }
            } else {
                markStale("拿不到隧道状态（消息和快照都没有）· \(SharedDirectory.diagnosis)")
            }
        } else if activeMode == "xray" {
            await measureTunnelDelay()
            if let mirror {
                if !mirrorFresh {
                    markStale("隧道状态已过期（\(Int(mirrorAge ?? 0)) 秒没更新），扩展可能已停止")
                } else if mirror.running {
                    channel = "ok"
                    if mirrorIsNew { markFresh(at: mirror.time) }
                } else {
                    markStale("隧道核心没有在运行"
                        + (mirror.coreError.isEmpty ? "" : "：\(mirror.coreError)"))
                }
            } else if tunnelDelayMs != nil {
                channel = "ok"
                markFresh()
            } else {
                markStale("扩展没有回应")
            }
        } else {
            channel = "不知道隧道是什么模式"
        }
        // 兜底：上面各分支都「成功」但状态其实很久没更新过（例如控制面
        // 一直回旧缓存）时，按时间再判一次。
        if connected, let last = lastStatusAt,
           Date().timeIntervalSince(last) > Self.statusStaleAfter, !tunnelStale {
            markStale("隧道状态已过期（\(Int(Date().timeIntervalSince(last))) 秒没更新）")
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
        if log.count > logLimit { log.removeFirst(log.count - logLimit) }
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
        // cc=auto 的判据：上次实测丢包（百分数值）落盘，下次生成配置时
        // ConfigBuilder 读它决定 Copa 开不开。只在真有 loss_pct 时写，
        // 缺字段的 0 不能冒充实测把上次数据冲掉。
        if let measured = (stats["loss_pct"] as? NSNumber)?.doubleValue {
            UserDefaults.standard.set(measured, forKey: "lastLossPct")
        }
        var rtt: [String: Int64] = [:]
        var problem: [String: String] = [:]
        var connections: [String: Int] = [:]
        for lane in (json["lanes"] as? [[String: Any]]) ?? [] {
            guard let name = lane["name"] as? String else { continue }
            if let value = lane["rtt_ms"] as? NSNumber { rtt[name] = value.int64Value }
            if let text = lane["problem"] as? String, !text.isEmpty { problem[name] = text }
            if let value = lane["connections"] as? NSNumber { connections[name] = value.intValue }
        }
        laneRtt = rtt
        laneProblem = problem
        laneConnections = connections
        paths = (json["paths"] as? [[String: Any]]) ?? []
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

    /// 扩展执行指令的回执：同一条只处理一次。失败且正是等着验证的那条
    /// 切换时，不等超时，立刻强制重启隧道按新节点重连。
    private func take(reply: CommandReply?) {
        guard let reply, reply.id != lastReplyID else { return }
        lastReplyID = reply.id
        if reply.status != nil { return }   // control 诊断回执，不是切换
        if reply.ok {
            switchNotice = nil
        } else if let pending = pendingSwitch, pending.id == reply.id {
            forceRestart(pending, why: "切换失败（\(reply.text)）")
        } else {
            switchNotice = "切换失败：\(reply.text)"
        }
    }

    /// 无感切换没落地（回执失败/超时实际没变/状态过期）：断开旧隧道，
    /// 按目标节点重新生成配置重连。connect() 自己会等旧隧道真正停下。
    private func forceRestart(_ pending: (id: String, name: String, node: Node,
                                          settings: Settings?, nodes: [Node],
                                          groups: [NodeGroup]), why: String) {
        pendingSwitch = nil
        guard let settings = pending.settings else {
            switchNotice = "\(why)，请断开后重新连接"
            return
        }
        let node = pending.node
        let nodes = pending.nodes
        let groups = pending.groups
        Task { @MainActor in
            self.disconnect()
            self.switchNotice = "\(why)，正在重启隧道切到 \(node.title)…"
            _ = await self.waitDisconnected()
            await self.connect(node: node, settings: settings, nodes: nodes, groups: groups)
        }
    }

    /// 给节点测延迟。tsubasa 节点用核心的 relay probe（派生密钥要 64 MiB，只能在 App 进程里做）；
    /// 探测走节点服务器地址，适配器把这些地址当成 outside（VPN 外），连着也能测。
    /// 能不能无感切换：tsubasa 隧道在跑，且目标节点在启动时的节点列表里。
    /// 普通节点（Xray 核心）没有热切换，只能重连。
    func canSwitchLive(to node: Node) -> Bool {
        guard activeMode == "tsubasa", connected, !tunnelStale,
              let name = coreNodeNames[node.id], !name.isEmpty else { return false }
        // 节点在连接后被改过：核心里还是旧参数，无感切过去也不是现在这个节点
        if let print = coreFingerprints[node.id], print != node.fingerprintKey { return false }
        return true
    }

    /// 切换当前节点。能无感就写指令并限时验证 liveActive 真的变成目标；
    /// 状态已过期/核心无响应/节点改过/验证超时实际没变，一律强制重启隧道。
    /// settings/nodes/groups 是重启重连要用的上下文，调用方传进来；
    /// 没传时退回旧行为（返回 false 让调用方弹重连确认）。
    /// 返回 false 表示没处理，调用方自己决定是否重连。
    /// 全局 paths 改了：核心配置顶层 paths 只有重启才生效，无感切换同节点
    /// 会被当成功落地而实际不变。直接强制重启隧道用新配置。
    func restartForPathsChange(node: Node, settings: Settings, nodes: [Node], groups: [NodeGroup]) {
        guard connected else { return }
        forceRestart((id: UUID().uuidString, name: coreNodeNames[node.id] ?? "",
                      node: node, settings: settings, nodes: nodes, groups: groups),
                     why: "多路径 paths 已改")
    }

    /// 调试详细日志开关改了：核心的 verbose / Xray loglevel 只在启动时写进配置，
    /// 连接中切换直接重启隧道生效（和 paths 一样）。
    func restartForDebugLogChange(node: Node, settings: Settings, nodes: [Node], groups: [NodeGroup]) {
        guard connected else { return }
        forceRestart((id: UUID().uuidString, name: coreNodeNames[node.id] ?? "",
                      node: node, settings: settings, nodes: nodes, groups: groups),
                     why: settings.debugLog ? "详细日志已开启" : "详细日志已关闭")
    }

    @discardableResult
    func switchLive(to node: Node, settings: Settings? = nil,
                    nodes: [Node] = [], groups: [NodeGroup] = []) -> Bool {
        guard connected else { return false }
        let pending = (id: UUID().uuidString, name: coreNodeNames[node.id] ?? "",
                       node: node, settings: settings, nodes: nodes, groups: groups)
        // 隧道已死/状态过期：指令写进去也没人执行（或等它活过来被重放），
        // 直接重启。实际≠选中且状态新鲜时先走无感，验证不过再重启。
        if tunnelStale || activeMode != "tsubasa" || pending.name.isEmpty
            || (coreFingerprints[node.id] != nil
                && coreFingerprints[node.id] != node.fingerprintKey) {
            if settings == nil { return false }
            forceRestart(pending, why: tunnelStale ? "隧道无响应" : "当前隧道不能无感切换")
            return true
        }
        guard CommandStore.write(Command(id: pending.id, op: "switch",
                                         exit: pending.name, lane: nil)) else {
            if settings == nil {
                switchNotice = "切换指令没写进去"
                return true
            }
            forceRestart(pending, why: "切换指令没写进去")
            return true
        }
        pendingSwitch = pending
        switchNotice = "正在切到 \(node.title)…"
        noteUserAction()   // 立刻刷新 + 2 秒一刷，赶在 6 秒验证窗口内看到落地
        // 验证：6 秒内实际节点没变成目标（扩展挂起/指令丢了/核心切了个寂寞），
        // 就强制重启，不再让 UI 选中新节点、实际一直停在旧节点还没网。
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let waiting = self.pendingSwitch, waiting.id == pending.id else { return }
            if self.connected && self.liveActive == waiting.name && !self.tunnelStale {
                self.pendingSwitch = nil
                self.switchNotice = nil
            } else if self.connected {
                self.forceRestart(waiting, why: "实际节点未切换")
            } else {
                self.pendingSwitch = nil
            }
        }
        return true
    }

    /// 无感切换某个分组用的节点
    @discardableResult
    func switchLane(groupName: String, to node: Node) -> Bool {
        guard activeMode == "tsubasa", let name = coreNodeNames[node.id] else { return false }
        if tunnelStale {
            // 别把指令写进死隧道等它以后重放
            switchNotice = "隧道无响应，断开重连后再切分组"
            return true
        }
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
        noteUserAction()
        return true
    }

    /// 用 App 现在的节点表把「核心里的节点名」补回来。
    /// coreNodeNames 只在 connect() 里填过，App 重启 / 从别的 VPN 切回来时是空的，
    /// 那时点节点会被判成不支持无感切换（弹「断开并重连」）。
    func rebuildNames(nodes: [Node], groups: [NodeGroup], settings: Settings, active: Node?) {
        // 先从 VPN 配置里读回连接时存的那套（准确）；读不到（旧版配置）
        // 才现场重算兜底——重算以当前选中节点排第一，重名节点的后缀
        // 可能和运行中的核心对不上，切换验证超时会走强制重启兜底。
        adoptMode()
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
                "sni": node.effectiveSNI,
                "look": node.look,
                "hello": node.params["hello"] ?? "",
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

