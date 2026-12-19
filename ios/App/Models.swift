import Foundation

// MARK: - 节点

struct Node: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var type: String = "tsubasa"       // tsubasa / vless / vmess / trojan / ss / socks
    var server: String = ""
    var port: Int = 20000
    var password: String = ""
    var uuid: String = ""
    var alterId: Int = 0
    var method: String = "aes-128-gcm"
    var username: String = ""
    var security: String = ""          // "" / tls / reality
    var sni: String = ""
    var network: String = "tcp"        // tcp / ws / grpc
    var path: String = ""
    var host: String = ""
    var flow: String = ""
    var publicKey: String = ""
    var shortId: String = ""
    var fingerprint: String = ""
    var params: [String: String] = [:] // 未知参数原样保留
    // tsubasa 参数，每节点独立
    var fec: Bool = true
    var obfs: Bool = true
    var cc: Bool = false
    var streams: Bool = true
    var transport: String = "auto"     // auto / udp / tcp
    var paths: Int = 4

    var isTsubasa: Bool { type == "tsubasa" }
    var address: String {
        let bare = server.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare
    }
    var endpoint: String {
        address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
    }
    var title: String { name.isEmpty ? endpoint : name }
    var typeLabel: String {
        switch type {
        case "tsubasa": return "tsubasa 隧道"
        case "vless": return "VLESS"
        case "vmess": return "VMess"
        case "trojan": return "Trojan"
        case "ss": return "Shadowsocks"
        case "socks": return "SOCKS"
        default: return type
        }
    }
    /// 节点改了以后，旧连接要重建
    var fingerprintKey: String {
        [type, endpoint, password, uuid, String(alterId), method, username, security, sni,
         network, path, host, flow, publicKey, shortId, fingerprint,
         String(fec), String(obfs), String(cc), String(streams), transport, String(paths)]
            .joined(separator: "|")
    }
}

// MARK: - 设置

struct Settings: Codable {
    var ruleMode: Int = 0        // 0 国内直连 / 1 全局代理 / 2 全局直连
    var ipv6Mode: Int = 0        // 0 自动(逼回 IPv4) / 1 禁止 / 2 允许
    var manualRules: String = "" // 每行一条: suffix,域名,direct / cidr,网段,block
    var dnsDirect: String = "https://223.5.5.5/dns-query"
    var dnsProxy: String = "https://1.1.1.1/dns-query"
    var fecTarget: String = "0.0005"
    var logLevel: Int = 1        // 0 info / 1 warning / 2 error

    static let ruleModes = ["国内直连", "全局代理", "全局直连"]
    static let ipv6Modes = ["自动 (逼回 IPv4)", "禁止 (全部逼回 IPv4)", "允许"]
}

// MARK: - 手动分流规则（Clash 语法）

enum RuleKind: String {
    case domain, suffix, keyword, cidr, geoip, geosite, match
}

struct ManualRule: Hashable {
    var kind: RuleKind
    var value: String
    var action: String     // direct / proxy / block
    var noResolve: Bool = false

    /// yamabiko 的 [route] rules 行。它的适配器模式（iOS）里：
    /// 地址规则只能 direct（proxy/block 的 cidr 会直接启动失败），
    /// 域名规则三档都行；GEOIP / GEOSITE / MATCH 它不认识。
    var yamabikoLine: String? {
        switch kind {
        case .domain: return "domain,\(value),\(action)"
        case .suffix: return "suffix,\(value),\(action)"
        case .keyword: return "keyword,\(value),\(action)"
        case .cidr: return action == "direct" ? "cidr,\(value),direct" : nil
        default: return nil
        }
    }

    /// Xray 的 domain 匹配串（domain/full/keyword/geosite）
    var xrayDomain: String? {
        switch kind {
        case .domain: return "full:\(value)"
        case .suffix: return "domain:\(value)"
        case .keyword: return "keyword:\(value)"
        case .geosite: return "geosite:\(value)"
        default: return nil
        }
    }

    var label: String {
        switch kind {
        case .domain: return "DOMAIN,\(value) → \(action)"
        case .suffix: return "DOMAIN-SUFFIX,\(value) → \(action)"
        case .keyword: return "DOMAIN-KEYWORD,\(value) → \(action)"
        case .cidr: return "IP-CIDR,\(value) → \(action)"
        case .geoip: return "GEOIP,\(value) → \(action)"
        case .geosite: return "GEOSITE,\(value) → \(action)"
        case .match: return "MATCH → \(action)"
        }
    }
}

enum RuleParser {
    static func action(_ text: String) -> String? {
        switch text.uppercased() {
        case "DIRECT", "直连": return "direct"
        case "PROXY", "代理": return "proxy"
        case "BLOCK", "REJECT", "拦截", "拒绝": return "block"
        default: return nil
        }
    }

