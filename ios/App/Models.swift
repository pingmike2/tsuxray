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
    // 默认关：链接没写 obfs= 就是没开。rc.3/300.04 的链接（带 look）都没有这个参数，
    // 之前默认成"开"，服务端开的是 look，收到带混淆的握手就不认——连不上。
    var obfs: Bool = false
    var cc: Bool = false
    /// Copa 档位：auto / on / off。auto 存 params["ccMode"]（不加新字段，
    /// 旧版存下的节点 JSON 照样能解），此时 cc 本身保持 false（默认关），
    /// 真开不开由 ConfigBuilder 按上次实测丢包决定。on/off 不留 ccMode。
    var ccMode: String {
        get { params["ccMode"] == "auto" ? "auto" : (cc ? "on" : "off") }
        set {
            switch newValue {
            case "auto":
                params["ccMode"] = "auto"
                cc = false
            case "on":
                params.removeValue(forKey: "ccMode")
                cc = true
            default:
                params.removeValue(forKey: "ccMode")
                cc = false
            }
        }
    }
    var streams: Bool = true
    /// 313 浏览器式 hello（hello=browser）：服务端 313 才开。存 params["hello"]
    /// 不加新字段，旧存量节点照样能解；编辑器开关与分享链接都走这里，
    /// 连接/探测时核心据此设 TwoKeys（只在 look 开着时真正生效）。
    var helloBrowser: Bool {
        get { params["hello"] == "browser" }
        set {
            if newValue { params["hello"] = "browser" }
            else { params.removeValue(forKey: "hello") }
        }
    }
    var transport: String = "auto"     // auto / udp / tcp / faketcp / faketcp-auto
    var paths: Int = 4 // 旧字段仅兼容解码/导入迁移，实际由 Settings.paths 全局控制
    // rc.3 / 300.04 服务端的参数（核心 300.04 起支持）
    var look: String = ""              // "" / quic / tls：QUIC(TLS) 伪装；开着时 obfs 不生效
    var via: String = ""               // 中转链密码：有它时 server 是第一跳中转
    var hop: String = ""               // 端口跳跃间隔，如 10m（空=关）
    var maxRate: String = ""           // 上行限速，如 30M（空=不限）

    var isTsubasa: Bool { type == "tsubasa" }

    /// 313.43：QUIC look 的 look-name/sni 可以留空，客户端按密码+服务器地址
    /// 自动从 16 个 HTTP/3 站点里选站（被切断时换站/换端口）。
    /// 旧版曾被拦的 google/youtube/facebook 伪装域名统一映射为空=自动选站；
    /// 服务端 313.43 的 -link 也是这样省略 sni 的。
    var effectiveSNI: String {
        if isTsubasa, look == "quic",
           ["www.google.com", "google.com", "www.youtube.com", "youtube.com",
            "www.facebook.com", "facebook.com"].contains(sni.lowercased()) {
            return ""
        }
        return sni
    }

    /// tsubasa 节点用了哪套伪装：rc.3 / 300.04 的 look 优先，没开就是老版混淆
    var coreSummary: String {
        if !look.isEmpty, look != "none" {
            return "伪装 look=\(look.uppercased())（QUIC 伪装）· \(transport == "tcp" ? "TCP" : "UDP")"
                + (hop.isEmpty ? "" : " · 端口跳跃 \(hop)")
                + (via.isEmpty ? "" : " · 中转")
        }
        return "FEC \(fec ? "开" : "关") · 混淆 \(obfs ? "开" : "关") · \(transport == "tcp" ? "TCP" : "UDP")"
    }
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
    /// 核心的 subscribe 会拒收的节点（一个坏节点会让整份配置被拒，所有节点都连不上）。
    /// 返回原因；nil 表示这个节点能进 nodes 列表。
    var tsubasaInvalidReason: String? {
        guard isTsubasa else { return nil }
        let lk = look == "none" ? "" : look
        if !lk.isEmpty {
            // 313.43：look 不再要求 sni（留空自动选 16 个 HTTP/3 站点）
            // 核心 subscribe 的搭配：quic 走 udp/faketcp-auto，tls 走 tcp/faketcp
            if lk == "quic" && !["udp", "auto", "faketcp-auto"].contains(transport) { return "look=quic 只能走 udp" }
            if lk == "tls" && !["tcp", "faketcp"].contains(transport) { return "look=tls 只能走 faketcp" }
        }
        if !via.isEmpty && ["tcp", "faketcp"].contains(transport) { return "via 中转只能走 udp" }
        return nil
    }

    /// 节点改了以后，旧连接要重建
    var fingerprintKey: String {
        [type, endpoint, password, uuid, String(alterId), method, username, security, sni,
         network, path, host, flow, publicKey, shortId, fingerprint,
         String(fec), String(obfs), String(cc), ccMode, String(streams), transport,
         look, via, hop, maxRate, params["hello"] ?? ""]
            .joined(separator: "|")
    }
}

