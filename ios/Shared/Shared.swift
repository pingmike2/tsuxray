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

    /// 系统给扩展的内存上限约 50 MB，Go 运行时压在这里面。
    static let memoryLimitMB = 32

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

/// 扩展每 2 秒写一次的状态快照（App Group 里的文件）。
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

enum MirrorStore {
    static let groupID = "group.cc.bgb.tsuxray"

    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)?
            .appendingPathComponent("tunnel-mirror.json")
    }

    static func write(_ mirror: Mirror) {
        guard let url = fileURL, let data = try? JSONEncoder().encode(mirror) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func read() -> Mirror? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Mirror.self, from: data)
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
}

enum CommandStore {
    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: MirrorStore.groupID)?
            .appendingPathComponent("tunnel-command.json")
    }

    /// Darwin 通知名：App 写完指令立刻通知扩展，不用等它 2 秒一次的轮询
    /// （那是切换节点「不流畅」的来源）。
    static let didWriteNotification = "cc.bgb.tsuxray.command"

    static func write(_ command: Command) -> Bool {
        guard let url = fileURL, let data = try? JSONEncoder().encode(command) else { return false }
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(didWriteNotification as CFString), nil, nil, true)
        return true
    }

    static func read() -> Command? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Command.self, from: data)
    }
}

/// 扩展对指令的回执
struct CommandReply: Codable {
    var id: String
    var ok: Bool
    var text: String
}
