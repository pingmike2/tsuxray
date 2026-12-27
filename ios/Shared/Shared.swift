import Foundation

/// 扩展与 App 之间不变的东西：VPN 配置里放什么键、问什么、答什么。
enum Shared {
    /// providerConfiguration 的键
    static let modeKey = "mode"            // tsubasa / xray
    static let configKey = "config"        // yamabiko 的 TOML
    static let keysKey = "keys"            // App 派生好的密码密钥
    static let xrayKey = "xrayJSON"        // Xray 的 JSON 配置
    static let socksPortKey = "socksPort"  // Xray SOCKS 入站端口
    static let assetsKey = "assets"        // geoip.dat / geosite.dat 所在目录
    // 本次连接生成配置时的节点名映射（节点 id 字符串 → 核心里的名字）与分组 lane。
    // App 被杀/重启后靠它恢复「实际节点」对照；现场按当前选中节点重算名字，
    // 重名节点的 #2 后缀顺序会和运行中的核心对不上，切换就会切错/切不动。
    static let coreNamesKey = "coreNames"          // [String: String]
    static let laneTagsKey = "laneTags"            // [String: String] 分组名 → lane
    static let fingerprintsKey = "fingerprints"    // [String: String] 节点 id → 指纹

    /// 系统给扩展的内存上限约 50 MB，Go 运行时压在这里面。
    static let memoryLimitMB = 18

    static let tunnelBundleID = "cc.bgb.tsuxray.tunnel"
}

/// 问扩展要日志
struct TunnelRequest: Codable {
    var op: String                 // logs
    var method: String = "GET"     // 控制面（tsubasa）：GET /status 等
    var target: String = ""
    var body: String = ""
}

/// 扩展对控制面的回答
struct TunnelAnswer: Codable {
    var status: Int
    var body: String
}

/// 扩展写的状态快照（App Group 里的文件）。巡检是自适应的（见
/// PacketTunnelProvider.watchCore），快照只在内容变了、或距上次写满
/// 40 秒心跳时才落盘，不再每巡检一次就原子写一次。
/// sendProviderMessage 在无签名/自签安装的包上不一定会送达，所以扩展把自己的情况
/// 也落成文件：消息通道没回应时 App 直接读这个文件。
struct Mirror: Codable {
    var mode: String
    var time: Date
    var running: Bool
    var coreError: String
    var statusBody: String   // tsubasa 的 /status 原文
    var logs: String
    var messages: Int        // 扩展一共收到过几条 App 消息
    var reads: Int           // 一共从适配器读到几个包
    var writes: Int          // 一共往适配器写了几个包
    var reply: CommandReply? // 最近一条指令的回执（加成员要加在最后：调用处按声明顺序传参）
}

/// App 与隧道扩展共用的容器目录。
///
/// 我们本来用的是 `group.cc.bgb.tsuxray`，但自签证书的描述文件里往往**没有**这个组
/// （签名商只给几个自己的「槽位组」）。那时 `containerURL(forSecurityApplicationGroupIdentifier:)`
/// 直接返回 nil —— 于是 App 和扩展谁也读不到谁写的快照/指令，界面上的流量、速率、
/// 延迟、日志全是空的，而隧道本身照样通。
///
/// 所以这里不再写死组名：先试我们自己的，再读**当前进程实际被授予的**
/// `com.apple.security.application-groups`（描述文件里到底给了哪些组），
/// 逐个试哪个能拿到容器，把可用的那个缓存下来。
enum SharedDirectory {
    /// 我们自己声明的组，优先用它（TrollStore / 正常签名时它是在的）
    static let preferred = "group.cc.bgb.tsuxray"

    private static let lock = NSLock()
    private static var cached: URL?
    private static var probed = false

    /// 当前进程被授予的 application-groups（读不到就返回空）。
    /// 读的是 Security 的私有 API，头文件不在 SDK 里，所以绕道 Shared.h 的 C 桥
    /// （见 Shared/entitlements.c）。
    private static func entitledGroups() -> [String] {
        guard let raw = tsx_entitled_groups() else { return [] }
        defer { tsx_free_groups(raw) }
        var out: [String] = []
        var i = 0
        while let name = raw[i] {
            out.append(String(cString: name))
            i += 1
        }
        return out
    }