// MARK: - 设置

struct Settings: Codable {
    var ruleMode: Int = 0        // 0 自动分流 / 1 全局代理 / 2 全局直连
    var ipv6Mode: Int = 0        // 0 自动(逼回 IPv4) / 1 禁止 / 2 允许(直连) / 3 隧道内 IPv6(300.04)
    var manualRules: String = "" // Clash 语法规则，每行一条
    var dnsDirect: String = "https://223.5.5.5/dns-query"
    var dnsProxy: String = "https://1.1.1.1/dns-query"
    var fecTarget: String = "0.0005"
    var paths: Int = 4           // 全局多路径并发 1...4，所有节点共用
    var logLevel: Int = 1        // 0 info / 1 warning / 2 error
    var debugLog: Bool = false   // 调试：打开详细日志（产物见设置页「调试」）
    var providers: [RuleProvider] = []   // Clash rule-providers

    static let ruleModes = ["自动分流", "全局代理", "全局直连"]
    static let ipv6Modes = ["自动 (省电, v6 直连)", "禁止 (逼回 IPv4, 较耗电)", "允许 (直连)",
                            "隧道内 IPv6"]

    init() {}

    enum CodingKeys: String, CodingKey {
        case ruleMode, ipv6Mode, manualRules, dnsDirect, dnsProxy, fecTarget, paths, logLevel, debugLog, providers
    }

    // 旧版本存下的 JSON 没有 providers 字段，缺的键用默认值
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ruleMode = try c.decodeIfPresent(Int.self, forKey: .ruleMode) ?? 0
        ipv6Mode = try c.decodeIfPresent(Int.self, forKey: .ipv6Mode) ?? 0
        manualRules = try c.decodeIfPresent(String.self, forKey: .manualRules) ?? ""
        dnsDirect = try c.decodeIfPresent(String.self, forKey: .dnsDirect) ?? "https://223.5.5.5/dns-query"
        dnsProxy = try c.decodeIfPresent(String.self, forKey: .dnsProxy) ?? "https://1.1.1.1/dns-query"
        fecTarget = try c.decodeIfPresent(String.self, forKey: .fecTarget) ?? "0.0005"
        paths = max(1, min(4, try c.decodeIfPresent(Int.self, forKey: .paths) ?? 4))
        logLevel = try c.decodeIfPresent(Int.self, forKey: .logLevel) ?? 1
        debugLog = try c.decodeIfPresent(Bool.self, forKey: .debugLog) ?? false
        providers = try c.decodeIfPresent([RuleProvider].self, forKey: .providers) ?? []
    }
}

// MARK: - 手动分流规则（Clash 语法）

enum RuleKind: String {
    case domain, suffix, keyword, cidr, geoip, geosite, match, ruleSet
}

/// Clash 的节点分组（策略组）：规则里写组名，就按组里选中的节点走。
struct NodeGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var nodeIDs: [UUID] = []
    var selectedNodeID: UUID?
    var useDirect: Bool?   // true=这个组直连（不选节点）；旧数据没这键=nil

    /// 组里真正用的节点：选中的那个；没选或选中的已经删掉就用第一个还在的成员。
    func selectedNode(in nodes: [Node]) -> Node? {
        let members = nodes.filter { nodeIDs.contains($0.id) }
        if let selectedNodeID, let hit = members.first(where: { $0.id == selectedNodeID }) {
            return hit
        }
        return members.first
    }
}

