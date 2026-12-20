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