    /// 可用候选组：自己声明的 + 实际被授权的（去重，preferred 在最前）
    private static func candidates() -> [String] {
        var list = [preferred]
        for g in entitledGroups() where !list.contains(g) { list.append(g) }
        return list
    }

    /// 能用的容器目录；一个都没有就 nil（这时只能走消息通道）
    static var url: URL? {
        lock.lock(); defer { lock.unlock() }
        if probed { return cached }
        probed = true
        for group in candidates() {
            if let dir = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: group) {
                cached = dir
                return dir
            }
        }
        return nil
    }

    /// 每个候选组一行，给设置页的「共享目录」诊断块用：自签证书的
    /// 描述文件里往往只有证书卖家自己的槽位组，得让人一眼看出实际走的是哪个组、
    /// 那个容器里有没有我们的文件。
    static var groupReport: [GroupRow] {
        let chosen = url
        let fm = FileManager.default
        return candidates().map { group in
            guard let dir = fm.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                return GroupRow(group: group, ok: false, current: false, container: "", files: "")
            }
            var present: [String] = []
            for name in ["tunnel-mirror.json", "tunnel-command.json"] where
                fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
                present.append(name)
            }
            return GroupRow(group: group, ok: true, current: dir == chosen,
                            container: dir.path, files: present.joined(separator: ", "))
        }
    }

    /// 共享目录诊断的一行（结构体而不是字典：SwiftUI 里取值不用 as? 转型）
    struct GroupRow: Identifiable {
        var group: String
        var ok: Bool
        var current: Bool
        var container: String
        var files: String
        var id: String { group }
    }

    /// 这次探测过哪些组、结果如何 —— 出问题时给用户看，省得又靠猜
    static var diagnosis: String {
        let groups = candidates()
        if let dir = url {
            return "共享目录：\(dir.lastPathComponent)（候选 \(groups.joined(separator: ", "))）"
        }
        return "没有可用的 App Group（候选：\(groups.isEmpty ? "无" : groups.joined(separator: ", "))）"
    }

    /// 让上面几个函数能写进文件（写失败不要静默）
    @discardableResult
    static func write(_ data: Data, to name: String) -> Bool {
        guard let dir = url else { return false }
        return (try? data.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil
    }

    static func read(_ name: String) -> Data? {
        guard let dir = url else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent(name))
    }

    /// 文件保护用 completeUntilFirstUserAuthentication，不能用 complete：
    /// complete 在锁屏期间连扩展自己都读/写不了——快照停在锁屏前那一刻、
    /// 切换指令扩展读不到，App 回来就把旧快照当活状态（实际节点还是上一个、
    /// 显示已连接其实早死了）。untilFirstUserAuthentication 开机解锁一次后
    /// 锁屏也能读写，扩展后台巡检/执行指令不受影响。
    static func protect(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path)
    }

    static func path(_ name: String) -> String? {
        url?.appendingPathComponent(name).path
    }
}

enum MirrorStore {
    static let groupID = SharedDirectory.preferred

    static var fileURL: URL? {
        SharedDirectory.url?.appendingPathComponent("tunnel-mirror.json")
    }

    // 上次落盘内容的内容哈希（不含 time）与时刻。只在扩展进程里有意义：
    // App 那边只读/清，不写。进程复用时靠 clear() 与「文件不存在必写」兜底。
    private static let writeLock = NSLock()
    private static var lastHash: UInt64?
    private static var lastWriteAt: Date?

