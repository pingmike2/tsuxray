import Foundation
import UIKit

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

    /// 规则里写到的分组名，按出现顺序。
    static func groupNames(_ rules: [ManualRule]) -> [String] {
        var names: [String] = []
        for rule in rules {
            guard let name = rule.groupName, !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }

    /// 分组名 → 组（先精确，再忽略大小写/首尾空格，跟 Clash 一样的宽松）。
    static func findGroup(_ name: String, in groups: [NodeGroup]) -> NodeGroup? {
        if let exact = groups.first(where: { $0.name == name }) { return exact }
        let target = name.trimmingCharacters(in: .whitespaces).lowercased()
        return groups.first { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == target }
    }

    struct ResolvedGroup {
        let name: String    // 规则里写的名字
        let tag: String     // lane / outbound 名：g1、g2 …
        let node: Node
    }

    /// 规则引用到的分组 → 具体节点。组没建或组里没节点时记一条提示，规则按 PROXY 走。
    static func resolveGroups(rules: [ManualRule], groups: [NodeGroup],
                              nodes: [Node]) -> (resolved: [ResolvedGroup], warnings: [String]) {
        var resolved: [ResolvedGroup] = []
        var warnings: [String] = []
        for (index, name) in groupNames(rules).enumerated() {
            guard let group = findGroup(name, in: groups) else {
                warnings.append("规则里的分组「\(name)」还没建，按 PROXY 走")
                continue
            }
            guard let node = group.selectedNode(in: nodes) else {
                warnings.append("分组「\(name)」里没有可用节点，按 PROXY 走")
                continue
            }
            resolved.append(ResolvedGroup(name: name, tag: "g\(index + 1)", node: node))
        }
        return (resolved, warnings)
    }

    /// yamabiko 官方（AFK-in-RL）适配器模式配置。Android 版的 [android] 段、
    /// control/control-token 是 fork 的私有键，上游 configvalidate 会拒绝，
    /// 这里改写上游认得的 [route] 形式；应用侧不再开控制端口。
    static func yamabikoConfig(node: Node, nodes: [Node], groups: [NodeGroup],
                               settings: Settings, rules: [ManualRule]) -> String {
        let plan = resolveGroups(rules: rules, groups: groups, nodes: nodes)
        // 始终走 nodes 写法：老的 exits 写法表达不了 look / via，rc.3 / 300.04 的节点
        // 走它会连不上（没有 look，服务端不认）。只有当前节点、没分组时 nodes 里就它一个。
        return yamabikoNodesConfig(node: node, nodes: nodes, settings: settings,
                                   rules: rules, plan: plan.resolved)
    }

    /// 适配器地址。隧道内 IPv6（300.04 起）给适配器配一个 IPv6 地址，
    /// 让 IPv6 流量真的走隧道而不是被拒/直连。
    static func tunnelAddressLine(ipv6Tunnel: Bool) -> String {
        tunnelAddressLine(ipv6Tunnel: ipv6Tunnel, nodeIP: "")
    }

    /// 本机在隧道内的自动地址（10.9.0.64-250/24）：服务端 `-multi` 允许多台设备，
    /// 但每台必须有不同的 tun-addr。按 identifierForVendor 稳定派生并写入
    /// UserDefaults（重装前不变），避免 iPhone/iPad/Mac 全部默认 10.9.0.2 冲突。
    static func autoTunHost() -> String {
        let key = "autoTunHost4"
        if let saved = UserDefaults.standard.string(forKey: key), validTunPrefix(saved) != nil {
            return saved
        }
        let seed = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        var h: UInt64 = 1469598103934665603
        for b in seed.utf8 {
            h ^= UInt64(b)
            h &*= 1099511628211
        }
        let last = 64 + Int(h % 187) // 64...250，避开服务端 .1 和早期默认 .2
        let ip = "10.9.0.\(last)/24"
        UserDefaults.standard.set(ip, forKey: key)
        return ip
    }

    /// 节点链接 ip=（310.34：服务端给这个客户端绑的隧道内地址，如 10.9.0.5/24）
    /// 有就用它，没有/写错了用本机持久化的自动地址；给的是网段（10.9.0.0/24）
    /// 时取段内 +2。IPv6 跟随 IPv4 末段（fd09::N/64），否则多设备 IPv6 仍会撞 fd09::2。
    static func tunnelAddressLine(ipv6Tunnel: Bool, nodeIP: String) -> String {
        let v4 = validTunPrefix(nodeIP) ?? autoTunHost()
        let octets = v4.split(separator: "/").first?.split(separator: ".") ?? []
        let last = octets.last.flatMap { UInt8($0) } ?? 2
        let v6 = String(format: "fd09::%x/64", last)
        return ipv6Tunnel ? "tun-addr = \"\(v4),\(v6)\"\n" : "tun-addr = \"\(v4)\"\n"
    }

    static func validTunPrefix(_ text: String) -> String? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "/")
        guard parts.count == 2, let bits = Int(parts[1]), (8...29).contains(bits) else { return nil }
        let octets = parts[0].split(separator: ".").compactMap { UInt8(String($0)) }
        guard octets.count == 4 else { return nil }
        var addr = octets.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - bits)
        if addr & ~mask == 0 { addr |= 2 }   // 网段本身：取 +2
        guard addr & ~mask != ~mask else { return nil }   // 广播地址不行
        let dotted = [24, 16, 8, 0].map { String((addr >> $0) & 0xff) }.joined(separator: ".")
        return "\(dotted)/\(bits)"
    }

    /// route.ipv6：block（拒绝，逼回 IPv4）/ direct（放行直连）/ tunnel（隧道内承载，300.04 起）
    static func ipv6Route(_ settings: Settings) -> String {
        switch settings.ipv6Mode {
        case 1: return "block"
        case 2: return "direct"
        case 3: return "tunnel"
        // 自动档：不把 ::/0 装进适配器，v6 走物理网卡（build25）。
        // 自动=block 会让全部 v6 包进扩展被拒，应用反复重试，锁屏也
        // 持续唤醒扩展。要防泄漏选「禁止」。设置哪档就执行哪档。
        default: return "direct"
        }
    }

    /// 端口跳跃间隔与上行限速：配置顶层键，不在节点 URI 里。
    /// 313 parser 实测：hop 不是 duration、max-rate 不是「数字+k/M/G」时
    /// 整份配置被拒、隧道起不来。链接导入/手填的无效值直接丢弃（同
    /// fecTarget 的处理），不要拖垮整份配置。
    static func hopAndRateLines(_ node: Node) -> String {
        var out = ""
        let hop = node.hop.trimmingCharacters(in: .whitespaces)
        if hop.range(of: #"^[0-9]+(\.[0-9]+)?(ms|s|m|h)$"#, options: .regularExpression) != nil || hop == "0" {
            out += "hop = \"\(hop)\"\n"
        }
        let rate = node.maxRate.trimmingCharacters(in: .whitespaces)
        if rate.range(of: #"^[0-9]+(\.[0-9]+)?[kKmMgG]$"#, options: .regularExpression) != nil {
            out += "max-rate = \"\(rate)\"\n"
        }
        return out
    }

    /// 多节点配置里每个节点的名字（App 侧 id → 核心里的名字）。
    /// 生成配置和发 /switch 指令必须用同一套名字，所以抽成公共函数。
    static func coreNames(node activeNode: Node, nodes: [Node], plan: [ResolvedGroup])
        -> (ordered: [Node], names: [UUID: String]) {
        var ordered: [Node] = [activeNode]
        for item in plan where !ordered.contains(where: { $0.id == item.node.id }) {
            ordered.append(item.node)
        }
        // 核心的 subscribe 会在第一个坏节点上拒掉整份配置：坏节点不进 nodes 列表。
        for item in nodes where item.isTsubasa && item.tsubasaInvalidReason == nil
            && !ordered.contains(where: { $0.id == item.id }) {
            ordered.append(item)
        }
        var used = Set<String>()
        var names: [UUID: String] = [:]
        for item in ordered {
            var base = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if base.isEmpty { base = item.endpoint }
            var name = base
            var round = 2
            while used.contains(name) { name = "\(base) #\(round)"; round += 1 }
            used.insert(name)
            names[item.id] = name
        }
        return (ordered, names)
    }

    /// 局域网/保留网段：不进隧道，直连本机所在的网络。
    /// 来源是 Loon 的 LAN_SPLITTER 那类表 + 补一个链路本地段。
    static let lanCIDRs: [String] = [
        "10.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16", "172.16.0.0/12",
        "192.0.0.0/24", "192.168.0.0/16", "198.18.0.0/15",
    ]

    /// 「自动分流」模式下自动补的直连域名（视频/短剧为主）。
    /// 依据官方 docs/routing.md：名字探针看的是答案是否落在 cn 注册网段里，
    /// 而国内视频 CDN 大量用注册在海外的段（阿里 CDN 163.181/16、155.102/16、
    /// 8.25/16，字节 8.45.176/24 等）→ 被判 foreign 走隧道。给站点写一条
    /// suffix 直连即可：核心用国内解析器问它，并把答案地址挂到隧道外。
    static let builtinDirectSuffixes: [String] = [
        // 抖音 / 字节系视频
        "douyin.com", "douyinvod.com", "douyincdn.com", "douyinstatic.com",
        "douyinpic.com", "douyinliving.com", "iesdouyin.com", "amemv.com",
        "snssdk.com", "byteimg.com", "bytecdntp.com", "bytetos.com",
        "ixigua.com", "toutiao.com", "toutiaoimg.com",
        // 快手
        "kuaishou.com", "yximgs.com", "kwimgs.com", "gifshow.com", "kuaishouzt.com",
        // 长视频
        "bilibili.com", "hdslb.com", "bilivideo.com",
        "iqiyi.com", "iqiyipic.com", "youku.com", "ykimg.com", "mgtv.com",
        // build32: neverConnect completeness. These are CN services whose
        // traffic is direct in domestic mode anyway (core domestic=cn by IP);
        // listing the suffix also lets the system refuse to wake the tunnel
        // for them when the extension is dead, and pins their CDN answers
        // outside. Ambiguous global brands are deliberately excluded.
        "baidu.com", "bdstatic.com", "bdimg.com", "qq.com", "gtimg.com",
        "qpic.cn", "weixin.qq.com", "alipay.com", "taobao.com",
        "tmall.com", "alicdn.com", "jd.com",
        "jdimg.com", "360buyimg.com", "pinduoduo.com", "yangkeduo.com",
        "pddpic.com", "meituan.com", "meituan.net", "dianping.com",
        "dpfile.com", "ele.me", "163.com", "126.com", "netease.com",
        "sina.com.cn", "sinaimg.cn", "weibo.com", "zhihu.com", "zhimg.com",
        "xiaohongshu.com", "xhscdn.com", "douban.com", "huya.com",
        "douyu.com", "acfun.cn", "amap.com",
        "autonavi.com", "12306.cn", "gov.cn", "edu.cn",
        "icbc.com.cn", "ccb.com", "abchina.com", "boc.cn", "bankcomm.com",
        "cmbchina.com", "pingan.com", "sf-express.com", "cainiao.com",
        "sogou.com", "360.cn", "xunlei.com",
        "feishu.cn", "dingtalk.com", "kuaishouzt.com",
    ]

    /// 多节点配置：nodes = ["tsubasa://…"] + active + [lanes]，规则第三栏写 lane 名。
    /// 每个节点自带密码/传输/混淆，FEC/CC/streams 这些全局项沿用当前节点。
    static func yamabikoNodesConfig(node activeNode: Node, nodes: [Node], settings: Settings,
                                    rules: [ManualRule],
                                    plan: [ResolvedGroup]) -> String {
        // 节点名是核心认节点的唯一标识：空名用地址顶上，重名加序号。
        let (ordered, names) = coreNames(node: activeNode, nodes: nodes, plan: plan)
        let uriLines: [String] = ordered.map { "\"\(tomlEscape($0.tsubasaCoreURI))\"" }

        var out = "nodes = [\(uriLines.joined(separator: ", "))]\n"
        out += "active = \"\(tomlEscape(names[activeNode.id] ?? activeNode.title))\"\n"
        // prepare() 里无条件跑 `PSK: pskFor(pw)`。不写 password= 时 pw 是空串，
        // App 预先派生的 keys 里没有 ""（只有各节点的密码）→ pskFor 当场
        // crypto.DerivePSK，一次 64 MiB，iOS 扩展 50 MiB 额度当场被杀（无崩溃
        // 报告、无日志，trace 停在 go prep: pskFor 之后）。写成当前节点的密码，
        // 就能命中 App 传进来的 keys 缓存，不再派生。
        if !activeNode.password.isEmpty {
            out += "password = \"\(tomlEscape(activeNode.password))\"\n"
        }
        // 节点链接不写默认 ip=10.9.0.0/24；未指定时由 tunnelAddressLine 用本机
        // 持久化的自动地址（10.9.0.64-250/24，与一键脚本 10.9.0.1/24 对应），
        // 自定义 ip 仍优先。IPv6 同步派生 fd09::N/64，多设备不再共用 10.9.0.2/fd09::2。
        out += tunnelAddressLine(ipv6Tunnel: settings.ipv6Mode == 3,
                                 nodeIP: activeNode.customNodeIP ?? "")
        // 310.34 新键 mode：显式写 adapter，免得 socks-listen 之类残留键把
        // 适配器模式误判成代理模式（核心：mode=adapter 时 socks-listen 不生效）。
        out += "mode = \"adapter\"\n"
        // 调试开关：打开后核心输出详细日志（路径试探、握手、FEC、重连等）；
        // 关闭时不写该键，保持核心默认的简报日志。
        if settings.debugLog {
            out += "verbose = true\n"
        }
        // 系统 DNS：核心默认塞 1.1.1.1 / 8.8.8.8 给系统，国内站点会被解析到海外 CDN
        // 边缘，虽然直连但很慢（这也是「自动分流不如 Loon」的来源）。自动分流模式下
        // 换成国内解析器，拿到就近节点；Cloudflare 国内的站点也才能落到 cn 网段走直连。
        let dnsList = settings.ruleMode == 0 ? ["223.5.5.5", "119.29.29.29"] : ["1.1.1.1", "8.8.8.8"]
        out += "dns = [\(dnsList.map { "\"\($0)\"" }.joined(separator: ", "))]\n"
        out += hopAndRateLines(activeNode)
        // 1280：warp 路径 PMTU 实测 1400（内含 60 字节 WG 开销），
        // 1380 的隧道包 + 60 > 1400 会被 DF 丢，大包（视频）就断；
        // 1280 留足余量，小包网页不受影响。
        out += "tun-mtu = 1280\n"
        // transport 只在节点 URI 里写（312: auto->faketcp-auto）。顶层再写
        // tcp/udp 会覆盖/降级，且 tcp 通道 312 已移除。
        // 按设备物理内存挑一档：3GB 的 iPhone 上 8 路 + 3M 窗口白占扩展那 50MB 额度，
        // 6GB 以上则反过来嫌小。中等内存保持原值。
        // paths 按用户设置原样执行（1...4）：此前按物理内存钳制，且
        // physicalMemory 是字节、除 2^30 得 GiB，6GB 机型只有约 5.5，
        // 永远够不到 >=6，设置 >4 被静默钳成 4（4GB 机型钳成 2）。
        let memGiB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        let connWindow = memGiB >= 3.5 ? "3M" : "1M"
        out += "paths = \(max(1, min(4, settings.paths)))\n"
        // keepalive 60s（build25）：路径探活已保 NAT 并测活，每客户端
        // 再每 15s 发 keepalive 纯属多唤醒射频。312 的 rest/KeepOpen
        // 按这个间隔走。
        out += "keepalive = \"60s\"\n"
        // conn-window 不写：核心按内存上限（SetMemoryLimit 18MB）的四分之一
        // 自动算（下限 256K、上限它自己的 32MB），写死反而绕开内存感知，
        // 在 50MB 扩展额度里容易被 jetsam 杀。reorder 同理用核心默认
        // （开、等 40ms、深 256），配置里不写。
        // tcp-sni/tcp-insecure 是已移除 TCP 通道的死键，不再写。
        // fec target 是用户手填的字符串：解析不出或超出核心认的 [0, 1) 就退回默认，
        // 不然一串乱码写进配置，核心整份拒收、隧道起不来。
        let fecTarget = Double(settings.fecTarget).flatMap { (0..<1).contains($0) ? $0 : nil } ?? 0.0005
        out += "\nreorder-depth = 64\nconn-window = \"\(connWindow)\"\n[fec]\nenabled = \(activeNode.fec)\ngen = 8\nharq = true\ntarget = \(fecTarget)\n"
        // 313: 不再写 obfs prefix="tls"——UDP 数据报以 TLS 记录头(17 03 03)开头
        // 是可被一条规则识别的指纹；不写 prefix 时核心按线路选（UDP 无前缀、
        // faketcp 下才是 TLS 头）。旧链接 obfs=tls 只表示混淆开，无需改。
        out += "\n[obfs]\nenabled = \(activeNode.obfs)\n"
        // [cc] 只写 enabled：compete 是旧速率控制的键，310.29 起核心只读不用，不再写。
        // cc=auto（params ccMode=auto）：按上次实测丢包决定——TunnelManager 把
        // /status 的 loss_pct（百分数值）存进 UserDefaults lastLossPct，
        // >=2% 开、<2% 关、没数据关（Copa 默认关）。
        let ccEnabled: Bool
        if activeNode.ccMode == "auto" {
            if UserDefaults.standard.object(forKey: "lastLossPct") != nil {
                ccEnabled = UserDefaults.standard.double(forKey: "lastLossPct") >= 2.0
            } else {
                ccEnabled = false
            }
        } else {
            ccEnabled = activeNode.cc
        }
        out += "\n[cc]\nenabled = \(ccEnabled)\n"
        // streams.udp 保持关（显式写 false）：313 两端都新时 UDP-on-streams
        // 已与包模式同速，但出口 <=312.25 时 QUIC-on-stream 只有约 1/10 速；
        // 本机节点/分流 lane 可能混着旧服务端，包模式 UDP 本来就能跑
        // QUIC/YouTube。等节点全升 313（链接带 hello=browser）再考虑按
        // 节点开启，不要全局一刀切。
        out += "\n[streams]\ntcp = \(activeNode.streams)\nudp = false\n"

        var lanes: [String: String] = [:]
        var laneLines: [String] = []
        for item in plan {
            guard let name = names[item.node.id] else { continue }
            lanes[item.name] = item.tag
            laneLines.append("\(item.tag) = \"\(tomlEscape(name))\"")
        }
        if !laneLines.isEmpty {
            out += "\n[lanes]\n" + laneLines.joined(separator: "\n") + "\n"
        }

        out += "\n[route]\n"
        out += "ipv6 = \"\(ipv6Route(settings))\"\n"
        // 自动分流：ruleMode 0（自动分流）时 route.domestic = "cn"，让核心把
        // 国内 IP 段（约 5500 条，实测 0.2s）排到隧道外；全局代理/全局直连写
        // "none" 关掉。china-direct 是旧写法（核心还读），新配置只写 domestic，
        // 两者同时出现核心会拒。之前为了排查内存被一律关掉，等于强制全局。
        // build56: 全球直连表里有 GEOIP,CN(原 cncidr 5404 条的等价合并)时,
        // tsubasa 也开 domestic=cn 让它真生效, 不只靠 ruleMode==0;
        // 用户删掉全球直连表则没有这条, 仍按模式走。
        let hasGeoIPCNDirect = rules.contains {
            $0.kind == .geoip && $0.value == "cn" && $0.action == "direct"
        }
        out += "domestic = \"\(settings.ruleMode == 0 || hasGeoIPCNDirect ? "cn" : "none")\"\n"
        // 局域网/保留网段不进隧道（官方 routing.md：route.direct 在任何系统上都有效，
        // 而名单里写 cidr 只认 Windows/Linux）。这些段不在 cn 注册表里，不写就全被
        // split=client 当成"其他"送进隧道：手机访问路由器/NAS/打印机全废。
        // 169.254.0.0/16 是链路本地（DHCP 失败、Bonjour 那类），Loon 那份 LAN 表里没有。
        let directCIDRs = lanCIDRs.map { "\"\($0)\"" }.joined(separator: ", ")
        out += "direct = [\(directCIDRs)]\n"
        // 直连网段交给核心自己在用户态处理（split=client）：
        // 否则要把几千个网段作为 excludedRoutes 交给系统——96KB 的 JSON、几千个
        // NEIPv4Route 对象，扩展进程内存贴着 iOS 的 50MB 上限，一超就被 jetsam 杀掉
        // （没有任何痕迹，VPN 直接掉）。系统拒收长列表时官方也是退到这个模式。
        out += "split = \"client\"\n"
        // build64: 漏网之鱼兜底组已去掉——在线分组规则不再带 MATCH 行，
        // 未命中流量走核心默认出口，即首页选中的节点，不写 default-lane。
        // 下面只承接用户手写的 MATCH,其他分组 / MATCH,REJECT（build63 的
        // route.default-lane local patch 保留）；手写 MATCH,漏网之鱼 也
        // 按无兜底处理（迁移已清行，这里再挡一层）。MATCH 直连 tsubasa
        // 包模式无直连出口，仍走当前节点。
        if let match = rules.last(where: { $0.kind == .match }) {
            if let name = match.groupName, name != "漏网之鱼", let tag = lanes[name] {
                out += "default-lane = \"\(tag)\"\n"
            } else if match.action == "block" {
                out += "default-lane = \"block\"\n"
            }
        }
        var goLines = rules.compactMap { rule -> String? in
            // 在线全球直连已含局域网 CIDR（build55 合并内置），route.direct
            // 上面已写同一份，展开的重复行不再写第二遍。
            if rule.expanded, rule.kind == .cidr, lanCIDRs.contains(rule.value) { return nil }
            if rule.groupName != nil {
                // 组名就是 lane；地址规则在适配器模式下不能指 lane，会被跳过。
                return rule.yamabikoLine(lane: lanes[rule.groupName ?? ""] ?? "proxy")
            }
            return rule.yamabikoLine(lane: nil)
        }
        // 自动分流模式：补上国内视频/短剧服务的直连规则。
        // 官方 docs/routing.md：名字探针（names.auto）是拿「隧道里问出来的答案是否
        // 落在 cn 网段表」来判国内外的，而抖音/字节的 CDN 地址大多注册在海外
        // （阿里 CDN 163.181.0.0/16、155.102.0.0/16、8.25.0.0/16 等都不在表里），
        // 一旦被判成 foreign 整条视频流就走隧道 → 刷抖音、短剧很慢。
        // 文档给的办法就是「a site it gets wrong needs one rule」：写成 suffix 直连，
        // 核心会用国内解析器解析它、把这些地址单独挂到隧道外。用户自己写过同站规则时不覆盖。
        if settings.ruleMode == 0 {
            let userValues = rules.map { $0.value.lowercased() }
            for suffix in builtinDirectSuffixes {
                let covered = userValues.contains { $0 == suffix || $0.hasSuffix("." + suffix) }
                if !covered { goLines.append("suffix,\(suffix),direct") }
            }
        }
        // 合并表重叠行去重(保序), 配置不重复写
        var seenGo = Set<String>()
        goLines = goLines.filter { seenGo.insert($0).inserted }
        if !goLines.isEmpty {
            let lines = goLines.map { "\"\(tomlEscape($0))\"" }.joined(separator: ", ")
            out += "rules = [\(lines)]\n"
        }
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

    static func outbound(_ node: Node, tag: String = "proxy") -> [String: Any] {
        var out: [String: Any] = ["tag": tag]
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
    /// 在线分组规则无 MATCH 兜底（build64 去掉漏网之鱼）：未命中先过
    /// 模式默认（自动分流的国内直连 / 全局直连），其余显式落 proxy，
    /// 即首页选中的节点。用户手写 MATCH 时它就是兜底，不再追加模式默认。
    static func routingRules(_ settings: Settings, rules: [ManualRule],
                             tags: [String: String] = [:]) -> [[String: Any]] {
        var out: [[String: Any]] = [
            ["type": "field", "port": "53", "outboundTag": "dns-out"],
        ]
        // Xray 路径没有"隧道内 IPv6"的能力：第 3 档对它按禁止处理（放行=直连泄漏）
        if settings.ipv6Mode != 2 && settings.ipv6Mode != 3 {
            out.append(["type": "field", "ip": ["::/0"], "outboundTag": "block"])
        }
        // 局域网直连，先于用户规则（否则 MATCH,PROXY 会把访问路由器的包也送走）
        out.append(["type": "field", "ip": lanCIDRs, "outboundTag": "direct"])

        // 相邻、同目标、同类（域名 / IP）的规则合成一条：一条 5000 个 CIDR 的规则
        // 只有一次集合查找，5000 条一条一个 CIDR 的规则每条连接都要顺序扫 5000 次。
        // 同目标时域名/IP 两类的相对顺序无所谓，换目标才落盘，所以语义和逐条写一致。
        var pendingTarget: String?
        var pendingDomains: [String] = []
        var pendingIPs: [String] = []
        var seenDomains = Set<String>()
        var seenIPs = Set<String>()

        func flushPending() {
            guard let target = pendingTarget else { return }
            if !pendingDomains.isEmpty {
                out.append(["type": "field", "outboundTag": target, "domain": pendingDomains])
            }
            if !pendingIPs.isEmpty {
                out.append(["type": "field", "outboundTag": target, "ip": pendingIPs])
            }
            pendingTarget = nil
            pendingDomains = []
            pendingIPs = []
            seenDomains.removeAll()
            seenIPs.removeAll()
        }

        var hasMatch = false
        for rule in rules {
            // 规则指向分组时出站是那个分组的 outbound；组没建/没节点
            // （含已去掉的漏网之鱼）退回 proxy，即首页节点——不能把
            // "group:<名字>" 原样当 outboundTag，Xray 没有这个出站。
            let target = rule.groupName.flatMap { tags[$0] }
                ?? (rule.groupName != nil ? "proxy" : rule.action)
            switch rule.kind {
            case .domain, .suffix, .keyword, .geosite:
                guard let matcher = rule.xrayDomain else { continue }
                if pendingTarget != target { flushPending(); pendingTarget = target }
                if seenDomains.insert(matcher).inserted { pendingDomains.append(matcher) }
            case .geoip:
                let value = "geoip:\(rule.value)"
                if pendingTarget != target { flushPending(); pendingTarget = target }
                if seenIPs.insert(value).inserted { pendingIPs.append(value) }
            case .cidr:
                // 在线全球直连含局域网 CIDR（build55），上面已有一条局域网直连，不重复
                if rule.expanded, lanCIDRs.contains(rule.value) { continue }
                if pendingTarget != target { flushPending(); pendingTarget = target }
                if seenIPs.insert(rule.value).inserted { pendingIPs.append(rule.value) }
            case .match:
                flushPending()
                out.append(["type": "field", "network": "tcp,udp", "outboundTag": target])
                hasMatch = true
            case .ruleSet:
                continue   // 已经在 RuleExpander 里展开，没展开的说明缺内容，跳过
            }
        }
        flushPending()

        if hasMatch { return out }
        if settings.ruleMode == 0 {
            out.append(["type": "field", "domain": ["geosite:cn"], "outboundTag": "direct"])
            out.append(["type": "field", "ip": ["geoip:cn"], "outboundTag": "direct"])
        }
        if settings.ruleMode == 2 {
            out.append(["type": "field", "network": "tcp,udp", "outboundTag": "direct"])
        } else {
            // 无 MATCH 兜底组：未命中任何分组的流量走首页节点（proxy
            // 是首个出站，本来也是 Xray 默认，写显式行不靠出站顺序）。
            out.append(["type": "field", "network": "tcp,udp", "outboundTag": "proxy"])
        }
        return out
    }

    /// Xray-core 配置：SOCKS 入站只监听回环，hev-socks5-tunnel（tun2socks）
    /// 把适配器的包送进来。geoip.dat / geosite.dat 由扩展的 bundle 提供。
    static func xrayConfig(node: Node, nodes: [Node], groups: [NodeGroup], settings: Settings,
                           rules: [ManualRule], socksPort: Int) -> String {
        let plan = resolveGroups(rules: rules, groups: groups, nodes: nodes)
        var tags: [String: String] = [:]
        var groupOutbounds: [[String: Any]] = []
        for item in plan.resolved {
            tags[item.name] = item.tag
            groupOutbounds.append(outbound(item.node, tag: item.tag))
        }
        let dnsDirect = settings.dnsDirect.isEmpty ? "https://223.5.5.5/dns-query" : settings.dnsDirect
        let dnsProxy = settings.dnsProxy.isEmpty ? "https://1.1.1.1/dns-query" : settings.dnsProxy

        var manualDirect: [String] = []
        var manualProxy: [String] = []
        for rule in rules where !rule.expanded {
            guard let matcher = rule.xrayDomain else { continue }
            if rule.action == "direct" { manualDirect.append(matcher) }
            else if rule.action == "proxy" || rule.action.hasPrefix("group:") { manualProxy.append(matcher) }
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
        let logLevel = settings.debugLog ? "debug" : levels[min(2, max(0, settings.logLevel))]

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
            ] + groupOutbounds + [
                ["tag": "direct", "protocol": "freedom",
                 "streamSettings": ["sockopt": ["domainStrategy": "UseIPv4"]]],
                ["tag": "dns-out", "protocol": "dns"],
                ["tag": "block", "protocol": "freedom",
                 "settings": ["finalRules": [["action": "block", "delay": 0]]]],
            ],
            "routing": [
                "domainStrategy": "IPIfNonMatch",
                "rules": routingRules(settings, rules: rules, tags: tags),
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }
}