    static func isIPValue(_ value: String) -> Bool {
        let v = value.contains("/") ? String(value.split(separator: "/")[0]) : value
        var addr = in_addr()
        if inet_pton(AF_INET, v, &addr) == 1 { return true }
        var addr6 = in6_addr()
        return inet_pton(AF_INET6, v, &addr6) == 1
    }

    private static func fail(_ number: Int, _ line: String, _ why: String = "格式不对") -> NSError {
        NSError(domain: "TsuXray", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "第 \(number) 行\(why): \(line)",
        ])
    }

    /// Clash 规则（DOMAIN / DOMAIN-SUFFIX / DOMAIN-KEYWORD / IP-CIDR / IP-CIDR6 /
    /// GEOIP / GEOSITE / MATCH，动作 DIRECT / PROXY / REJECT，可带 no-resolve），
    /// 也认旧写法 suffix,域名,direct、cidr,网段,block、direct 域名。
    static func parse(_ text: String) throws -> [ManualRule] {
        var out: [ManualRule] = []
        var seen = Set<String>()
        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
            let rule = try parseLine(line, number: index + 1)
            let key = "\(rule.kind.rawValue),\(rule.value),\(rule.action)"
            if seen.insert(key).inserted { out.append(rule) }
        }
        return out
    }

    private static func parseLine(_ line: String, number: Int) throws -> ManualRule {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        let head = parts.first?.uppercased() ?? ""

        switch head {
        case "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD":
            guard parts.count >= 3, let act = action(parts[2]), !parts[1].isEmpty else {
                throw fail(number, line)
            }
            let kind: RuleKind = head == "DOMAIN" ? .domain : (head == "DOMAIN-SUFFIX" ? .suffix : .keyword)
            return ManualRule(kind: kind, value: parts[1].lowercased(), action: act)

        case "IP-CIDR", "IP-CIDR6":
            guard parts.count >= 3, let act = action(parts[2]) else { throw fail(number, line) }
            var value = parts[1]
            guard isIPValue(value) else { throw fail(number, line, "的地址不对") }
            if !value.contains("/") { value += value.contains(":") ? "/128" : "/32" }
            let noResolve = parts.count > 3 && parts[3].uppercased().contains("NO-RESOLVE")
            return ManualRule(kind: .cidr, value: value, action: act, noResolve: noResolve)

        case "GEOIP":
            guard parts.count >= 3, let act = action(parts[2]), !parts[1].isEmpty else {
                throw fail(number, line)
            }
            return ManualRule(kind: .geoip, value: parts[1].lowercased(), action: act)

        case "GEOSITE":
            guard parts.count >= 3, let act = action(parts[2]), !parts[1].isEmpty else {
                throw fail(number, line)
            }
            return ManualRule(kind: .geosite, value: parts[1].lowercased(), action: act)

        case "MATCH":
            guard parts.count >= 2, let act = action(parts[1]) else { throw fail(number, line) }
            return ManualRule(kind: .match, value: "", action: act)

        case "RULE-SET", "PROCESS-NAME", "PROCESS-PATH", "SRC-IP-CIDR", "SRC-PORT", "DST-PORT",
             "AND", "OR", "NOT", "SUB-RULE", "IP-ASN", "SRC-GEOIP", "DST-GEOIP":
            throw fail(number, line, "的规则项 \(head) 还没支持")

        default:
            break
        }

        // 旧写法：kind,value,action / action value / value action
        var actionText: String?
        var value: String?
        if line.contains(",") {
            if parts.count == 3 {
                let kind = parts[0].lowercased()
                if ["suffix", "domain", "full", "domain-suffix", "keyword", "domain-keyword",
                    "cidr", "ip", "ip-cidr"].contains(kind) {
                    value = parts[1]
                    actionText = action(parts[2])
                } else if let a = action(parts[0]) {
                    actionText = a
                    value = parts[1]
                }
            } else if parts.count == 2 {
                actionText = action(parts[0]) ?? action(parts[1])
                value = action(parts[0]) != nil ? parts[1] : parts[0]
            }
        } else {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if words.count == 2 {
                actionText = action(words[0]) ?? action(words[1])
                value = action(words[0]) != nil ? words[1] : words[0]
            }
        }
        guard let actionText, let value, !value.isEmpty else { throw fail(number, line) }
        if isIPValue(value) {
            var cidr = value
            if !cidr.contains("/") { cidr += cidr.contains(":") ? "/128" : "/32" }
            return ManualRule(kind: .cidr, value: cidr, action: actionText)
        }
        return ManualRule(kind: .suffix, value: value.lowercased(), action: actionText)
    }
}

// MARK: - 链接