    /// 内容哈希：FNV-1a，字段逐个喂。time 不算——只变时间不算变，
    /// 否则「只在变化时写」永远不成立。statusBody/logs 全文都算：
    /// 流量计数、RTT、回执、日志任何一处变了都值得让 App 看到；
    /// 真空闲时它们不变，写盘就只剩 40 秒一次心跳。
    private static func contentHash(_ m: Mirror) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        func feed(_ text: String) {
            for byte in text.utf8 { h = (h ^ UInt64(byte)) &* 1099511628211 }
            h = (h ^ 0xff) &* 1099511628211   // 字段分隔，防拼接歧义
        }
        feed(m.mode)
        feed(m.running ? "1" : "0")
        feed(m.coreError)
        feed(m.statusBody)
        feed(m.logs)
        // messages/reads/writes 是易变计数，不算内容变化：App 每问一次
        // 消息计数就变，算进去的话前台轮询期间快照照样每次巡检都写。
        if let reply = m.reply {
            feed(reply.id); feed(reply.ok ? "1" : "0"); feed(reply.text); feed(reply.body ?? "")
        }
        return h
    }

    /// 写快照。force=false（巡检路径）：内容没变且距上次写 <40 秒就跳过
    /// ——空闲巡检退避到 60 秒时，靠 40 秒心跳保证 App 读到的快照年龄
    /// 永远 <~70 秒（巡检间隔 60 + leeway），App 的过期阈值按这个定（80 秒）。
    /// force=true（启动/停止/报错）：无条件写，这些时刻 App 必须立刻看到。
    /// 返回是否真写了。
    @discardableResult
    static func write(_ mirror: Mirror, force: Bool = false) -> Bool {
        guard let url = fileURL else { return false }
        writeLock.lock(); defer { writeLock.unlock() }
        let hash = contentHash(mirror)
        if !force, hash == lastHash,
           FileManager.default.fileExists(atPath: url.path),
           let at = lastWriteAt, mirror.time.timeIntervalSince(at) < 40 {
            return false
        }
        guard let data = try? JSONEncoder().encode(mirror) else { return false }
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        SharedDirectory.protect(url)
        lastHash = hash
        lastWriteAt = mirror.time
        return true
    }

    static func read() -> Mirror? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Mirror.self, from: data)
    }

    /// 断开/新连接前清掉：旧快照留着会被当成新会话的活状态读（running=true、
    /// actual=上一个节点），这正是「切了节点实际还是上一个」的来源之一。
    static func clear() {
        writeLock.lock()
        lastHash = nil
        lastWriteAt = nil
        writeLock.unlock()
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// App 交给扩展的指令（写进 App Group，扩展巡检时读）。
/// sendProviderMessage 在无签名包上不送达，所以换节点这类"要扩展做事"的请求走文件。
/// op: switch（换当前节点）/ lane（换某个分组用的节点）
struct Command: Codable {
    var id: String          // UUID，每条指令唯一，扩展据此去重
    var op: String
    var exit: String        // 目标节点在核心里的名字
    var lane: String?       // op == lane 时：分组对应的 lane 名
    var method: String? = nil     // op == control 时：GET/POST
    var target: String? = nil     // op == control 时：/names 等
    var body: String? = nil       // op == control 时
}

enum CommandStore {
    static var fileURL: URL? {
        SharedDirectory.url?.appendingPathComponent("tunnel-command.json")
    }

    /// Darwin 通知名：App 写完指令立刻通知扩展，不用等它 2 秒一次的轮询
    /// （那是切换节点「不流畅」的来源）。
    static let didWriteNotification = "cc.bgb.tsuxray.command"

    static func write(_ command: Command) -> Bool {
        guard let url = fileURL, let data = try? JSONEncoder().encode(command) else { return false }
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        SharedDirectory.protect(url)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(didWriteNotification as CFString), nil, nil, true)
        return true
    }

    static func read() -> Command? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Command.self, from: data)
    }

    /// 指令文件必须在断开和每次新连接前清掉：扩展的去重 id 只记在进程内存里，
    /// 新进程 lastCommandID 是空的，残留的旧指令会在新隧道起来后被当新指令
    /// 重放——用户选了新节点，核心却被旧指令切回上一个节点。
    static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// 扩展对指令的回执
struct CommandReply: Codable {
    var id: String
    var ok: Bool
    var text: String
    var status: Int? = nil        // op == control 回执
    var body: String? = nil
}