/// 在线分流策略组（与仓库 rules/rules.json v13 一致，顺序即匹配顺序）。
/// v13: 规则去重（组内父子后缀/关键词重复、跨组重复项已清理，详见 rules/README.md）。
/// v12/build71: 新增王者荣耀国际服组（域名 + IP-CIDR），排在
/// 全球直连之前；非 HoK 的国内 IP 由全球直连 GEOIP,CN 直连。域名/共享服务见 rules/groups/honor-of-kings.txt。
/// v11/build67: 去掉谷歌FCM组（iOS 推送走 APNs，FCM 无必要），其流量走首页节点。
/// v10/build64: 去掉漏网之鱼兜底组——没有兜底分组，未命中任何分组的
/// 流量直接走首页选中的节点（tsubasa 核心默认出口 / Xray 首个出站 proxy）。
/// v9: 去掉 IP检测 / 节点选择两组，其流量未被其他组覆盖的走首页节点。
/// v7: 原默认在线规则 Loyalsoldier 四表已合并进分组表——apple/icloud 进
/// 苹果服务(225 条, 默认直连)、lancidr 进全球直连; cncidr 5404 条不逐条
/// 嵌入, 由全球直连的 GEOIP,CN + 核心 domestic=cn 等价承接(省扩展内存)。
enum OnlineRuleGroups {
    struct Spec { let name: String; let slug: String; let behavior: String; let action: String }
    static let base = "https://raw.githubusercontent.com/ryty1/tsuxray/main/rules/groups/"
    static let specs: [Spec] = [
        Spec(name: "全球拦截", slug: "global-reject", behavior: "classical", action: "REJECT"),
        Spec(name: "应用净化", slug: "app-purify", behavior: "classical", action: "REJECT"),
        // v12: 王者荣耀国际服（HoK Global）；排在 全球直连 前，其余国内 IP 由全球直连 GEOIP,CN / 核心 domestic=cn 直连
        Spec(name: "王者荣耀国际服", slug: "honor-of-kings", behavior: "classical", action: "王者荣耀国际服"),
        // build55: 全球直连转 classical，合并 IPA 原内置的局域网 CIDR 与 GEOIP,CN
        Spec(name: "全球直连", slug: "global-direct", behavior: "classical", action: "DIRECT"),
        Spec(name: "微软服务", slug: "microsoft", behavior: "classical", action: "微软服务"),
        Spec(name: "苹果服务", slug: "apple", behavior: "classical", action: "苹果服务"),
        Spec(name: "电报信息", slug: "telegram", behavior: "classical", action: "电报信息"),
        Spec(name: "OpenAI", slug: "openai", behavior: "classical", action: "OpenAI"),
        // build73/v13: 去掉 Antigravity 分组（规则与策略组一并移除）
        Spec(name: "油管视频", slug: "youtube", behavior: "classical", action: "油管视频"),
        Spec(name: "奈飞视频", slug: "netflix", behavior: "classical", action: "奈飞视频"),
        Spec(name: "TikTok", slug: "tiktok", behavior: "classical", action: "TikTok"),
        Spec(name: "国外媒体", slug: "foreign-media", behavior: "classical", action: "国外媒体"),
    ]
    static var selectableNames: [String] {
        specs.filter { $0.action != "DIRECT" && $0.action != "REJECT" }.map(\.name)
    }
    static var providers: [RuleProvider] {
        specs.map { RuleProvider(name: "tsuxray-" + $0.slug, url: base + $0.slug + ".txt", behavior: $0.behavior) }
    }
    static var manualRules: String {
        // 无 MATCH 兜底行：未命中走首页节点（见上 v10 说明）
        specs.map { "RULE-SET,tsuxray-\($0.slug),\($0.action)" }.joined(separator: "\n")
    }

    /// build53 迁移：旧 Loyalsoldier 预设（apple/icloud/lancidr/cncidr）或旧三表
    /// 还留在已存设置里时，整套换成分组版 providers + 规则行。
    /// 此前只在 providers 为空/旧三表时迁移，套过 Loyalsoldier 的用户
    /// 分组页有组名、在线规则却还是旧表，tiktok.com 无规则覆盖。
    /// 已是分组版的只补缺的组（顺序按 specs），不动已有选择。
    static func migrate(settings: inout Settings) {
        // build62/v9: 已去掉的 IP检测 / 节点选择；build67/v11: 谷歌FCM。
        // 旧设置里的 provider 与 RULE-SET 行一并清掉，否则还会去拉已删除的表。
        let removedSlugs: Set<String> = ["ip-check", "node-select", "google-fcm", "antigravity"]
        // build64/v10: 漏网之鱼兜底组已去掉，旧设置里的 MATCH,漏网之鱼
        // 行清掉，未命中改走首页节点；用户自己写的 MATCH,PROXY/DIRECT/
        // REJECT/其他分组不动。
        settings.manualRules = settings.manualRules
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { line in
                let parts = line.split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                return !(parts.count >= 2 && parts[0].uppercased() == "MATCH"
                         && parts[1] == "漏网之鱼")
            }
            .joined(separator: "\n")
        settings.providers.removeAll { provider in
            removedSlugs.contains { slug in provider.name == "tsuxray-" + slug }
        }
        settings.manualRules = settings.manualRules
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { line in
                !removedSlugs.contains { line.contains("RULE-SET,tsuxray-\($0)") }
            }
            .joined(separator: "\n")
        let legacyNames: Set<String> = ["apple", "icloud", "lancidr", "cncidr",
                                        "tsuxray-proxy", "tsuxray-direct", "tsuxray-reject"]
        let legacy = settings.providers.isEmpty
            || settings.providers.contains { legacyNames.contains($0.name.lowercased()) }
            || settings.providers.contains { $0.url.lowercased().contains("loyalsoldier") }
            || settings.manualRules.lowercased().contains("loyalsoldier")
            || !settings.providers.contains { $0.name.hasPrefix("tsuxray-") }
        if legacy {
            settings.providers = providers
            settings.manualRules = manualRules
            return
        }
        // 分组版补缺：providers 与规则行都按 specs 顺序补齐
        for (index, spec) in specs.enumerated() {
            let name = "tsuxray-" + spec.slug
            if !settings.providers.contains(where: { $0.name == name }) {
                settings.providers.insert(
                    RuleProvider(name: name, url: base + spec.slug + ".txt", behavior: spec.behavior),
                    at: min(index, settings.providers.count))
            } else if let idx = settings.providers.firstIndex(where: { $0.name == name }),
                      settings.providers[idx].behavior != spec.behavior {
                // build55: 全球直连 domain→classical。旧缓存是 domain 格式，
                // 连接前会重新下载；下载失败时内置直连名单兜底，不会断直连。
                settings.providers[idx].behavior = spec.behavior
                settings.providers[idx].url = base + spec.slug + ".txt"
            }
            let line = "RULE-SET,\(name),\(spec.action)"
            if !settings.manualRules.contains("RULE-SET,\(name)") {
                var lines = settings.manualRules.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                // 插在下一个已存在的分组规则行之前，没有就插在 MATCH 之前
                var insertAt = lines.firstIndex(where: { $0.hasPrefix("MATCH") }) ?? lines.count
                for later in specs[(index + 1)...] {
                    if let idx = lines.firstIndex(where: { $0.contains("RULE-SET,tsuxray-\(later.slug)") }) {
                        insertAt = idx; break
                    }
                }
                lines.insert(line, at: insertAt)
                settings.manualRules = lines.joined(separator: "\n")
            }
        }
    }
}

