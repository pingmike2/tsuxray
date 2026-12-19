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
