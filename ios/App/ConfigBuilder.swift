import Foundation

/// 把 App 里的节点与设置变成两个核心各自吃的东西。
enum ConfigBuilder {

    // MARK: - tsubasa / yamabiko

    static func tomlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func sniServerName(_ server: String) -> String {
        let host = server.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host.contains(where: { $0.isLetter }) ? host : ""
    }

    /// yamabiko 官方（AFK-in-RL）适配器模式配置。Android 版的 [android] 段、
    /// control/control-token 是 fork 的私有键，上游 configvalidate 会拒绝，
    /// 这里改写上游认得的 [route] 形式；应用侧不再开控制端口。
    static func yamabikoConfig(node: Node, settings: Settings, rules: [ManualRule]) -> String {
        var out = "exits = [\"exit=\(tomlEscape(node.endpoint))\"]\n"
        out += "password = \"\(tomlEscape(node.password))\"\n"
        out += "tun-addr = \"10.9.0.2/24\"\n"
        out += "tun-mtu = 1380\n"
        // 适配器模式下核心只认 udp / tcp（auto 是桌面自有适配器的档）
        out += "transport = \"\(node.transport == "tcp" ? "tcp" : "udp")\"\n"
        out += "paths = \(max(1, min(16, node.paths)))\n"
        out += "tcp-insecure = true\n"
        let sni = sniServerName(node.server)
        if !sni.isEmpty { out += "tcp-sni = \"\(tomlEscape(sni))\"\n" }

        out += "\n[fec]\nenabled = \(node.fec)\ntarget = \(settings.fecTarget)\n"
        out += "\n[obfs]\nenabled = \(node.obfs)\n"
        if node.obfs { out += "prefix = \"tls\"\n" }
        out += "\n[cc]\nenabled = \(node.cc)\ncompete = false\n"
        out += "\n[streams]\ntcp = \(node.streams)\n"

        out += "\n[route]\n"
        out += "ipv6 = \"\(settings.ipv6Mode == 2 ? "direct" : "block")\"\n"
        out += "china-direct = \(settings.ruleMode == 1 ? "false" : "true")\n"
        // yamabiko 只认 domain/suffix/keyword/cidr，适配器模式下 cidr 只能 direct
        let goLines = rules.compactMap { $0.yamabikoLine }
        if !goLines.isEmpty {
            let lines = goLines.map { "\"\(tomlEscape($0))\"" }.joined(separator: ", ")
            out += "rules = [\(lines)]\n"
        }
        // 全局直连（ruleMode == 2）在 App 侧就不连 VPN，不走到这里。
        return out
    }

    // MARK: - Xray

    static func streamSettings(_ node: Node) -> [String: Any] {
        var stream: [String: Any] = ["network": node.network.isEmpty ? "tcp" : node.network]
        let security = node.security.lowercased()
        if security == "reality" {
            var reality: [String: Any] = [
                "publicKey": node.publicKey,
                "shortId": node.shortId,
                "spiderX": "/",
            ]
            if !node.fingerprint.isEmpty { reality["fingerprint"] = node.fingerprint }
            if !node.sni.isEmpty { reality["serverName"] = node.sni }
            stream["security"] = "reality"
            stream["realitySettings"] = reality
        } else if security == "tls" {
            var tls: [String: Any] = [:]
            if !node.sni.isEmpty { tls["serverName"] = node.sni }
            if !node.fingerprint.isEmpty { tls["fingerprint"] = node.fingerprint }
            stream["security"] = "tls"
            stream["tlsSettings"] = tls
        } else {
            stream["security"] = "none"
        }
        switch node.network {
        case "ws":
            var ws: [String: Any] = ["path": node.path.isEmpty ? "/" : node.path]
            if !node.host.isEmpty { ws["headers"] = ["Host": node.host] }
            stream["wsSettings"] = ws
        case "grpc":
            stream["grpcSettings"] = ["serviceName": node.path]
        case "http":
            if !node.host.isEmpty || !node.path.isEmpty {
                stream["httpSettings"] = ["path": node.path, "host": [node.host]]
            }
        default:
            break
        }
        return stream
    }

    static func outbound(_ node: Node) -> [String: Any] {
        var out: [String: Any] = ["tag": "proxy"]
        let address = node.address
        switch node.type {
        case "vless":
            var user: [String: Any] = ["id": node.uuid, "encryption": "none"]
            if !node.flow.isEmpty { user["flow"] = node.flow }
            out["protocol"] = "vless"
            out["settings"] = ["vnext": [[
                "address": address, "port": node.port, "users": [user],
            ]]]
        case "vmess":
            out["protocol"] = "vmess"
            out["settings"] = ["vnext": [[
                "address": address, "port": node.port,
                "users": [[
                    "id": node.uuid, "alterId": node.alterId,
                    "security": node.method.isEmpty ? "auto" : node.method,
                ]],
            ]]]
        case "trojan":
            out["protocol"] = "trojan"
            out["settings"] = ["servers": [[
                "address": address, "port": node.port, "password": node.password,
            ]]]
        case "ss":
            out["protocol"] = "shadowsocks"
            out["settings"] = ["servers": [[
                "address": address, "port": node.port,
                "method": node.method, "password": node.password,
            ]]]
        case "socks":
            var server: [String: Any] = ["address": address, "port": node.port]
            if !node.username.isEmpty || !node.password.isEmpty {
                server["users"] = [["user": node.username, "pass": node.password]]
            }
            out["protocol"] = "socks"
            out["settings"] = ["servers": [server]]
        default:
            out["protocol"] = "freedom"
            out["settings"] = [String: Any]()
            return out
        }
        out["streamSettings"] = streamSettings(node)
        return out
    }