struct ManualRule: Hashable {
    var kind: RuleKind
    var value: String
    var action: String     // direct / proxy / block
    var noResolve: Bool = false
    var expanded: Bool = false   // 来自 RULE-SET 展开的规则（不放进 DNS 的域名表）

    /// yamabiko 的 [route] rules 行。它的适配器模式（iOS）里：
    /// 地址规则只能 direct（proxy/block 的 cidr 会直接启动失败），
    /// 域名规则三档都行；GEOIP / GEOSITE / MATCH 它不认识。
    /// lane 给出时用它代替第三栏（分组走 yamabiko 的 [lanes]）。
    func yamabikoLine(lane: String? = nil) -> String? {
        let way = lane ?? action
        switch kind {
        case .domain: return "domain,\(value),\(way)"
        case .suffix: return "suffix,\(value),\(way)"
        case .keyword: return "keyword,\(value),\(way)"
        case .cidr:
            // 适配器模式下核心只吃 IPv4 直连网段（"::/127" 会报 not an IPv4 prefix），
            // IPv6 由 route.ipv6 统一处理；GEOIP/CNCIDR 规则集里带的 v6 段直接跳过。
            if value.contains(":"), way == "direct" { return nil }
            return "cidr,\(value),\(way)" // build59: 核心支持 cidr 走 lane/proxy/block
        default: return nil
        }
    }

    var yamabikoLine: String? { yamabikoLine(lane: nil) }