enum LinkError: LocalizedError {
    case unsupported(String)
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let s): return "不支持的链接: \(s.prefix(40))"
        case .malformed(let s): return "链接格式不对: \(s)"
        }
    }
}

enum LinkCodec {
    static func hostPort(_ text: String) throws -> (String, Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]"),
                  let port = Int(trimmed[trimmed.index(close, offsetBy: 1)...].dropFirst())
            else { throw LinkError.malformed(trimmed) }
            return (String(trimmed[trimmed.index(after: trimmed.startIndex)..<close]), port)
        }
        let parts = trimmed.split(separator: ":")
        guard parts.count == 2, let port = Int(String(parts[1])) else {
            throw LinkError.malformed(trimmed)
        }
        return (String(parts[0]), port)
    }

    static func query(_ query: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = kv.first else { continue }
            let value = kv.count > 1 ? String(kv[1]) : ""
            out[String(key).lowercased()] = value.removingPercentEncoding ?? value
        }
        return out
    }

    static func decodeBase64(_ text: String) -> String? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// 一次粘贴可以带多行，也可以是一条 base64 订阅内容
    static func parse(_ text: String) throws -> [Node] {
        if !text.contains("://"), let decoded = decodeBase64(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return try parse(decoded)
        }
        var nodes: [Node] = []
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let trimmed = String(line).trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if !trimmed.contains("://") { continue }
            nodes.append(try parseOne(trimmed))
        }
        if nodes.isEmpty { throw LinkError.malformed("没有找到节点链接") }
        return nodes
    }

    static func parseOne(_ raw: String) throws -> Node {
        guard let schemeEnd = raw.range(of: "://") else { throw LinkError.unsupported(raw) }
        let scheme = raw[raw.startIndex..<schemeEnd.lowerBound].lowercased()
        var rest = String(raw[schemeEnd.upperBound...])
        var name = ""
        if let hash = rest.firstIndex(of: "#") {
            name = rest[rest.index(after: hash)...].removingPercentEncoding ?? String(rest[rest.index(after: hash)...])
            rest = String(rest[..<hash])
        }
        var node = Node()
        node.name = name
        switch scheme {
        case "tsubasa":
            var queryText = ""
            if let q = rest.firstIndex(of: "?") {
                queryText = String(rest[rest.index(after: q)...])
                rest = String(rest[..<q])
            }
            let q = query(queryText)
            var password = q["password"] ?? ""
            var endpoint = rest
            if let at = rest.lastIndex(of: "@") {
                password = String(rest[rest.startIndex..<at]).removingPercentEncoding ?? String(rest[rest.startIndex..<at])
                endpoint = String(rest[rest.index(after: at)...])
            }
            let (host, port) = try hostPort(endpoint)
            node.type = "tsubasa"
            node.server = host
            node.port = port
            node.password = password
            node.fec = flag(q["fec"], default: true)
            node.obfs = flag(q["obfs"], default: true)
            node.cc = flag(q["cc"], default: false)
            node.streams = flag(q["streams"], default: true)
            let transport = (q["transport"] ?? "auto").lowercased()
            node.transport = ["auto", "udp", "tcp"].contains(transport) ? transport : "auto"
            node.paths = max(1, min(16, Int(q["paths"] ?? "") ?? 4))
        case "vless", "trojan":
            guard let q = rest.firstIndex(of: "?") else { throw LinkError.malformed(raw) }
            let queryText = String(rest[rest.index(after: q)...])
            rest = String(rest[..<q])
            let params = query(queryText)
            guard let at = rest.lastIndex(of: "@") else { throw LinkError.malformed(raw) }
            let credential = String(rest[rest.startIndex..<at]).removingPercentEncoding ?? String(rest[rest.startIndex..<at])
            let (host, port) = try hostPort(String(rest[rest.index(after: at)...]))
            node.type = scheme
            node.server = host
            node.port = port
            if scheme == "vless" { node.uuid = credential } else { node.password = credential }
            node.security = (params["security"] ?? "").lowercased()
            node.sni = params["sni"] ?? params["peer"] ?? ""
            node.flow = params["flow"] ?? ""
            node.network = (params["type"] ?? "tcp").lowercased()
            node.path = params["path"] ?? ""
            node.host = params["host"] ?? ""
            node.publicKey = params["pbk"] ?? ""
            node.shortId = params["sid"] ?? ""
            node.fingerprint = params["fp"] ?? ""
            node.params = params
        case "vmess":
            guard let body = decodeBase64(rest),
                  let data = body.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { throw LinkError.malformed(raw) }
            func str(_ keys: String...) -> String {
                for key in keys {
                    if let v = json[key] as? String, !v.isEmpty { return v }
                    if let v = json[key] as? NSNumber { return v.stringValue }
                }
                return ""
            }
            node.type = "vmess"
            node.server = str("add")
            node.port = Int(str("port")) ?? 443
            node.uuid = str("id")
            node.alterId = Int(str("aid")) ?? 0
            node.method = str("scy", "security").isEmpty ? "auto" : str("scy", "security")
            node.network = str("net").isEmpty ? "tcp" : str("net").lowercased()
            node.path = str("path")
            node.host = str("host")
            node.security = str("tls").isEmpty ? "" : "tls"
            node.sni = str("sni")
            if node.name.isEmpty { node.name = str("ps") }
            node.params = json.mapValues { "\($0)" }
        case "ss":
            if let at = rest.lastIndex(of: "@") {
                let credential = String(rest[rest.startIndex..<at])
                let (host, port) = try hostPort(String(rest[rest.index(after: at)...]))
                let plain = decodeBase64(credential) ?? credential
                guard let colon = plain.firstIndex(of: ":") else { throw LinkError.malformed(raw) }
                node.type = "ss"
                node.server = host
                node.port = port
                node.method = String(plain[plain.startIndex..<colon])
                node.password = String(plain[plain.index(after: colon)...])
            } else {
                guard let plain = decodeBase64(rest) else { throw LinkError.malformed(raw) }
                guard let at = plain.lastIndex(of: "@"), let colon = plain.firstIndex(of: ":") else {
                    throw LinkError.malformed(raw)
                }
                let (host, port) = try hostPort(String(plain[plain.index(after: at)...]))
                node.type = "ss"
                node.server = host
                node.port = port
                node.method = String(plain[plain.startIndex..<colon])
                node.password = String(plain[plain.index(after: colon)..<at])
            }
        case "socks", "socks5":
            guard let at = rest.lastIndex(of: "@") else { throw LinkError.malformed(raw) }
            let credential = String(rest[rest.startIndex..<at])
            let (host, port) = try hostPort(String(rest[rest.index(after: at)...]))
            let plain = decodeBase64(credential) ?? credential.removingPercentEncoding ?? credential
            node.type = "socks"
            node.server = host
            node.port = port
            if let colon = plain.firstIndex(of: ":") {
                node.username = String(plain[plain.startIndex..<colon])
                node.password = String(plain[plain.index(after: colon)...])
            }
        default:
            throw LinkError.unsupported(raw)
        }
        if node.name.isEmpty { node.name = "\(node.server):\(node.port)" }
        return node
    }

    static func flag(_ value: String?, default fallback: Bool) -> Bool {
        guard let value = value?.lowercased() else { return fallback }
        if ["0", "false", "off", "no"].contains(value) { return false }
        if ["1", "true", "on", "yes"].contains(value) { return true }
        return fallback
    }
}

