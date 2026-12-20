import Foundation
import NetworkExtension
import TsuxrayCore
import HevSocks5Tunnel
import os

/// 系统的 VPN 服务。适配器归系统所有：这个类告诉它适配器该有什么地址、
/// 路由与 DNS，把系统读到的每个包交给 Go 核心，再把核心给出的包写回去。
///
/// 两种节点两条路：
/// - tsubasa：yamabiko 的适配器模式，包直接喂给核心（TsuxrayStartTsubasa /
///   TsuxrayInputTsubasaPacket）。
/// - 普通节点：Xray-core 在本进程里跑一个只监听回环的 SOCKS 入站，适配器的包
///   交给 hev-socks5-tunnel（lwIP，C）变成 SOCKS 连接。两者共用一个 Go 运行时
///   （只有一个 framework）。
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let log = Logger(subsystem: "cc.bgb.tsuxray", category: "tunnel")
    private let adapter = Adapter()
    private var watch: DispatchSourceTimer?
    private var reading = false
    private var mode = "tsubasa"
    private var stopping = false
    private var diagnostics: [String] = []
    private let diagnosticsLock = NSLock()
    // 读包循环：用代数（generation）认旧的 readPackets 回调，醒来或丢包时重新挂上
    private let readLock = NSLock()
    private var readGeneration = 0
    private var readArmed = false
    private var lastRead = Date()
    // 给 App 看的计数（Mirror）
    private let countLock = NSLock()
    private var messageCount = 0
    private var readCount = 0
    private var lastCommandID = ""      // 已经处理过的指令，别重复执行
    private var reply: CommandReply?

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
        DispatchQueue.global(qos: .userInitiated).async {
            if self.mode == "tsubasa" {
                TsuxrayStopTsubasa()
            } else {
                hev_socks5_tunnel_quit()
                _ = TsuxrayStopXray()
            }
            completionHandler()
        }
    }

    // MARK: - 休眠与唤醒
    //
    // 锁屏后系统会把扩展挂起，挂起前挂着的 readPackets 回调会被丢掉；
    // 亮屏回来没人再挂新的读包，隧道就成了「连着但没流量」。所以醒来时
    // 换代重挂一次，平时 2 秒的巡检发现读包链断了也会补挂。

    override func sleep() async {
        note("系统要休眠")
    }

    override func wake() {
        note("系统唤醒，重新挂读包")
        if mode == "tsubasa", reading, !stopping {
            read()
        }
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
        adapter.flow = packetFlow
        let state = stateDirectory()
        let adapter = self.adapter

        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSError?
            let settings = TsuxrayStartTsubasa(config, state, adapter, &error)
            if let error {
                completionHandler(self.problem(error.localizedDescription))
                return
            }
            guard let wanted = Wanted(json: settings) else {
                TsuxrayStopTsubasa()
                completionHandler(self.problem("核心没有给出适配器该有的东西"))
                return
            }
            self.apply(wanted, outside: wanted.outside) { error in
                if let error {
                    TsuxrayStopTsubasa()
                    completionHandler(error)
                    return
                }
                self.reading = true
                self.read()
                self.watchCore()
                completionHandler(nil)
            }
        }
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
            completionHandler(nil)
        }
    }

    // MARK: - 适配器

    private func apply(_ wanted: Wanted, outside: [String], done: @escaping (Error?) -> Void) {
        let servers = wanted.outside.filter { $0.hasSuffix("/32") }
        let remote = servers.first.map { String($0.dropLast(3)) } ?? "127.0.0.1"
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remote)

        let v4 = NEIPv4Settings(addresses: [wanted.address], subnetMasks: [mask(wanted.prefix)])
        v4.includedRoutes = [NEIPv4Route.default()]
        v4.excludedRoutes = outside.compactMap(route)
        settings.ipv4Settings = v4

        if wanted.ipv6 {
            // 两种情况：核心把 IPv6 拒掉逼回 IPv4（随便给个地址即可）；
            // 或核心真承载 IPv6（route.ipv6 = tunnel，300.04 起）——那必须用核心指定的地址，
            // 否则核心给出的包源地址和适配器地址对不上，回包被系统丢掉。
            let address6 = wanted.address6.flatMap { $0.isEmpty ? nil : $0 } ?? "fd79:616d:6162::2"
            let prefix6 = wanted.prefix6 ?? 64
            let v6 = NEIPv6Settings(addresses: [address6], networkPrefixLengths: [NSNumber(value: prefix6)])
            v6.includedRoutes = [NEIPv6Route.default()]
            settings.ipv6Settings = v6
        }
        if !wanted.dns.isEmpty {
            let dns = NEDNSSettings(servers: wanted.dns)
            dns.matchDomains = [""]
            settings.dnsSettings = dns
        }
        settings.mtu = NSNumber(value: wanted.mtu)

        setTunnelNetworkSettings(settings) { error in
            if let error, outside.count > servers.count {
                self.log.error("the system did not take \(outside.count, privacy: .public) networks to keep outside: trying with the servers alone")
                self.apply(wanted, outside: servers, done: done)
                return
            }
            done(error)
        }
    }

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

    /// 适配器一直读：每个包交给 tsubasa 核心。
    /// 每次挂读都拿一个新代数，旧的 readPackets 回调（休眠前挂的）回来时认不上就丢掉，
    /// 不会两个循环同时跑。
    private func read() {
        readLock.lock()
        readGeneration += 1
        let generation = readGeneration
        readArmed = true
        lastRead = Date()
        readLock.unlock()

        packetFlow.readPackets { [weak self] packets, _ in
            guard let self else { return }
            self.readLock.lock()
            if generation != self.readGeneration {
                self.readLock.unlock()
                return
            }
            self.readArmed = false
            self.lastRead = Date()
            let live = self.reading
            self.readLock.unlock()
            guard live else { return }
            self.countLock.lock(); self.readCount += packets.count; self.countLock.unlock()
            for packet in packets {
                TsuxrayInputTsubasaPacket(packet)
            }
            self.read()
        }
    }

    /// 读包链断了（很久没拿到回调）就补挂一条
    private func rearmReadIfStale() {
        readLock.lock()
        let stale = readArmed && Date().timeIntervalSince(lastRead) > 6
        readLock.unlock()
        if stale {
            note("读包链超过 6 秒没动静，重新挂上")
            read()
        }
    }

    /// 把扩展此刻的情况写进 App Group，App 的消息送不到时读它
    private func mirror() {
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
        if mode == "tsubasa" {
            let fresh = TsuxrayTsubasaLogs()
            if !fresh.isEmpty { _ = note(fresh) }
        }
        MirrorStore.write(Mirror(
            mode: mode, time: Date(), running: running, coreError: coreError,
            statusBody: statusBody,
            logs: note(nil, read: true),
            messages: counts.0, reads: counts.1, writes: adapter.writtenCount, reply: reply))
    }

    /// App 写进 App Group 的指令：换当前节点 / 换某个分组用的节点。
    /// tsubasa 的 /switch 是无缝的：旧连接在旧节点上跑完，新连接走新节点，隧道不断。
    private func runCommand() {
        guard mode == "tsubasa", let command = CommandStore.read(),
              command.id != lastCommandID else { return }
        lastCommandID = command.id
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
    }

    /// 核心自己停了，VPN 跟着停，并给出原因
    private func watchCore() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.runCommand()
            self.mirror()
            guard self.reading, !self.stopping else { return }
            if self.mode == "tsubasa" {
                if TsuxrayTsubasaRunning() {
                    self.rearmReadIfStale()
                    return
                }
                let why = TsuxrayTsubasaLastError()
                self.reading = false
                self.cancelTunnelWithError(self.problem(why.isEmpty ? "隧道已结束" : why))
            } else {
                if TsuxrayXrayRunning() { return }
                self.reading = false
                hev_socks5_tunnel_quit()
                self.cancelTunnelWithError(self.problem("Xray 核心已结束"))
            }
        }
        timer.resume()
        watch = timer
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

    private func note(_ text: String?, read: Bool = false) -> String {
        diagnosticsLock.lock()
        defer { diagnosticsLock.unlock() }
        if let text { diagnostics.append(text) }
        if diagnostics.count > 200 { diagnostics.removeFirst(diagnostics.count - 200) }
        if read { return diagnostics.joined(separator: "\n") }
        return ""
    }

    private func problem(_ text: String) -> NSError {
        log.error("\(text, privacy: .public)")
        note(text)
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

/// 适配器，核心往这里写包。
/// 一次 writePackets 一个包很慢（每个包一次系统调用 + 一次分配），
/// 所以攒一批（24 个包或 48KB，最多等 2ms）一起交给系统。
private final class Adapter: NSObject, TsuxrayPacketFlowProtocol {
    weak var flow: NEPacketTunnelFlow?

    private let lock = NSLock()
    private var pending: [Data] = []
    private var protocols: [NSNumber] = []
    private var pendingBytes = 0
    private var timer: DispatchSourceTimer?
    /// 一共交给系统几个包（给 App 看的计数）
    private var written = 0
    var writtenCount: Int {
        lock.lock(); defer { lock.unlock() }
        return written
    }

    override init() {
        super.init()
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        source.schedule(deadline: .now() + .milliseconds(2), repeating: .milliseconds(2))
        source.setEventHandler { [weak self] in self?.flush() }
        source.resume()
        timer = source
    }

    deinit {
        timer?.cancel()
    }

    func writePacket(_ packet: Data?) {
        guard let packet, !packet.isEmpty else { return }
        lock.lock()
        written += 1
        pending.append(packet)
        protocols.append(NSNumber(value: (packet[packet.startIndex] >> 4) == 6 ? AF_INET6 : AF_INET))
        pendingBytes += packet.count
        let full = pending.count >= 24 || pendingBytes >= 48 * 1024
        lock.unlock()
        if full { flush() }
    }

    /// 定时器每 2ms 调一次，避免孤零零的包（比如 DNS 应答）被压着。
    private func flush() {
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty, let flow else { return }
        let packets = pending
        let families = protocols
        pending.removeAll(keepingCapacity: true)
        protocols.removeAll(keepingCapacity: true)
        pendingBytes = 0
        flow.writePackets(packets, withProtocols: families)
    }
}