    /// 规则里写的分组名（action 是 group:<名字> 时）
    var groupName: String? {
        action.hasPrefix("group:") ? String(action.dropFirst(6)) : nil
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
        case .ruleSet: return "RULE-SET,\(value) → \(action)"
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

    /// Clash 里规则最后一栏是策略：DIRECT / PROXY / REJECT，或者任意一个节点分组
    /// 的名字（Proxy、"自动选择"、"🚀 节点选择" ……）。不是这三个词的一律当分组名，
    /// 记成 group:<名字>；配置里那个组不存在时按 PROXY 走并给出提示。
    static func groupAction(_ name: String) -> String { "group:" + name }

    static func policy(_ text: String) -> String? {
        if let known = action(text) { return known }
        let name = text.trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name.contains(",") { return nil }
        return groupAction(name)
    }

    /// rule-provider 里 classical 的行：可以不带策略栏
    /// （DOMAIN-SUFFIX,ads.example、IP-CIDR,1.0.0.0/8,no-resolve），策略由引用它的
    /// RULE-SET 给；也可以像 Clash classical 那样在行内写 DIRECT / PROXY / REJECT
    /// （如 GEOIP,CN,DIRECT）覆盖分组策略。之前按普通规则解析会抛错、整行被静默
    /// 丢掉——这就是「在线规则不生效」的原因。
    /// 行内策略只认这三个内置动作，不认任意分组名（避免在线规则反向引用分组）。
    static func parseClassical(_ line: String, action: String) -> ManualRule? {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        guard let head = parts.first?.uppercased() else { return nil }
        // 行内策略栏（从 start 起第一个内置动作）；没写则沿用 RULE-SET 的策略。
        func policy(from start: Int) -> String {
            for part in parts.dropFirst(start) {
                if let a = RuleParser.action(part) { return a }
            }
            return action
        }
        switch head {
        case "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD":
            guard parts.count >= 2, !parts[1].isEmpty else { return nil }
            let kind: RuleKind = head == "DOMAIN" ? .domain : (head == "DOMAIN-SUFFIX" ? .suffix : .keyword)
            return ManualRule(kind: kind, value: parts[1].lowercased(), action: policy(from: 2),
                              expanded: true)
        case "IP-CIDR", "IP-CIDR6":
            guard parts.count >= 2, isIPValue(parts[1]) else { return nil }
            var value = parts[1]
            if !value.contains("/") { value += value.contains(":") ? "/128" : "/32" }
            let noResolve = parts.dropFirst(2).contains { $0.uppercased().contains("NO-RESOLVE") }
            return ManualRule(kind: .cidr, value: value, action: policy(from: 2),
                              noResolve: noResolve, expanded: true)
        case "GEOIP":
            guard parts.count >= 2, !parts[1].isEmpty else { return nil }
            return ManualRule(kind: .geoip, value: parts[1].lowercased(), action: policy(from: 2),
                              expanded: true)
        case "GEOSITE":
            guard parts.count >= 2, !parts[1].isEmpty else { return nil }
            return ManualRule(kind: .geosite, value: parts[1].lowercased(), action: policy(from: 2),
                              expanded: true)
        case "MATCH":
            return ManualRule(kind: .match, value: "", action: policy(from: 1), expanded: true)
        default:
            return nil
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
            // 同类型同值只留第一条（从上往下先命中先用）：即使动作不同，
            // 后面的同值规则也不会被 Xray 命中；去掉它也让 yamabiko 行为一致。
            let key = "\(rule.kind.rawValue),\(rule.value)"
            if seen.insert(key).inserted { out.append(rule) }
        }
        return out
    }

    static func parseLine(_ line: String, number: Int) throws -> ManualRule {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        let head = parts.first?.uppercased() ?? ""

        switch head {
        case "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD":
            guard parts.count >= 3, let act = policy(parts[2]), !parts[1].isEmpty else {
                throw fail(number, line)
            }
            let kind: RuleKind = head == "DOMAIN" ? .domain : (head == "DOMAIN-SUFFIX" ? .suffix : .keyword)
            return ManualRule(kind: kind, value: parts[1].lowercased(), action: act)

        case "IP-CIDR", "IP-CIDR6":
            guard parts.count >= 3, let act = policy(parts[2]) else { throw fail(number, line) }
            var value = parts[1]
            guard isIPValue(value) else { throw fail(number, line, "的地址不对") }
            if !value.contains("/") { value += value.contains(":") ? "/128" : "/32" }
            let noResolve = parts.count > 3 && parts[3].uppercased().contains("NO-RESOLVE")
            return ManualRule(kind: .cidr, value: value, action: act, noResolve: noResolve)

        case "GEOIP":
            guard parts.count >= 3, let act = policy(parts[2]), !parts[1].isEmpty else {
                throw fail(number, line)
            }
            return ManualRule(kind: .geoip, value: parts[1].lowercased(), action: act)

        case "GEOSITE":
            guard parts.count >= 3, let act = policy(parts[2]), !parts[1].isEmpty else {
                throw fail(number, line)
            }
            return ManualRule(kind: .geosite, value: parts[1].lowercased(), action: act)

        case "MATCH":
            guard parts.count >= 2, let act = policy(parts[1]) else { throw fail(number, line) }
            return ManualRule(kind: .match, value: "", action: act)

        case "RULE-SET":
            guard parts.count >= 3, let act = policy(parts[2]), !parts[1].isEmpty else {
                throw fail(number, line)
            }
            return ManualRule(kind: .ruleSet, value: parts[1], action: act)

        case "PROCESS-NAME", "PROCESS-PATH", "SRC-IP-CIDR", "SRC-PORT", "DST-PORT",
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

// MARK: - Clash rule-providers（在线规则）

struct RuleProvider: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String          // RULE-SET 里用的名字
    var url: String
    var behavior: String      // domain / ipcidr / classical
    var entries: Int = 0      // 最近一次下载的条数
    var updatedAt: Date?
}

/// 下载下来的规则内容存在 App 的 Documents/rule-providers/<name>.txt
enum RuleProviderStore {
    static var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("rule-providers", isDirectory: true)
    }

    static func file(_ name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent(safe + ".txt")
    }

    static func read(_ name: String) -> String {
        (try? String(contentsOf: file(name), encoding: .utf8)) ?? ""
    }

    static func write(_ name: String, _ content: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try content.write(to: file(name), atomically: true, encoding: .utf8)
        SharedDirectory.protect(file(name))
    }

    static func remove(_ name: String) {
        try? FileManager.default.removeItem(at: file(name))
    }

    static func count(_ content: String) -> Int {
        content.split(separator: "\n").filter { line in
            let t = entryLine(String(line))
            return t != nil
        }.count
    }

    /// 把一行规则文件内容洗净：去掉 Clash yaml 的 `- ` 前缀和引号，
    /// 跳过 payload:、空行与注释。
    static func entryLine(_ raw: String) -> String? {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { return nil }
        if line.lowercased().hasPrefix("payload:") { return nil }
        if line.hasPrefix("- ") { line = String(line.dropFirst(2)) }
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: " '\"\t"))
        if line.isEmpty || line.hasPrefix("#") { return nil }
        return line
    }
}