    static func dnsServer(_ address: String, domains: [String]?, expect: [String]?,
                          tag: String, skipFallback: Bool) -> [String: Any] {
        var out: [String: Any] = ["address": address, "timeoutMs": 1500,
                                  "skipFallback": skipFallback, "tag": tag]
        if !address.contains("://") { out["port"] = 53 }
        if let domains { out["domains"] = domains }
        if let expect { out["expectIPs"] = expect }
        return out
    }

    /// Clash 规则的顺序就是匹配顺序（先命中先用）；IPv6 禁止规则放在最前。
    /// 有 MATCH 时它就是兜底，不再追加模式默认规则。
    static func routingRules(_ settings: Settings, rules: [ManualRule]) -> [[String: Any]] {
        var out: [[String: Any]] = [
            ["type": "field", "port": "53", "outboundTag": "dns-out"],
        ]
        if settings.ipv6Mode != 2 {
            out.append(["type": "field", "ip": ["::/0"], "outboundTag": "block"])
        }
        var hasMatch = false
        for rule in rules {
            var entry: [String: Any] = ["type": "field", "outboundTag": rule.action]
            switch rule.kind {
            case .domain, .suffix, .keyword, .geosite:
                if let matcher = rule.xrayDomain { entry["domain"] = [matcher] }
            case .geoip:
                entry["ip"] = ["geoip:\(rule.value)"]
            case .cidr:
                entry["ip"] = [rule.value]
            case .match:
                entry["network"] = "tcp,udp"
                hasMatch = true
            case .ruleSet:
                continue   // 已经在 RuleExpander 里展开，没展开的说明缺内容，跳过
            }
            out.append(entry)
        }
        if hasMatch { return out }
        if settings.ruleMode == 0 {
            out.append(["type": "field", "domain": ["geosite:cn"], "outboundTag": "direct"])
            out.append(["type": "field", "ip": ["geoip:cn"], "outboundTag": "direct"])
        }
        if settings.ruleMode == 2 {
            out.append(["type": "field", "network": "tcp,udp", "outboundTag": "direct"])
        }
        return out
    }

    /// Xray-core 配置：SOCKS 入站只监听回环，hev-socks5-tunnel（tun2socks）
    /// 把适配器的包送进来。geoip.dat / geosite.dat 由扩展的 bundle 提供。
    static func xrayConfig(node: Node, settings: Settings, rules: [ManualRule],
                           socksPort: Int) -> String {
        let dnsDirect = settings.dnsDirect.isEmpty ? "https://223.5.5.5/dns-query" : settings.dnsDirect
        let dnsProxy = settings.dnsProxy.isEmpty ? "https://1.1.1.1/dns-query" : settings.dnsProxy

        var manualDirect: [String] = []
        var manualProxy: [String] = []
        for rule in rules where !rule.expanded {
            guard let matcher = rule.xrayDomain else { continue }
            if rule.action == "direct" { manualDirect.append(matcher) }
            else if rule.action == "proxy" { manualProxy.append(matcher) }
        }

        var servers: [[String: Any]] = []
        servers.append(dnsServer(dnsDirect, domains: ["geosite:cn"] + manualDirect,
                                 expect: ["geoip:cn"], tag: "dns-direct", skipFallback: true))
        servers.append(dnsServer(dnsProxy, domains: ["geosite:geolocation-!cn"] + manualProxy,
                                 expect: ["geoip:!cn"], tag: "dns-proxy", skipFallback: true))
        let fallback = dnsServer(dnsProxy, domains: nil, expect: nil,
                                 tag: "dns-proxy", skipFallback: false)
        servers.append(fallback)

        let levels = ["info", "warning", "error"]
        let logLevel = levels[min(2, max(0, settings.logLevel))]

        let inbound: [String: Any] = [
            "tag": "socks-in",
            "listen": "127.0.0.1",
            "port": socksPort,
            "protocol": "socks",
            "settings": ["auth": "noauth", "udp": true],
            "sniffing": [
                "enabled": true,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": true,
            ],
        ]

        let config: [String: Any] = [
            "log": ["loglevel": logLevel],
            "dns": [
                "queryStrategy": "UseIPv4",
                "serveStale": true,
                "serveExpiredTTL": 3600,
                "enableParallelQuery": true,
                "disableFallbackIfMatch": true,
                "servers": servers,
            ],
            "inbounds": [inbound],
            "outbounds": [
                outbound(node),
                ["tag": "direct", "protocol": "freedom",
                 "streamSettings": ["sockopt": ["domainStrategy": "UseIPv4"]]],
                ["tag": "dns-out", "protocol": "dns"],
                ["tag": "block", "protocol": "freedom",
                 "settings": ["finalRules": [["action": "block", "delay": 0]]]],
            ],
            "routing": [
                "domainStrategy": "IPIfNonMatch",
                "rules": routingRules(settings, rules: rules),
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }
}