extension Node {
    /// 分享链接
    var link: String {
        let hash = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? name
        switch type {
        case "tsubasa":
            let credential = password.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? password
            return "tsubasa://\(credential)@\(endpoint)?fec=\(fec ? 1 : 0)&obfs=\(obfs ? 1 : 0)"
                + "&transport=\(transport)&cc=\(cc ? 1 : 0)&streams=\(streams ? 1 : 0)&paths=\(paths)#\(hash)"
        case "vless", "trojan":
            let credential = (type == "vless" ? uuid : password)
                .addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? ""
            var query = "security=\(security.isEmpty ? (type == "trojan" ? "tls" : "none") : security)"
            query += "&type=\(network)"
            if !sni.isEmpty { query += "&sni=\(sni)" }
            if !flow.isEmpty { query += "&flow=\(flow)" }
            if !path.isEmpty { query += "&path=\(path)" }
            if !host.isEmpty { query += "&host=\(host)" }
            if !publicKey.isEmpty { query += "&pbk=\(publicKey)" }
            if !shortId.isEmpty { query += "&sid=\(shortId)" }
            if !fingerprint.isEmpty { query += "&fp=\(fingerprint)" }
            return "\(type)://\(credential)@\(endpoint)?\(query)#\(hash)"
        case "vmess":
            var json: [String: Any] = [
                "v": "2", "ps": name, "add": address, "port": String(port), "id": uuid,
                "aid": String(alterId), "scy": method, "net": network, "type": "none",
                "host": host, "path": path, "tls": security == "tls" ? "tls" : "", "sni": sni,
            ]
            json["v"] = "2"
            if let data = try? JSONSerialization.data(withJSONObject: json) {
                return "vmess://" + data.base64EncodedString()
            }
            return ""
        case "ss":
            let plain = "\(method):\(password)".data(using: .utf8)?.base64EncodedString() ?? ""
            return "ss://\(plain)@\(endpoint)#\(hash)"
        case "socks":
            let plain = Data("\(username):\(password)".utf8).base64EncodedString()
            return "socks://\(plain)@\(endpoint)#\(hash)"
        default:
            return ""
        }
    }
}