/// 把 RULE-SET 的行按 providers 展开成具体的规则。
enum RuleExpander {
    static let maxPerProvider = 8000
    static let maxTotal = 20000

    static func expand(_ input: [ManualRule], providers: [RuleProvider])
        -> (rules: [ManualRule], warnings: [String])
    {
        var out: [ManualRule] = []
        var warnings: [String] = []
        // 同类型同值只留第一条（从上往下先命中先用）：既去掉跨组重复项，
        // 也让 Xray 与 yamabiko（同后缀后者覆盖前者）对重复规则判定一致。
        var seenKeys = Set<String>()
        for rule in input {
            guard rule.kind == .ruleSet else {
                let key = "\(rule.kind.rawValue),\(rule.value)"
                if seenKeys.insert(key).inserted { out.append(rule) }
                continue
            }
            guard let provider = providers.first(where: {
                $0.name.caseInsensitiveCompare(rule.value) == .orderedSame
            }) else {
                warnings.append("RULE-SET \(rule.value): 没有这个在线规则")
                continue
            }
            let content = RuleProviderStore.read(provider.name)
            let lines = content.split(separator: "\n")
                .compactMap { RuleProviderStore.entryLine(String($0)) }
            if lines.isEmpty {
                warnings.append("RULE-SET \(provider.name): 还没下载规则内容")
                continue
            }
            if lines.count > maxPerProvider {
                warnings.append("RULE-SET \(provider.name): \(lines.count) 条，超过上限 \(maxPerProvider) 条，已跳过")
                continue
            }
            for line in lines {
                if out.count >= maxTotal {
                    warnings.append("规则总数超过 \(maxTotal) 条，后面的已忽略")
                    break
                }
                guard let parsed = providerRule(line, behavior: provider.behavior, action: rule.action)
                else { continue }
                let key = "\(parsed.kind.rawValue),\(parsed.value)"
                guard seenKeys.insert(key).inserted else { continue }
                out.append(parsed)
            }
        }
        return (out, warnings)
    }

    private static func providerRule(_ line: String, behavior: String, action: String) -> ManualRule? {
        switch behavior.lowercased() {
        case "domain":
            var value = line
            var kind: RuleKind = .suffix
            if value.hasPrefix("+.") { value = String(value.dropFirst(2)); kind = .suffix }
            else if value.hasPrefix(".") { value = String(value.dropFirst(1)); kind = .suffix }
            else if value.hasPrefix("*.") { value = String(value.dropFirst(2)); kind = .suffix }
            else if value.contains("/") || value.contains(":") || value.contains(" ") { return nil }
            else { kind = .domain }
            guard !value.isEmpty else { return nil }
            return ManualRule(kind: kind, value: value.lowercased(), action: action, expanded: true)
        case "ipcidr":
            guard RuleParser.isIPValue(line) else { return nil }
            var cidr = line
            if !cidr.contains("/") { cidr += cidr.contains(":") ? "/128" : "/32" }
            return ManualRule(kind: .cidr, value: cidr, action: action, expanded: true)
        default: // classical
            // 不带策略栏的写法（Clash 的 rule-provider 大多如此）
            if let rule = RuleParser.parseClassical(line, action: action) { return rule }
            guard let parsed = try? RuleParser.parseLine(line, number: 0) else { return nil }
            var rule = parsed
            rule.action = action
            rule.expanded = true
            return rule
        }
    }
}


/// 分流诊断本地判定（build57）：核心 /names/try 只回答「记住的判定」，
/// 没被 DNS 问过的域名（如 tiktok.com）永远查不到，哪怕规则明明覆盖。
/// 这里按连接时同一套顺序直接拿规则现算：展开 RULE-SET（用本地缓存，
/// 不联网）→ 从上往下先命中先用 → 自动分流模式的内置直连兜底。
/// GEOIP/GEOSITE/IP-CIDR 光凭域名判不了，跳过并在结果里注明。
enum RuleEvaluator {
    struct Hit {
        var rule: ManualRule
        var actionText: String   // 直连 / 拦截 / 隧道 / 分组名
        var detail: String
    }

