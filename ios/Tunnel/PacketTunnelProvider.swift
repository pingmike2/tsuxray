import Foundation
import Darwin
import Network
import NetworkExtension
import TsuxrayCore
import HevSocks5Tunnel
import os

/// 系统的 VPN 服务。适配器归系统所有。
///
/// 两种节点两条路：
/// - tsubasa：**fd 直喂**——把适配器的 utun fd 交给 Go 核心，核心自己读写
///   （TsuxrayStartTsubasaFD）。和安卓版 Mobile.startTun(config, fd) 同一条路，
///   不再让每个包跨 gomobile 来回一趟。
/// - 普通节点：Xray-core 在本进程里跑一个只监听回环的 SOCKS 入站，适配器的包
///   交给 hev-socks5-tunnel（lwIP，C）变成 SOCKS 连接。两者共用一个 Go 运行时
///   （只有一个 framework）。
/// Darwin 通知的回调是 C 函数指针，拿不到 self，用这个全局弱引用找回 provider。
/// 只在扩展进程里用（App 那边不会设）。
private weak var tsubasaTunnelProvider: PacketTunnelProvider?
/// Darwin 通知只需要注册一次（watchCore 可能被调多次）。
private var commandNotificationHooked = false

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let log = Logger(subsystem: "cc.bgb.tsuxray", category: "tunnel")
    private var watch: DispatchSourceTimer?
    private var reading = false
    private var mode = "tsubasa"
    private var stopping = false
    private var diagnostics: [String] = []
    private let diagnosticsLock = NSLock()
    // 给 App 看的计数（Mirror）
    private let countLock = NSLock()
    private var messageCount = 0
    private var readCount = 0
    private var phase = "启动"            // 当前走到哪一步（阶段心跳，见 setPhase）
    private var phaseAt = Date()
    private var heartbeat: DispatchSourceTimer?
    private var coreLog = ""              // 启动阶段攒的核心日志（心跳里一并写进快照）
    private var startSettled = false     // startTunnel 是否已给出结果（成功或失败）
    private var tracePath: String?       // 一步一行的痕迹文件（崩溃/被杀也留得下）
    private var lastCommandID = ""      // 已经处理过的指令，别重复执行
    private let commandLock = NSLock()  // lastCommandID：目录监听线程读、巡检线程写
    private var reply: CommandReply?
    private var sawHealthy = false      // 核心曾经健康过（死判定要先有这个前提）
    private var unhealthySince: Date?   // 数据面从什么时候开始全死（90 秒死判定按时间算，不按次数）
    private var lastPathGraceAt: Date?  // 上次因路径变化给死判定宽限的时刻（防路径抖动无限推迟）
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature = ""
    // 自适应巡检：所有巡检状态只在 patrolQueue 上碰（定时器、事件唤醒都汇到这里串行执行）
    private let patrolQueue = DispatchQueue(label: "cc.bgb.tsuxray.patrol", qos: .utility)
    private var commandDirSource: DispatchSourceFileSystemObject?
    private var idleStreak = 0          // 连续多少次巡检没流量（退避档位）
    private var lastBytesTotal: Int64?  // 上次巡检的累计字节（算流量增量）
    private var lastUpTotal: Int64?
    private var lastDownTotal: Int64?
    private var lastPathRecvTotal: Int64?
    private var rxStallSince: Date?  // 有上行/连接却零下行：假活跃死会话
    private var lastReleaseAt = Date()  // 上次真正 ReleaseMemory 的时刻（足迹 >16MB 才释放，且至多 60 秒一次）
    // 扩展内自愈重启核心要用的上次启动参数（不进 App 也能重起）：
    private var lastTsubasaConfig = ""
    private var lastUtunFD: Int32 = -1
    private var restartingCore = false
    private var restartTimes: [Date] = []    // 10 分钟内自愈次数，防死循环重启耗电
    private var sleepAt: Date?               // sleep() 时刻：长锁屏后会话/NAT 多半已失效
    private var needsRouteRefresh = false    // wake/路径变化后需重启核心刷新 socket 路由
    private var lastRouteRefreshAt: Date?

    /// 局域网/保留网段 excludedRoutes（build31）：隧道活着时这类流量
    /// 由系统直接走物理网卡，根本不进扩展/核心，不唤醒巡检。
    /// CN 全量网段（5515 条）不能这么干：几千个 NEIPv4Route 会把
    /// 扩展内存顶到 jetsam 上限（见 ConfigBuilder split=client 注释），
    /// 且扩展被杀后路由即消失、挡不住 On-Demand——那条路由
    /// EvaluateConnection neverConnect 按域名挡（TunnelManager）。
    private static let lanRoutes = [
        "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
        "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24",
        "192.168.0.0/16", "198.18.0.0/15", "198.51.100.0/24",
        "203.0.113.0/24", "224.0.0.0/4", "240.0.0.0/4",
    ]
    private static let lanRoutesV6: [(String, NSNumber)] = [
        ("::1", 128), ("fe80::", 10), ("ff00::", 8), ("2001:db8::", 32),
    ]

    // MARK: - 生命周期

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        guard
            let proto = protocolConfiguration as? NETunnelProviderProtocol,
            let conf = proto.providerConfiguration,
            let mode = conf[Shared.modeKey] as? String
        else {
            completionHandler(problem("VPN 配置里没有核心配置"))
            return
        }
        self.mode = mode
        // 进程/实例可能被系统复用，上一会话的状态一律重置；
        // 残留的切换指令清掉，绝不能在新隧道上重放切回旧节点。
        stopping = false
        reading = false
        startSettled = false
        commandLock.lock(); lastCommandID = ""; commandLock.unlock()
        reply = nil
        sawHealthy = false
        unhealthySince = nil
        lastPathGraceAt = nil
        idleStreak = 0
        lastBytesTotal = nil
        lastUpTotal = nil; lastDownTotal = nil; lastPathRecvTotal = nil; rxStallSince = nil
        lastReleaseAt = Date()
        lastPathSignature = ""
        restartingCore = false
        restartTimes = []
        CommandStore.clear()
        // 诊断落盘：Go 的 panic / fatal error 打在 stderr，重定向进 App Group
        if let dir = SharedDirectory.url {
            tsx_install_crash_handler(dir.appendingPathComponent("tunnel-crash.txt").path)
            tsx_capture_stderr(dir.appendingPathComponent("tunnel-stderr.txt").path)
            tracePath = dir.appendingPathComponent("tunnel-trace.txt").path
            // 每次连接重新开始记，别混上一次的
            unlink(tracePath ?? "")
            tsx_trace(tracePath, "enter startTunnel")
            // Go 侧的 trace 要立刻挂上：PrimeTsubasaKeys 在取 fd 之前就跑，
            // 挂晚了它写的 go: PrimeKeys ok 那一行会丢。
            if let path = tracePath { TsuxraySetTraceFile(path) }
        }
        // 兜底：拉起流程 30 秒还没个结果就报错结束，别让系统超时杀（那样什么痕迹都没有）
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, !self.startSettled else { return }
            self.startSettled = true
            let text = "30 秒还没起来：卡在「\(self.phase)」，trace=\(self.traceTail())"
            self.note(text)
            tsx_trace(self.tracePath, "watchdog: " + text)
            // 用 cancelTunnelWithError 结束，系统才会把这次失败收干净
            self.cancelTunnelWithError(self.problem(text))
        }
        // 一进来就落快照：App 靠它判断扩展有没有被拉起（连不上时最要紧的信息）
        let configText = (conf[Shared.configKey] as? String) ?? (conf[Shared.xrayKey] as? String) ?? ""
        MirrorStore.write(Mirror(
            mode: mode, time: Date(), running: false, coreError: "", statusBody: "",
            logs: "扩展已启动 mode=\(mode)，配置 \(configText.count) 字符",
            messages: 0, reads: 0, writes: 0, reply: nil), force: true)
        setPhase("已进扩展")
        startHeartbeat()
        switch mode {
        case "tsubasa":
            startTsubasa(conf, completionHandler)
        case "xray":
            startXray(conf, completionHandler)
        default:
            completionHandler(problem("未知的核心类型: \(mode)"))
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        stopping = true
        reading = false
        watch?.cancel()
        watch = nil
        // commandDirSource 不在这里 cancel：它跨 stop/start 复用（事件处理
        // 里查 stopping/reading，停着时收到事件直接返回）。反复 cancel+
        // 重开有 fd 号被复用、旧 cancel handler 关掉新 fd 的竞态。
        heartbeat?.cancel()
        heartbeat = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        // 清掉指令与快照：指令留着会被下个进程重放切回旧节点，
        // 快照留着会被 App 当成活状态（running=true、actual=旧节点）。
        CommandStore.clear()
        MirrorStore.write(Mirror(
            mode: mode, time: Date(), running: false, coreError: "", statusBody: "",
            logs: "隧道已停止", messages: 0, reads: 0, writes: 0, reply: nil), force: true)
        // completion 必须限时交还：TsuxrayStopTsubasa 内部等核心 goroutine
        // 全部退出（<-done），核心卡死时它永远不返回——以前就这么扣着
        // completion，系统不拆适配器/路由/DNS，整机没网，退 App 也没用，
        // 只能重启手机。5 秒没停干净也先交还，系统拆掉隧道释放网络，
        // 扩展进程随后会被系统终止。
        let lock = NSLock()
        var finished = false
        func finish() {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true
            lock.unlock()
            completionHandler()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            if self.mode == "tsubasa" {
                TsuxrayStopTsubasa()
            } else {
                hev_socks5_tunnel_quit()
                _ = TsuxrayStopXray()
            }
            finish()
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 5) {
            tsx_trace(self.tracePath, "stopTunnel: 核心 5 秒没停干净，先交还 completion 释放网络")
            finish()
        }
    }

    // MARK: - 休眠与唤醒
    //
    // 锁屏后系统会把扩展挂起，挂起前挂着的 readPackets 回调会被丢掉；
    // 亮屏回来没人再挂新的读包，隧道就成了「连着但没流量」。所以醒来时
    // 换代重挂一次，巡检发现读包链断了也会补挂。

    override func sleep() async {
        sleepAt = Date()
        // 睡前落一份最新快照，App 醒来读到的至少是睡前那一刻的真状态
        if reading && !stopping { mirror(force: true) }
    }

    override func wake() {
        // fd 直喂之后读包在 Go 里，不用重新挂回调；但长睡后 NAT/会话可能
        // 已死、路径可能已换（Wi-Fi↔蜂窝）。醒来立刻执行积压指令并写
        // 新快照，让 App 的过期判定和下面的死判定尽早拿到真状态，
        // 而不是等巡检慢慢恢复、界面一直显示睡前的「已连接」。
        guard reading, !stopping else { return }
        // 长锁屏（>30s）后 UDP socket 绑的旧路径/NAT 映射多半已失效，
        // /status 还可能显示旧 path 活着（探针没来得及判死），流量却黑洞。
        // 标记路由刷新：巡检里直接扩展内重启核心，新 socket 走当前路由。
        // 不重下发 setTunnelNetworkSettings：那会让系统换 utun、fd 失效，
        // 路由/DNS 本身没变，失效的是核心 socket。
        if let at = sleepAt, Date().timeIntervalSince(at) > 30 {
            patrolQueue.async { [weak self] in self?.needsRouteRefresh = true }
        }
        sleepAt = nil
        // inspect(reason:"wake") 里若核心已死/数据面全死，会在扩展内
        // 直接重启核心（restartCoreInPlace），不等 App、不等 90 秒死判定。
        requestInspect("wake", resetBackoff: true)
    }

    /// App 的问题：日志，以及 tsubasa 控制面（不出端口，进程内问）。
    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: ((Data?) -> Void)?) {
        countLock.lock(); messageCount += 1; countLock.unlock()
        guard let request = try? JSONDecoder().decode(TunnelRequest.self, from: messageData) else {
            completionHandler?(nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            switch request.op {
            case "logs":
                let body = self.mode == "tsubasa" ? TsuxrayTsubasaLogs() : self.note(nil, read: true)
                completionHandler?(body.data(using: .utf8))
            case "control":
                if self.mode == "tsubasa" {
                    let answer = TsuxrayTsubasaControl(request.method, request.target, request.body)
                    completionHandler?(answer.data(using: .utf8))
                } else {
                    let answer = TunnelAnswer(status: 200, body: self.note(nil, read: true))
                    completionHandler?(try? JSONEncoder().encode(answer))
                }
            default:
                completionHandler?(nil)
            }
        }
    }

    // MARK: - tsubasa

    private func startTsubasa(_ conf: [String: Any],
                              _ completionHandler: @escaping (Error?) -> Void) {
        guard let config = conf[Shared.configKey] as? String else {
            completionHandler(problem("没有 tsubasa 配置"))
            return
        }
        TsuxraySetMemoryLimit(Shared.memoryLimitMB)
        // 密码派生要 64 MiB，超过扩展的额度：App 算好交进来。
        if let keys = conf[Shared.keysKey] as? String, !keys.isEmpty {
            var error: NSError?
            if !TsuxrayPrimeTsubasaKeys(keys, &error) {
                log.error("the keys from the application were not taken: \(error?.localizedDescription ?? "?", privacy: .public)")
            }
        }
        let state = stateDirectory()

        // 和安卓版同样的顺序（establishTun → Mobile.startTun(config, fd)）：
        // 先把系统适配器建起来拿到 utun fd，再把 fd 交给核心由 Go 自己读写。
        // 走 gomobile 的回调适配器（PacketFlow）每包都要跨语言来回一次，这条路
        // 官方从没在真机上跑过；fd 直喂在安卓上已经跑了不知道多少次。
        setPhase("先建适配器")
        DispatchQueue.global(qos: .userInitiated).async {
            self.applyFromConfig(config) { error in
                if let error {
                    tsx_trace(self.tracePath, "applyFromConfig failed: \(error.localizedDescription)")
                    completionHandler(self.problem("适配器建立失败: \(error.localizedDescription)"))
                    return
                }
                tsx_trace(self.tracePath, "applyFromConfig done")
                // setTunnelNetworkSettings 的回调在主线程上：TsuxrayStartTsubasaFD
                // 要阻塞最多 20 秒等核心起来，堵住主线程会被系统 watchdog 当场杀掉
                // （无崩溃报告、无日志、足迹只有几 MB）。所以丢回后台线程。
                DispatchQueue.global(qos: .userInitiated).async {
                // 先试 KVC（iOS 15 上一直能用），拿不到再扫 fd 表（iOS 16+ 的兜底，
                // WireGuard / tun-rs 都这么做）。
                tsx_trace(self.tracePath, "resolving utun fd")
                var fd: Int32 = -1
                if let kvc = self.packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32,
                   kvc >= 0 {
                    fd = kvc
                    tsx_trace(self.tracePath, "utun fd via KVC = \(fd)")
                }
                if fd < 0 {
                    fd = tsx_utun_fd()
                    tsx_trace(self.tracePath, "utun fd via scan = \(fd)")
                }
                if fd < 0 {
                    completionHandler(self.problem("找不到系统的适配器 (utun fd)"))
                    return
                }
                // 直接用系统那个 fd，不 dup：WireGuard 的 tunnelFileDescriptor() 也是
                // 找到就用原来的。之前 dup 出来的那份 Go 能打开、能起隧道，但读不到
                // 任何包（数据面 read=0）—— dup 出来的 fd 在 utun 上没有数据可读。
                // Go 侧 Close 只关自己那份的问题由下面的 hold 处理（见 utun.go 的 keepFD）。
                tsx_trace(self.tracePath, "using fd -> \(fd)")
                let up = fd
                self.lastTsubasaConfig = config
                self.lastUtunFD = up
                self.setPhase("调用 StartTsubasaFD（fd=\(up)，等核心启动）")
                tsx_trace(self.tracePath, "before TsuxrayStartTsubasaFD fd=\(up) config=\(config.count) chars")
                // 核心也往同一个 trace 文件里打点：能分清是「没进 Go」还是「卡在 Go 里」
                if let path = self.tracePath { TsuxraySetTraceFile(path) }
                // 核心的日志也落盘：进程被杀时内存里那份就没了
                if let dir = SharedDirectory.url {
                    var logError: NSError?
                    if !TsuxraySetLogFile(dir.appendingPathComponent("core-log.txt").path, &logError) {
                        tsx_trace(self.tracePath, "log file failed: \(logError?.localizedDescription ?? "?")")
                    }
                }
                var startError: NSError?
                let settings = TsuxrayStartTsubasaFD(config, state, Int(up), &startError)
                tsx_trace(self.tracePath, "after TsuxrayStartTsubasaFD -> \(settings.count) chars, err=\(startError?.localizedDescription ?? "nil")")
                if let startError {
                    completionHandler(self.problem(startError.localizedDescription))
                    return
                }
                guard let wanted = Wanted(json: settings) else {
                    TsuxrayStopTsubasa()
                    completionHandler(self.problem("核心没有给出适配器该有的东西"))
                    return
                }
                self.note("核心已启动（适配器 \(wanted.address)/\(wanted.prefix) mtu \(wanted.mtu) 排除 \(wanted.outside.count) 条）")
                self.heartbeat?.cancel()
                self.heartbeat = nil
                self.reading = true
                self.watchCore()
                self.startSettled = true
                completionHandler(nil)
                }
            }
        }
    }

    /// 按配置把适配器整个建好（地址、MTU、DNS、排除的服务器），只建一次。
    ///
    /// 核心的 RunTunnel 一旦启动就会开始收发，所以适配器必须在它启动之前
    /// 已经在位——这和安卓版 establishTun → Mobile.startTun(config, fd) 一样。
    /// 之后再改一次隧道设置会让系统换一个 utun（fd 变掉），所以只建这一次。
    private func applyFromConfig(_ config: String, done: @escaping (Error?) -> Void) {
        let addr = tunAddress(in: config) ?? "10.9.0.2"
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: addr)
        let v4 = NEIPv4Settings(addresses: [addr], subnetMasks: ["255.255.255.0"])
        v4.includedRoutes = [NEIPv4Route.default()]
        // 服务器自己不能进隧道，否则节点连不上（核心会把服务器列在 outside 里）
        v4.excludedRoutes = serverRoutes(in: config).compactMap(route)
        settings.ipv4Settings = v4
        // IPv6：只要核心没有明确说「把 v6 留给物理网卡」（route.ipv6 = "direct"），
        // 就把 v6 也配进适配器 —— 官方 yamabiko mobile/vpn 就是这么做的。
        // 不配 ipv6Settings 时系统只把 v4 送进来，手机自带的 v6 从物理网卡走：
        // 走代理的机器上这是 IPv6 泄漏，优先 AAAA 的应用直接绕过隧道（分流对它
        // 等于没做）。配了以后核心自己决定：
        //   block（默认/禁止档）→ 核心拒掉 v6，应用回退 IPv4；
        //   tunnel（隧道内 IPv6）→ 由隧道承载，地址取 tun-addr 里那一段；
        //   direct → 上面这个 if 跳过，v6 留在物理网卡上（核心不接管）。
        // 没有 v6 段时用占位地址 fd79:616d:6162::2（官方用的同一个），block 档下
        // 核心不会真用它。
        if ipv6Route(in: config) != "direct" {
            let v6addr = tunAddressV6(in: config) ?? "fd79:616d:6162::2"
            let v6 = NEIPv6Settings(addresses: [v6addr], networkPrefixLengths: [64])
            v6.includedRoutes = [NEIPv6Route.default()]
            // 节点服务器如果是 IPv6 地址，也要留在隧道外（否则连不上节点）
v6.excludedRoutes = serverRoutesV6(in: config)
            settings.ipv6Settings = v6
        }
        // DNS servers must match the core config (domestic mode uses CN
        // resolvers); hardcoding 1.1.1.1 sent every lookup, including
        // direct CN names, through foreign DNS and woke the core for it.
        // matchDomains [""] stays: split-DNS by exclusion is not offered
        // by NEDNSSettings, and unknown proxy names must not leak to the
        // system resolver. Direct-name wake avoidance happens earlier,
        // in On-Demand neverConnect, before the extension exists.
        let dns = NEDNSSettings(servers: ["1.1.1.1", "8.8.8.8"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        settings.mtu = NSNumber(value: 1280)  // 与核心 tun-mtu 对齐（warp 路径 PMTU 1400）

        // 回调不一定回来（Apple 的 setTunnelNetworkSettings 在某些情况下不调
        // completionHandler）——卡在这里就没有任何日志、没有任何错误，连接直接
        // 失败。所以加一个 3 秒兜底：回调先到用回调的结果，没到就按成功继续，
        // 后面 tsx_utun_fd() 拿不到 fd 会当场报出来。
        var finished = false
        let lock = NSLock()
        func finish(_ error: Error?) {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true
            lock.unlock()
            done(error)
        }
        setTunnelNetworkSettings(settings) { error in finish(error) }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3) {
            lock.lock()
            let pending = !finished
            lock.unlock()
            if pending {
                tsx_trace(self.tracePath, "setTunnelNetworkSettings 回调 3 秒没回来，继续往下走")
                finish(nil)
            }
        }
    }

    /// 配置里 nodes 那一行各个节点的服务器 IP（逗号分隔的 tsubasa://...@host:port）。
    /// 从 "tsubasa://密码@HOST:端口?…" 这样一段里取出 HOST。
    /// IPv6 字面量带方括号（[2603:…:c6d0]:15377），不能按第一个 ":" 截断——
    /// 那样取出来的是 "2603"，当路由用等于没排除（v6 节点探测不到延迟就是这么来的）。
    private func dnsServers(in config: String) -> [String] {
        for line in config.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("dns") else { continue }
            let ips = text.split(separator: "\"").map(String.init)
                .filter { $0.contains(".") && $0.allSatisfy({ $0.isNumber || $0 == "." }) }
            if !ips.isEmpty { return ips }
        }
        return ["1.1.1.1", "8.8.8.8"]
    }

    private func hostOf(_ piece: Substring) -> String {
        if piece.hasPrefix("[") {
            return piece.dropFirst().prefix { $0 != "]" }.description
        }
        let host = piece.prefix { $0 != ":" && $0 != "?" && $0 != "#" && $0 != "\"" && $0 != "]" }
        return String(host)
    }

    private func serverRoutes(in config: String) -> [String] {
        var out: [String] = []
        for line in config.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("nodes") else { continue }
            for piece in text.split(separator: "@") {
                let ip = hostOf(piece)
                if ip.isEmpty || ip.contains("://") { continue }
                // IPv6 字面量由 serverRoutesV6 处理
                if !ip.contains(":") { out.append(ip + "/32") }
            }
        }
        return out
    }

    /// 配置里的 tun-addr（形如 "10.9.0.2/24" 或 "10.9.0.2/24,fd09::2/64"），
    /// 只要 IPv4 地址那一段。
    private func tunAddress(in config: String) -> String? {
        for part in tunAddrParts(in: config) where !part.contains(":") {
            return part.split(separator: "/").first.map(String.init)
        }
        return nil
    }

    /// 配置里 [route] 的 ipv6 值：block / direct / tunnel（没写按 block）。
    private func ipv6Route(in config: String) -> String {
        for line in config.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("ipv6") else { continue }
            guard let start = text.firstIndex(of: "\"") else { continue }
            let rest = text[text.index(after: start)...]
            guard let end = rest.firstIndex(of: "\"") else { continue }
            return String(rest[rest.startIndex..<end])
        }
        return "block"
    }

    /// tun-addr 里的 IPv6 地址（有才返回）。
    private func tunAddressV6(in config: String) -> String? {
        for part in tunAddrParts(in: config) where part.contains(":") {
            return part.split(separator: "/").first.map(String.init)
        }
        return nil
    }

    /// tun-addr 的整条字符串按逗号拆开：""10.9.0.2/24,fd09::2/64"" → ["10.9.0.2/24","fd09::2/64"]。
    private func tunAddrParts(in config: String) -> [String] {
        for line in config.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("tun-addr") else { continue }
            guard let start = text.firstIndex(of: "\"") else { continue }
            let rest = text[text.index(after: start)...]
            guard let end = rest.firstIndex(of: "\"") else { continue }
            let value = String(rest[rest.startIndex..<end])
            return value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return []
    }

    /// 节点服务器是 IPv6 字面量时，它要留在隧道外（否则连不上节点）。
    private func serverRoutesV6(in config: String) -> [NEIPv6Route] {
        var out: [NEIPv6Route] = []
        for line in config.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("nodes") else { continue }
            for piece in text.split(separator: "@") {
                let ip = hostOf(piece)
                if ip.isEmpty || ip.contains("://") { continue }
                if ip.contains(":") {
                    out.append(NEIPv6Route(destinationAddress: ip, networkPrefixLength: 128))
                }
            }
        }
        return out
    }

    // MARK: - Xray

    private func startXray(_ conf: [String: Any],
                           _ completionHandler: @escaping (Error?) -> Void) {
        guard let xrayJSON = conf[Shared.xrayKey] as? String,
              let socksPort = conf[Shared.socksPortKey] as? Int, socksPort > 0
        else {
            completionHandler(problem("没有 Xray 配置"))
            return
        }
        TsuxraySetMemoryLimit(Shared.memoryLimitMB)
        // geoip.dat / geosite.dat 在扩展自己的 bundle 里
        let assets = (conf[Shared.assetsKey] as? String) ?? Bundle.main.bundlePath
        TsuxraySetAssetDir(assets)
        DispatchQueue.global(qos: .userInitiated).async {
            let problem = TsuxrayStartXray(xrayJSON)
            if !problem.isEmpty {
                completionHandler(self.problem("Xray 启动失败: \(problem)"))
                return
            }
            self.note("Xray 已启动 (版本 \(TsuxrayXrayVersion()))，SOCKS 入站 127.0.0.1:\(socksPort)")
            self.applyXray(socksPort: socksPort, completionHandler)
        }
    }

    /// 适配器 172.19.0.1/30 与 fd00::2，一切路由进隧道，DNS 1.1.1.1；
    /// 适配器起来以后把它的 fd 交给 hev-socks5-tunnel 跑起来。
    private func applyXray(socksPort: Int, _ completionHandler: @escaping (Error?) -> Void) {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let v4 = NEIPv4Settings(addresses: ["172.19.0.1"], subnetMasks: ["255.255.255.252"])
        v4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = v4
        let v6 = NEIPv6Settings(addresses: ["fd00::2"], networkPrefixLengths: [64])
        v6.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = v6
        let dns = NEDNSSettings(servers: ["1.1.1.1"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        settings.mtu = NSNumber(value: 1500)

        setTunnelNetworkSettings(settings) { error in
            if let error {
                _ = TsuxrayStopXray()
                completionHandler(error)
                return
            }
            let fd = tsx_utun_fd()
            if fd < 0 {
                _ = TsuxrayStopXray()
                completionHandler(self.problem("找不到系统的适配器 (utun fd)"))
                return
            }
            self.note("适配器已就绪，utun fd=\(fd)，交给 hev-socks5-tunnel")
            let hevConfig = """
            tunnel:
              mtu: 1500
              ipv4: 172.19.0.1
              ipv6: 'fd00::2'
              icmp: 'reply'
            socks5:
              port: \(socksPort)
              address: 127.0.0.1
              udp: 'udp'
            misc:
              log-level: warn
              task-stack-size: 24576
              tcp-buffer-size: 4096
              max-session-count: 768
              connect-timeout: 5000
              read-write-timeout: 60000
              limit-nofile: 65535

            """
            self.heartbeat?.cancel()
            self.heartbeat = nil
            self.reading = true
            self.watchCore()
            DispatchQueue.global(qos: .userInitiated).async {
                let code = hevConfig.withCString { pointer in
                    Int32(hev_socks5_tunnel_main_from_str(
                        UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self),
                        UInt32(hevConfig.utf8.count), fd))
                }
                self.note("hev-socks5-tunnel 退出，返回 \(code)")
                if !self.stopping {
                    self.reading = false
                    self.cancelTunnelWithError(self.problem("tun2socks 退出 (\(code))"))
                }
            }
            self.startSettled = true
            completionHandler(nil)
        }
    }

    // MARK: - 适配器

    private func escaped(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private func mask(_ prefix: Int) -> String {
        let bits: UInt32 = prefix <= 0 ? 0 : (prefix >= 32 ? ~0 : ~UInt32(0) << UInt32(32 - prefix))
        return "\(bits >> 24).\((bits >> 16) & 0xff).\((bits >> 8) & 0xff).\(bits & 0xff)"
    }

    private func route(_ network: String) -> NEIPv4Route? {
        let parts = network.split(separator: "/")
        guard parts.count == 2, let prefix = Int(parts[1]), (0...32).contains(prefix) else {
            return nil
        }
        return NEIPv4Route(destinationAddress: String(parts[0]), subnetMask: mask(prefix))
    }

    // MARK: - 包

    /// 把扩展此刻的情况写进 App Group，App 的消息送不到时读它
    @discardableResult
    private func mirror(force: Bool = false, includeLogs: Bool = true) -> String {
        countLock.lock()
        let counts = (messageCount, readCount, 0)
        countLock.unlock()
        let running = mode == "tsubasa" ? TsuxrayTsubasaRunning() : TsuxrayXrayRunning()
        var statusBody = ""
        var coreError = ""
        if mode == "tsubasa" {
            let raw = TsuxrayTsubasaControl("GET", "/status", "")
            if let data = raw.data(using: .utf8),
               let answer = try? JSONDecoder().decode(TunnelAnswer.self, from: data),
               answer.status == 200 {
                statusBody = answer.body
            }
            coreError = TsuxrayTsubasaLastError()
        }
        // tsubasa 的核心日志也要进 mirror：之前这里写死空串，所以 App 里日志永远是空的
        if mode == "tsubasa", includeLogs {
            let fresh = TsuxrayTsubasaLogs()
            if !fresh.isEmpty { _ = note(fresh) }
        }
        MirrorStore.write(Mirror(
            mode: mode, time: Date(), running: running, coreError: coreError,
            statusBody: statusBody,
            logs: String(note(nil, read: true).suffix(2048)),
            messages: counts.0, reads: counts.1, writes: 0, reply: reply), force: force)
        return statusBody
    }

    /// 核心数据面还活着吗。TsuxrayTsubasaRunning() 只是「cancel 闭包还在」，
    /// 核心卡死/长睡后会话全死时它照样是 true——以前巡检只看它，
    /// 于是显示已连接、流量全黑洞、永不自愈。看 /status 的真信号：
    /// waiting（无会话）或全部 path dead = 数据面死了。
    /// 返回 nil 表示 status 里没有足够信号（单 path 时 paths 不下发），不判死。
    private func dataPlaneAlive(statusBody: String) -> Bool? {
        guard let data = statusBody.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        // 312 idle parking reports waiting while healthy; do not call it dead.
        // waiting 是 {name, problem} 字典（control.go），出现即无会话；
        // 旧代码查 waiting["waiting"] Bool 永远查不到，死判定一直没触发。
        if json["waiting"] is [String: Any] {
            return false
        }
        if let paths = json["paths"] as? [[String: Any]], !paths.isEmpty {
            return paths.contains { ($0["dead"] as? Bool) != true }
        }
        // 有 active 节点且不在 waiting：至少会话层是通的
        if let active = json["active"] as? String, !active.isEmpty { return true }
        return nil
    }

    /// App 写进 App Group 的指令：换当前节点 / 换某个分组用的节点。
    /// tsubasa 的 /switch 是无缝的：旧连接在旧节点上跑完，新连接走新节点，隧道不断。
    /// 返回是否真执行了一条新指令（巡检据此把下一次间隔压到 5 秒确认落地）。
    @discardableResult
    private func runCommand() -> Bool {
        guard mode == "tsubasa", let command = CommandStore.read() else { return false }
        commandLock.lock()
        let isNew = command.id != lastCommandID
        if isNew { lastCommandID = command.id }
        commandLock.unlock()
        guard isNew else { return false }
        if command.op == "control" {
            let raw = TsuxrayTsubasaControl(command.method ?? "GET", command.target ?? "", command.body ?? "")
            if let data = raw.data(using: .utf8),
               let answer = try? JSONDecoder().decode(TunnelAnswer.self, from: data) {
                reply = CommandReply(id: command.id, ok: answer.status == 200, text: "", status: answer.status, body: answer.body)
            } else {
                reply = CommandReply(id: command.id, ok: false, text: "核心没有回应", status: 503, body: "")
            }
            return true
        }
        var target = "/switch?exit=" + escaped(command.exit)
        if let lane = command.lane, !lane.isEmpty { target += "&lane=" + escaped(lane) }
        let raw = TsuxrayTsubasaControl("POST", target, "")
        var ok = false
        var text = ""
        if let data = raw.data(using: .utf8),
           let answer = try? JSONDecoder().decode(TunnelAnswer.self, from: data) {
            ok = answer.status == 200 || answer.status == 202
            text = ok ? "已切到 \(command.exit)" : answer.body
        } else {
            text = "核心没有回应"
        }
        let what = (command.lane ?? "").isEmpty ? "节点" : "分组 \(command.lane ?? "")"
        note("切换\(what)到 \(command.exit)：\(text)")
        reply = CommandReply(id: command.id, ok: ok, text: text)
        return true
    }

    // MARK: - 自适应巡检
    //
    // 不再固定 5 秒一巡。扩展在 fd 直喂模式下看不到每个包（Go 直接读 utun），
    // 「有流量请求」只能从 /status 的累计字节增量与打开的连接数判断——
    // 所以巡检间隔按上一个间隔里发生的事定，事件则立刻唤醒不等间隔：
    // - 有流量（字节增量 ≥4KB 或有打开的连接）：数据面已被流量证明活着，
    //   下次 30 秒后。真死了流量会停，下一次巡检就转入不健康排程。
    // - 空闲且健康：5 → 15 → 30 → 60 秒退避。空闲时隧道死活不影响任何
    //   流量，查那么勤纯耗电；真有流量进来，字节增量会把它拉回 30 秒档，
    //   路径变化/唤醒/指令更是立刻巡检。
    // - 数据面全死（曾经健康过）：不退避。按 unhealthySince + 90 秒的
    //   截止点排程（至多 15 秒查一次、最后一次正落在截止点），到点主动
    //   cancel 释放路由/DNS——死判定仍是约 90 秒，不被退避拉长。
    // - 还没健康过（启动建会话中）：退避但封顶 15 秒，别让首次健康
    //   判定和 App 的状态刷新等太久。
    // 事件唤醒（立刻巡检并把退避清零）：NWPathMonitor 路径变化、指令
    // 文件变化（DispatchSource 监听共享目录 + 原有 Darwin 通知双保险）、
    // 系统 wake()。切换指令因此不被巡检间隔拖住，执行后下一次巡检还
    // 压到 5 秒确认 actual 落地并把回执写进快照。
    // 快照写盘另有内容哈希把关（MirrorStore.write）：内容没变不写，
    // 只剩 40 秒一次心跳写刷新时间戳；App 过期阈值按最坏快照年龄
    // （60 秒间隔 + leeway）定为 80 秒。

    /// 事件唤醒入口：汇到 patrolQueue 串行执行，和定时巡检不打架。
    private func requestInspect(_ reason: String, resetBackoff: Bool = false) {
        patrolQueue.async { [weak self] in
            guard let self, self.reading, !self.stopping else { return }
            self.inspect(reason: reason, resetBackoff: resetBackoff)
        }
    }

    /// 一次性定时器排下一次巡检（不用 repeating：每次间隔都按当前状态算）。
    /// leeway 给系统合并唤醒的余地，间隔越长 leeway 越大（封顶 10 秒）。
    private func scheduleNextInspect(after interval: TimeInterval) {
        watch?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: patrolQueue)
        let leeway = min(10.0, interval / 4)
        timer.schedule(deadline: .now() + interval,
                       leeway: .milliseconds(Int(leeway * 1000)))
        timer.setEventHandler { [weak self] in
            guard let self, self.reading, !self.stopping else { return }
            self.inspect(reason: "timer")
        }
        timer.resume()
        watch = timer
    }

    private func nextIdleInterval() -> TimeInterval {
        let steps: [TimeInterval] = [5, 15, 30, 60]
        let interval = steps[min(idleStreak, steps.count - 1)]
        idleStreak += 1
        return interval
    }

    /// /status 里的流量信号：累计字节增量 + 打开的连接数（lanes 汇总）。
    /// 计数器回退（切客户端重建）时增量按 0 算并重设基线。
    private func trafficSignal(statusBody: String) -> (delta: Int64, connections: Int, up: Int64, down: Int64, pathRecv: Int64) {
        guard let data = statusBody.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return (0, 0, 0, 0, 0) }
        let stats = json["stats"] as? [String: Any] ?? [:]
        let upTotal = (stats["bytes_up"] as? NSNumber)?.int64Value ?? 0
        let downTotal = (stats["bytes_down"] as? NSNumber)?.int64Value ?? 0
        let total = upTotal + downTotal
        var upDelta: Int64 = 0, downDelta: Int64 = 0
        if let l = lastUpTotal, upTotal >= l { upDelta = upTotal - l }
        if let l = lastDownTotal, downTotal >= l { downDelta = downTotal - l }
        lastUpTotal = upTotal; lastDownTotal = downTotal
        let pathRecvTotal = ((json["paths"] as? [[String: Any]]) ?? []).reduce(Int64(0)) { $0 + (($1["received"] as? NSNumber)?.int64Value ?? 0) }
        var pathRecvDelta: Int64 = 0
        if let l = lastPathRecvTotal, pathRecvTotal >= l { pathRecvDelta = pathRecvTotal - l }
        lastPathRecvTotal = pathRecvTotal
        var delta: Int64 = 0
        if let last = lastBytesTotal, total >= last { delta = total - last }
        lastBytesTotal = total
        var connections = 0
        for lane in (json["lanes"] as? [[String: Any]]) ?? [] {
            connections += (lane["connections"] as? NSNumber)?.intValue ?? 0
        }
        return (delta, connections, upDelta, downDelta, pathRecvDelta)
    }

    /// 一次巡检。只在 patrolQueue 上跑。
    private func inspect(reason: String, resetBackoff: Bool = false) {
        guard reading, !stopping else { return }
        if resetBackoff { idleStreak = 0 }
        let hadCommand = runCommand()
        let statusBody = mirror(force: hadCommand, includeLogs: reason != "timer" || idleStreak < 2)
        guard reading, !stopping else { return }
        let now = Date()
        // 运行期还内存：只在进程足迹超过 16MB 时才 ReleaseMemory，
        // 不再定时无条件释放（GC+FreeOSMemory 本身耗电，足迹不高时
        // 还了也白还）。足迹用 tsx_footprint()（phys_footprint，
        // jetsam 看的数）便宜地查；至多 60 秒释放一次，防足迹持续
        // 偏高时每次巡检都 GC 抖动。心跳在启动成功后被 cancel，
        // 它里面的 ReleaseMemory 从来没在运行期执行过——长后台足迹
        // 只涨不还被 jetsam 杀，就是这么来的，这条不能丢。
        if mode == "tsubasa", now.timeIntervalSince(lastReleaseAt) >= 60 {
            if releaseMemoryIfFootprintHigh() { lastReleaseAt = now }
        }
        if mode == "tsubasa" {
            if !TsuxrayTsubasaRunning() {
                // 核心死了但适配器还在：先在扩展内用原配置+原 fd 重起，
                // 不用等用户进 App。重起不了/太频繁才 cancel 交给
                // On-Demand 由系统按流量重新拉起整个扩展。
                if restartCoreInPlace(why: "核心已停止") { return }
                let why = TsuxrayTsubasaLastError()
                reading = false
                cancelTunnelWithError(problem(why.isEmpty ? "隧道已结束" : why))
                return
            }
        } else if !TsuxrayXrayRunning() {
            reading = false
            hev_socks5_tunnel_quit()
            cancelTunnelWithError(problem("Xray 核心已结束"))
            return
        }
        // 路由刷新：长锁屏唤醒/路径变化后不等死判定（旧 path 可能假活），
        // 直接重启核心让 socket 绑新路由；30 秒内只刷一次防路径抖动连环重启。
        if needsRouteRefresh, mode == "tsubasa" {
            needsRouteRefresh = false
            if lastRouteRefreshAt.map({ now.timeIntervalSince($0) >= 30 }) ?? true {
                lastRouteRefreshAt = now
                unhealthySince = nil
                if restartCoreInPlace(why: "唤醒/路径变化路由刷新（reason=\(reason)）", force: true) { return }
            }
        }
        let health = mode == "tsubasa" ? dataPlaneAlive(statusBody: statusBody) : nil
        var interval: TimeInterval
        if health == false {
            // 有包进来（字节在涨）却没会话 = 规则外流量正在等隧道，
            // 或刚 wake/路径刚变：立刻扩展内重启核心，别让流量黑洞
            // 90 秒、更别等用户进 App。纯空闲全死才走下面 90 秒判定。
            let signal = trafficSignal(statusBody: statusBody)
            // 只让隧道流量请求触发自愈：wake/路径变化本身不重启，
            // 直连流量不进会话计数、不触发；有隧道包在等（字节涨/有连接）才重启。
            if reason == "wake" || reason == "path" {
                if restartCoreInPlace(why: "唤醒/路径变化后无会话（reason=\(reason)）", force: true) { return }
            }
            if (signal.delta > 0 || signal.connections > 0),
               let since = unhealthySince, now.timeIntervalSince(since) >= 20 {
                if restartCoreInPlace(why: "数据面全死30秒（reason=\(reason)）") { return }
            }
            if unhealthySince == nil { unhealthySince = now }
            if sawHealthy {
                // 数据面全死：90 秒截止点排程，不退避。到点主动 cancel——
                // 系统拆掉适配器/默认路由/DNS，手机网络先恢复，而不是
                // 黑洞到用户重启手机。90 秒足够核心自己重连/换路径，
                // 短暂抖动不会误杀。
                let since = unhealthySince ?? now
                unhealthySince = since
                let elapsed = now.timeIntervalSince(since)
                if elapsed >= 45 {
                    // 90 秒还没自愈：先扩展内重启一次，重启不了才 cancel
                    // 释放网络（On-Demand 会在有流量时重新拉起）。
                    if restartCoreInPlace(why: "数据面全死约 90 秒") { return }
                    reading = false
                    cancelTunnelWithError(problem(
                        "隧道数据面已死（约 90 秒无会话），已断开释放网络"))
                    return
                }
                interval = min(10, max(1, 45 - elapsed))
            } else {
                interval = min(nextIdleInterval(), 15)
            }
        } else {
            if health == true {
                sawHealthy = true
                unhealthySince = nil
            }
            let signal = trafficSignal(statusBody: statusBody)
            // 假活跃：path 显示 active、会话还在，但只有上行没有下行
            // （NAT/服务端会话已死，包发出无回）。先由核心逐条接力替换死通道(其余通道不断),75 秒仍零下行才整核重启兜底，
            // 不用用户断开重连。纯空闲（无上行无连接）不判。
            if sawHealthy, (signal.up >= 4096 || signal.connections > 0),
               signal.down == 0, signal.pathRecv == 0 {
                if rxStallSince == nil { rxStallSince = now }
                if let since = rxStallSince, now.timeIntervalSince(since) >= 75 {
                    rxStallSince = nil
                    if restartCoreInPlace(why: "假活跃零下行75秒(单通道接力已失败,整核兜底)（up=\(signal.up) conns=\(signal.connections)）") { return }
                }
                scheduleNextInspect(after: 5)
                return
            }
            rxStallSince = nil
            if signal.delta >= 4096 || signal.connections > 0 {
                idleStreak = 0
                interval = 30
            } else {
                interval = nextIdleInterval()
            }
        }
        // 刚执行过指令/刚醒来/路径刚变：5 秒后再确认一次（actual 落地、
        // 新路径上会话重建），别让确认等退避档。
        if hadCommand {
            interval = min(interval, 5)
        }
        scheduleNextInspect(after: interval)
    }

    /// 扩展内重启 tsubasa 核心：原配置 + 原 utun fd（Go 侧 Close 不关
    /// 系统 fd，见 utun.go），适配器/路由/DNS 不动，用户无感、不进 App。
    /// 节流：两次间隔 ≥20 秒、10 分钟内至多 3 次，超了返回 false 让
    /// 调用方 cancel，交给 On-Demand 按流量拉起，避免死节点无限重启耗电。
    /// 只在 patrolQueue 上调用（inspect 内）。
    @discardableResult
    private func restartCoreInPlace(why: String, force: Bool = false) -> Bool {
        guard mode == "tsubasa", !stopping, !restartingCore,
              !lastTsubasaConfig.isEmpty, lastUtunFD >= 0 else { return false }
        let now = Date()
        restartTimes = restartTimes.filter { now.timeIntervalSince($0) < 600 }
        if !force, let last = restartTimes.last, now.timeIntervalSince(last) < 20 { return false }
        guard restartTimes.count < 3 else {
            tsx_trace(tracePath, "self-heal: 10 分钟内已重启 3 次，放弃，交 On-Demand")
            return false
        }
        restartTimes.append(now)
        restartingCore = true
        let config = lastTsubasaConfig
        let fd = lastUtunFD
        let state = stateDirectory()
        note("扩展自愈重启核心：\(why)")
        tsx_trace(tracePath, "self-heal restart core: \(why)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            TsuxrayStopTsubasa()
            Thread.sleep(forTimeInterval: 0.5)
            var startError: NSError?
            _ = TsuxrayStartTsubasaFD(config, state, Int(fd), &startError)
            self?.patrolQueue.async { [weak self] in
                guard let self else { return }
                self.restartingCore = false
                guard !self.stopping else { return }
                if let startError {
                    tsx_trace(self.tracePath, "self-heal failed: \(startError.localizedDescription)")
                    self.reading = false
                    self.cancelTunnelWithError(self.problem(
                        "核心自愈重启失败：\(startError.localizedDescription)"))
                    return
                }
                self.sawHealthy = false
                self.unhealthySince = nil
                self.lastBytesTotal = nil
                self.lastUpTotal = nil; self.lastDownTotal = nil; self.lastPathRecvTotal = nil; self.rxStallSince = nil
                self.reading = true
                tsx_trace(self.tracePath, "self-heal core restarted")
                self.inspect(reason: "self-heal", resetBackoff: true)
            }
        }
        // 重启期间排一次巡检兜底（重启完成回调也会立刻 inspect）
        scheduleNextInspect(after: 10)
        return true
    }

    /// 核心起来后挂上巡检与全部事件源。核心自己停了，VPN 跟着停并给出原因
    /// （判定在 inspect 里）。
    private func watchCore() {
        // 路径变化（Wi-Fi↔蜂窝、IP 变化）：核心的 UDP socket/NAT 绑定在旧
        // 路径上，长后台后最常见。变化时立刻巡检，死判定给一次宽限
        // （从变化点重算，给核心在新路径上重建会话的时间），但宽限
        // 90 秒内只给一次，路径来回抖不能把死判定无限推迟。
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, self.reading, !self.stopping else { return }
            // 签名带网关与接口类型：同名接口 IP/网关变了（Wi-Fi 重连、
            // 蜂窝切小区）也要触发，旧签名只看接口名会漏掉这类切换。
            let signature = "\(path.status)|"
                + path.availableInterfaces.map { "\($0.name)/\($0.type)" }.joined(separator: ",")
                + "|" + path.gateways.map { "\($0)" }.joined(separator: ",")
                + "|expensive=\(path.isExpensive)"
            guard signature != self.lastPathSignature else { return }
            let first = self.lastPathSignature.isEmpty
            self.lastPathSignature = signature
            if first { return }
            self.note("网络路径变化：\(signature)")
            self.patrolQueue.async { [weak self] in
                guard let self, self.reading, !self.stopping else { return }
                // 不再给死判定宽限推迟（旧逻辑把 unhealthySince 重置，
                // 解锁后要再等 45 秒才自愈，就是偶发没网的来源）；
                // 路径变了直接路由刷新重启核心 socket。
                self.needsRouteRefresh = true
                self.inspect(reason: "path", resetBackoff: true)
            }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
        watchCommandDirectory()
        // App 写完切换指令会发 Darwin 通知，收到立刻巡检执行，不用等
        // 下一个巡检间隔（退避到 60 秒时切换也不能等 60 秒）。
        tsubasaTunnelProvider = self
        if !commandNotificationHooked {
            commandNotificationHooked = true
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                nil,
                { _, _, _, _, _ in
                    tsubasaTunnelProvider?.requestInspect("command", resetBackoff: true)
                },
                CommandStore.didWriteNotification as CFString, nil, .deliverImmediately)
        }
        // 立刻巡检一次：核心刚起来，快照和健康判定都别等第一个间隔。
        requestInspect("start", resetBackoff: true)
    }

    /// 监听共享目录：指令文件是原子写（临时文件 + rename），监听文件本身
    /// 会在 rename 后失效，所以监听目录。快照也写在这个目录里，目录事件
    /// 大半是自己写快照触发的——只在指令 id 真变了时才唤醒巡检。
    /// Darwin 通知是主路径，这里是通知丢失时的保险。
    private func watchCommandDirectory() {
        if commandDirSource != nil { return }   // 跨 stop/start 复用，见 stopTunnel
        guard let dir = SharedDirectory.url else { return }
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename],
            queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self, self.reading, !self.stopping else { return }
            guard let command = CommandStore.read() else { return }
            self.commandLock.lock()
            let isNew = command.id != self.lastCommandID
            self.commandLock.unlock()
            guard isNew else { return }
            self.requestInspect("command-file", resetBackoff: true)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        commandDirSource = source
    }

    // MARK: - 小事

    private func stateDirectory() -> String {
        guard
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first
        else { return "" }
        let dir = base.appendingPathComponent("yamabiko", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    /// trace 文件的最后几行（30 秒兜底时报出卡在哪）
    private func traceTail() -> String {
        guard let path = tracePath,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return "无" }
        let lines = text.split(separator: "\n").map(String.init)
        return lines.suffix(3).joined(separator: " | ")
    }

    /// 阶段心跳：把"走到哪一步、这一步已多久"写进快照。
    /// 扩展在启动途中被系统杀掉时，这是它留下的最后一句。
    private func setPhase(_ name: String) {
        phase = name
        phaseAt = Date()
        beat()
    }

    /// 足迹超过 16MB 才把 Go 已释放但还攥着的页还给系统：扩展按
    /// 足迹（phys_footprint）被 jetsam 杀，光设 GOMEMLIMIT 不够；
    /// 但足迹不高时无条件 GC+FreeOSMemory 只是白耗电。返回是否真释放了。
    @discardableResult
    private func releaseMemoryIfFootprintHigh() -> Bool {
        guard mode == "tsubasa", tsx_footprint() > 16 * 1024 * 1024 else { return false }
        TsuxrayReleaseMemory()
        return true
    }

    private var beatCount = 0

    private func beat() {
        let seconds = Int(Date().timeIntervalSince(phaseAt))
        beatCount += 1
        // 启动期心跳里同样只在足迹 >16MB 时释放，不再无条件定期释放。
        if beatCount % 15 == 0 { releaseMemoryIfFootprintHigh() }
        // 启动阶段（watchdog 的 30 秒窗口内）每秒留一行，方便排查卡在哪一步；
        // 稳定后降为每 15 秒一行：整夜挂着 VPN 时不再每秒写盘、每秒跨 cgo 拉日志。
        guard !startSettled || beatCount % 15 == 0 else { return }
        // 心跳只进 trace（一行追加，很轻）：「阶段 + 可用内存 + 真实足迹」，
        // 进程被系统按内存上限杀掉时，这是最后留下的证据。
        tsx_trace(tracePath, "beat「\(phase)」\(seconds)s 可用\(tsx_available_memory() / 1048576)MB 足迹\(tsx_footprint() / 1048576)MB")
        if mode == "tsubasa", !startSettled {
            let fresh = TsuxrayTsubasaLogs()
            if !fresh.isEmpty {
                coreLog += fresh
                if coreLog.count > 3000 { coreLog = String(coreLog.suffix(3000)) }
            }
        }
        // 这里以前每秒还写一次 Mirror 快照。那有多重害处：
        //  1) 每秒一次 .atomic 写（临时文件 + rename）：扩展就这么点内存额度，
        //     持续写盘和分配是「过一会儿就被系统杀掉」的来源；
        //  2) 它写的 running=false、statusBody="" 会把 mirror() 写的真快照盖掉，
        //     App 每 2 秒读一次，有一半概率读到「核心没在跑」，流量就时有时无。
        // 快照交给巡检的 mirror() 写（它带真的 running/statusBody，内容没变时哈希把关不落盘）。
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.beat() }
        timer.resume()
        heartbeat = timer
    }

    @discardableResult
    private func note(_ text: String?, read: Bool = false) -> String {
        diagnosticsLock.lock()
        defer { diagnosticsLock.unlock() }
        if let text { diagnostics.append(text) }
        if diagnostics.count > 200 { diagnostics.removeFirst(diagnostics.count - 200) }
        if read { return diagnostics.joined(separator: "\n") }
        return ""
    }

    private func problem(_ text: String) -> NSError {
        startSettled = true
        // 先停心跳：不然 1 秒后心跳会把这里的错误文本盖掉，App 只看到「阶段…」
        heartbeat?.cancel()
        heartbeat = nil
        log.error("\(text, privacy: .public)")
        note(text)
        // 失败原因写进快照：App 在连接掉回 disconnected 后读它来显示红字
        MirrorStore.write(Mirror(
            mode: mode, time: Date(), running: false, coreError: text, statusBody: "",
            logs: note(nil, read: true), messages: 0, reads: 0, writes: 0, reply: nil), force: true)
        return NSError(domain: "tsuxray", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
}

/// 核心说适配器该有什么（yamabiko.TunnelSettings）
private struct Wanted: Decodable {
    let address: String
    let prefix: Int
    let mtu: Int
    let dns: [String]
    let outside: [String]
    let ipv6: Bool
    // 300.04 起：隧道内承载 IPv6 时适配器自己的 IPv6 地址
    let address6: String?
    let prefix6: Int?

    init?(json: String) {
        guard let data = json.data(using: .utf8),
              let wanted = try? JSONDecoder().decode(Wanted.self, from: data)
        else { return nil }
        self = wanted
    }
}