    static func evaluate(domain raw: String, settings: Settings,
                         groups: [NodeGroup], nodes: [Node]) -> Hit? {
        var domain = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if domain.hasSuffix(".") { domain = String(domain.dropLast()) }
        guard !domain.isEmpty else { return nil }
        var settings = settings
        OnlineRuleGroups.migrate(settings: &settings)
        guard let parsed = try? RuleParser.parse(settings.manualRules) else { return nil }
        let expanded = RuleExpander.expand(parsed, providers: settings.providers).rules
        var skippedIP = false
        for rule in expanded {
            let matched: Bool
            switch rule.kind {
            case .domain: matched = domain == rule.value
            case .suffix: matched = domain == rule.value || domain.hasSuffix("." + rule.value)
            case .keyword: matched = domain.contains(rule.value)
            case .match: matched = true
            case .cidr, .geoip, .geosite, .ruleSet:
                skippedIP = true; matched = false
            }
            guard matched else { continue }
            return hit(rule: rule, groups: groups, nodes: nodes, skippedIP: skippedIP)
        }
        // 自动分流模式内置直连兜底（与 ConfigBuilder 写配置的顺序一致：
        // 在线/手动规则之后，所以 TikTok 组的 snssdk.com 不会被抢）
        if settings.ruleMode == 0,
           let suffix = ConfigBuilder.builtinDirectSuffixes.first(where: {
               domain == $0 || domain.hasSuffix("." + $0)
           }) {
            let rule = ManualRule(kind: .suffix, value: suffix, action: "direct")
            return Hit(rule: rule, actionText: "直连",
                       detail: "内置直连名单 suffix,\(suffix),direct")
        }
        return nil
    }

    private static func hit(rule: ManualRule, groups: [NodeGroup],
                            nodes: [Node], skippedIP: Bool) -> Hit {
        var actionText: String
        var extra = ""
        if let name = rule.groupName {
            if let group = groups.first(where: { $0.name == name }) {
                if group.useDirect == true {
                    actionText = "直连"; extra = "（分组「\(name)」选了直连）"
                } else if let node = group.selectedNode(in: nodes) {
                    actionText = name; extra = "（走 \(node.title)）"
                } else {
                    actionText = name; extra = "（组里没节点，按隧道走）"
                }
            } else {
                actionText = name; extra = "（分组不存在，按隧道走）"
            }
        } else {
            switch rule.action {
            case "direct": actionText = "直连"
            case "block": actionText = "拦截"
            default: actionText = "隧道"
            }
        }
        var detail = rule.label + extra
        if skippedIP { detail += "；GEOIP/IP 类规则需解析后才判，已跳过" }
        return Hit(rule: rule, actionText: actionText, detail: detail)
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
            // obfs 的值是混淆方式（tls），不是 0/1 布尔：有值、且不是 0/false/off/no 就算开。
            // 之前用 flag() 读，"tls" 不在 true 列表里 → 落到默认值（7efc469 改成 false 后
            // 旧单端口节点的混淆被丢掉，服务端开着 obfs 的从此连不上）。
            let obfsValue = (q["obfs"] ?? "").lowercased()
            node.obfs = !obfsValue.isEmpty && !["0", "false", "off", "no"].contains(obfsValue)
            // cc=auto：存 ccMode=auto、cc 保持 false（默认关），连接时按上次
            // 实测丢包（lastLossPct）决定开不开；cc=1/on 开、0/off/没写 关。
            if (q["cc"] ?? "").lowercased() == "auto" {
                node.cc = false
                node.params["ccMode"] = "auto"
            } else {
                node.cc = flag(q["cc"], default: false)
                node.params.removeValue(forKey: "ccMode")
            }
            node.streams = flag(q["streams"], default: true)
            // 官方格式用 transport；安卓版导出 auto 时写成 x-transport（官方没有 auto 这档）
            let transport = (q["transport"] ?? q["x-transport"] ?? "auto").lowercased()
            node.transport = transport == "tcp" ? "faketcp" : (["auto", "udp", "faketcp", "faketcp-auto"].contains(transport) ? transport : "auto")
            node.paths = max(1, min(4, Int(q["paths"] ?? "") ?? 4))
            let look = (q["look"] ?? "").lowercased()
            node.look = ["quic", "tls", "none"].contains(look) ? look : ""
            // look 节点的伪装域名：313.43 可留空（自动选 16 个 HTTP/3 站点）；
            // 官方 313.43 -link 在 look-name 留空时就不带 sni。
            node.sni = q["sni"] ?? q["look-name"] ?? ""
            node.via = q["via"] ?? ""
            // 310.34 的 ip=：服务端隧道网段（默认 10.9.0.0/24，客户端默认 10.9.0.2/24）。
            // 默认网段不再存进节点/链接，只有自定义网段才保留；旧节点里存过的默认值
            // 由 customNodeIP 在导出时忽略。存 params 不加新字段，免得旧 JSON 解不出来。
            if let ip = q["ip"], !ip.isEmpty, ip != Node.defaultTunIP, ip != Node.defaultTunHostIP {
                node.params["ip"] = ip
            }
            if let also = q["also"], !also.isEmpty { node.params["also"] = also }
            // 313: hello=browser 表示服务端已是 313（浏览器式 hello 双钥匙），
            // 存 params 透传给核心 URI，免得客户端还要多发一轮去试。
            if let hello = q["hello"], !hello.isEmpty { node.params["hello"] = hello.lowercased() }
            node.hop = q["hop"] ?? ""
            node.maxRate = q["max-rate"] ?? ""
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
    /// 默认隧道网段与客户端默认地址（与一键脚本 -tun-addr 10.9.0.1/24 对应）。
    static let defaultTunIP = "10.9.0.0/24"
    static let defaultTunHostIP = "10.9.0.2/24"

    /// 节点链接/核心 URI 里要写的自定义 ip=；默认 10.9.0.0/24（或 10.9.0.2/24）不写，
    /// 由客户端/核心默认值承接，避免每个节点重复带同一个字段。
    var customNodeIP: String? {
        guard let ip = params["ip"]?.trimmingCharacters(in: .whitespaces), !ip.isEmpty else { return nil }
        if ip == Node.defaultTunIP || ip == Node.defaultTunHostIP { return nil }
        return ip
    }

    /// 给 yamabiko 多节点配置用的 URI（nodes = ["tsubasa://…"]）。核心的 URI
    /// 解析器只认 password / transport / obfs / sni / look / hello / via 和 #名字，
    /// 别的参数它不认，所以不能直接复用 link。313.43 的 look=quic 可以不带 sni。
    var tsubasaCoreURI: String {
        let credential = password.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? password
        var query: [String] = []
        // 312: auto=x-transport 语义 = faketcp-auto (UDP优先/faketcp回退)，旧 tcp=faketcp。
        // 以前 auto 不写 transport，核心默认 udp，UDP 被封时回退直接丢了。
        let coreTransport = transport == "auto" ? "faketcp-auto" : (transport == "tcp" ? "faketcp" : transport)
        if coreTransport != "udp" { query.append("transport=\(coreTransport)") }
        // look 开着时混淆不共用（核心也是这么定的），只发 look
        if !look.isEmpty, look != "none" {
            query.append("look=\(look)")
        } else if obfs {
            query.append("obfs=tls")
        }
        if !effectiveSNI.isEmpty {
            let value = effectiveSNI.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? effectiveSNI
            query.append("sni=\(value)")
        }
        if let hello = params["hello"], !hello.isEmpty {
            query.append("hello=\(hello)")
        }
        if !via.isEmpty {
            let value = via.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? via
            query.append("via=\(value)")
        }
        if let ip = customNodeIP {
            query.append("ip=\(ip.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ip)")
        }
        if let also = params["also"], !also.isEmpty {
            query.append("also=\(also.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? also)")
        }
        // paths 全局设置在顶层配置写，不再进节点 URI
        let hash = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? name
        return "tsubasa://\(credential)@\(endpoint)"
            + (query.isEmpty ? "" : "?" + query.joined(separator: "&")) + "#\(hash)"
    }

    /// 分享链接
    var link: String {
        let hash = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? name
        switch type {
        case "tsubasa":
            let credential = password.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? password
            // 分享链接字段对齐 313.43 官方 -link：transport=faketcp-auto / look=quic [+ 可选 sni] 或 obfs=tls / fec / cc / streams / hop / hello；默认隧道网段 10.9.0.0/24 不再写进节点，只有自定义 ip 才带 ip=。
            // paths 是本机客户端参数，不进分享链接（核心 URI 里照样带，见 tsubasaCoreURI）。
            let shareTransport = transport == "auto" ? "faketcp-auto" : (transport == "tcp" ? "faketcp" : transport)
            var out = "tsubasa://\(credential)@\(endpoint)?transport=\(shareTransport)"
            if !look.isEmpty, look != "none" {
                out += "&look=\(look)"
            } else if obfs { out += "&obfs=tls" }
            if !effectiveSNI.isEmpty { out += "&sni=\(effectiveSNI.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? effectiveSNI)" }
            if let ip = customNodeIP { out += "&ip=\(ip.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ip)" }
            out += "&fec=\(fec ? 1 : 0)&cc=\(ccMode == "auto" ? "auto" : (cc ? "1" : "0"))&streams=\(streams ? 1 : 0)"
            if !hop.isEmpty { out += "&hop=\(hop)" }
            if helloBrowser { out += "&hello=browser" }
            if let also = params["also"], !also.isEmpty { out += "&also=\(also)" }
            if !via.isEmpty { out += "&via=\(via.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? via)" }
            if !maxRate.isEmpty { out += "&max-rate=\(maxRate)" }
            return out + "#\(hash)"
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
