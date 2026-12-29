# TsuXray 在线分流规则

按策略组分类（类似 Clash 配置），当前 **v13（2026-12-29，规则去重）**：

| 分组 | 文件 | 动作 | 条数 |
|---|---|---|---|
| 全球直连 | groups/global-direct.txt | DIRECT | 132 |
| 全球拦截 | groups/global-reject.txt | REJECT | 13 |
| 应用净化 | groups/app-purify.txt | REJECT | 14 |
| 微软服务 | groups/microsoft.txt | 微软服务 | 27 |
| 苹果服务 | groups/apple.txt | 苹果服务 | 96 |
| 电报信息 | groups/telegram.txt | 电报信息 | 28 |
| OpenAI | groups/openai.txt | OpenAI | 8 |
| Antigravity | groups/antigravity.txt | Antigravity | 6 |
| 油管视频 | groups/youtube.txt | 油管视频 | 25 |
| 奈飞视频 | groups/netflix.txt | 奈飞视频 | 17 |
| TikTok | groups/tiktok.txt | TikTok | 57 |
| 国外媒体 | groups/foreign-media.txt | 国外媒体 | 43 |
| 王者荣耀国际服 | groups/honor-of-kings.txt | 王者荣耀国际服 | 13 |

顺序：全球拦截→应用净化→王者荣耀国际服→全球直连→微软服务→苹果服务→电报信息→OpenAI→Antigravity→油管视频→奈飞视频→TikTok→国外媒体（iOS 不含 Antigravity）。
没有兜底组（v10 去掉漏网之鱼）：都没命中的流量走首页选中的节点。
可选节点分组在 App「分组」页选节点（也可直连）；全球直连/拦截/净化固定动作。

旧版 `direct.txt` / `proxy.txt` / `reject.txt` 保留兼容（domain 格式，已同步去重：direct 281 条、proxy 258 条、reject 12 条；direct.txt 含 apple/icloud 域名表）。
IPA 原内置规则已合并：国内直连后缀、局域网/保留 CIDR 7 条与 GEOIP,CN 进全球直连（classical 格式）；App 不再内置规则文件。在线规则下载成功后缓存，失败用缓存。DNS/IPv6 处理是机制不是规则，仍在 App 内。来源：blackmatrix7/ios_rule_script、Loyalsoldier/clash-rules、ACL4SSR、SynlenceLab/SynlenceRule、SarinV/honor-of-kings-rules、fmz200/wool_scripts。

原默认在线规则（Loyalsoldier/clash-rules 精简预设）已合并（v7）：apple.txt 165 条 + icloud.txt 53 条进苹果服务；lancidr.txt 28 条进全球直连（与原局域网 CIDR 去重，新增 21 条）；预设的 GEOSITE,category-ads-all 进全球拦截、GEOSITE,cn 进全球直连、GEOIP,cn 已在全球直连、MATCH,PROXY 不再设兜底组，未命中走首页节点。cncidr.txt 5404 条不逐条嵌入：全球直连的 GEOIP,CN（Xray）与 tsubasa 核心 domestic=cn 内置约 5500 条 CN 网段就是同一张表的等价实现，逐条展开进 iOS 50MB 扩展只会重复占内存、有 jetsam 风险。

## v13 规则去重（2026-12-29）

检查全部 13 张分组表 + 3 个旧版表，按匹配语义删除冗余/冲突项，分组表从 631 条降到 **479 条**：

- **组内父级后缀覆盖**：同一组已有 `DOMAIN-SUFFIX,apple.com` / `cdn-apple.com` / `itunes-apple.com.akadns.net` 等父后缀时，删除其下重复列举的子域；`global-direct` 的 `.cn`、`*.qq.com` 子域由 `cn`/`qq.com` 覆盖，删除 20 条；`apple` 组内及与全球直连/应用净化重复的 Apple CDN 子域删除 130 条（如 `mzstatic.com`、`aaplimg.com`、`.cn`、`iadsdk.apple.com`）。删除后仍由父后缀覆盖，或在更早的直连/净化组命中，匹配结果不变。
- **组内关键词覆盖后缀**：`global-reject` 的 `doubleclick.net/.com`、`googlesyndication.com`、`googleadservices.com` 已由同组 `DOMAIN-KEYWORD,doubleclick/googlesyndication/adservice` 覆盖；`app-purify` 的 `admob.com` 已由 `DOMAIN-KEYWORD,admob` 覆盖，共删除 5 条。
- **跨组重复项**：
  - `antigravity` 与 `youtube` 重复的 `IP-CIDR,142.250.0.0/15` 只保留在 `youtube`（142.250.0.0/15 是整个 Google 段，留在 Antigravity 会在 macOS 面板抢占 YouTube IP；iOS 本来也不含 Antigravity）。
  - `honor-of-kings` 的 `GEOIP,CN,DIRECT` 与 `global-direct` 的 `GEOIP,CN` 重复，删除 honor-of-kings 组内的重复行；非 HoK 的国内 IP 仍由全球直连 `GEOIP,CN` / 核心 `domestic=cn` 直连。
- **有意保留的更具体覆盖**（不是冗余）：`app-purify` 的 `bugly.qq.com`、`mobads.baidu.com`、`adapi.qq.com` 在 `global-direct` 的 `qq.com`/`baidu.com` 直连中拦截；`global-direct` 的 `delivery.mp.microsoft.com` 在微软服务组之前强制直连。
- **旧版表同步**：`direct.txt` 去掉 53 条被 `.cn`/`qq.com`/`mzstatic.com`/`aaplimg.com` 等父后缀覆盖的子域；`proxy.txt` 去掉 12 条被 `google.com`/`googleapis.com`/`microsoft.com` 等覆盖的子域；`reject.txt` 去掉 4 条被关键词覆盖的后缀。
- **运行时兜底**：iOS `RuleParser` / `RuleExpander` 与 macOS 面板 `applyDefaults` 现在都按「同类型同值只保留第一条（从上往下先命中先用）」去重，避免旧配置/旧缓存里的跨组重复覆盖新规则。

## v12 新增王者荣耀国际服

新增王者荣耀国际服（groups/honor-of-kings.txt，v12 为 14 条，v13 去重后 13 条：11 条域名 + 2 条 IP-CIDR,no-resolve），排在 全球直连 之前；分组页可选节点或直连。域名覆盖核心域 sgameglobal.com、intlgame.com、honorofkings.com，以及腾讯国际发行/账号/GCloud/充值共享域 levelinfinite.com、proximabeta.com、gcloudcs.com、gcloudsdk.com、gcloudsvcs.com、hkgcloudcs.com、nagcloudcs.com、midasbuy.com（后 8 个为共享服务，其他腾讯国际游戏也会命中）。IP 段 43.132.0.0/16 与 183.192.0.0/16 取自 fmz200 的 HonorOfKings.list 并归一化为网络地址。不加 `GEOIP,SG/HK` 是因为本 App 内置的 Xray geoip.dat 只有 CN/PRIVATE/分类共 22 项，没有 SG/HK 等国家数据，写了会让 Xray 加载规则失败，而且按国家会误伤该地区全部流量。分组表共 13 张。

## v8–v11 历史

- v8：同名组补 IP-CIDR,no-resolve（Telegram/YouTube/FCM/Netflix/TikTok/Microsoft/Apple/国外媒体/Antigravity）；分组表转 classical。GEOIP 仅 CN 直连；OpenAI 走共享 CDN 无专属段不加。
- v9：去掉 IP检测（groups/ip-check.txt，14 条）与 节点选择（groups/node-select.txt，110 条）；其域名/IP 不再单独分组，未被其他组覆盖的走首页节点。
- v10：去掉漏网之鱼（原 MATCH 兜底分组）：分组页不再有这一组，在线规则不再带 MATCH 行；未命中任何分组的流量直接走首页选中的节点，不存在兜底选的节点与首页节点冲突。旧版 App 升级后自动清掉 MATCH,漏网之鱼 行与同名组。
- v11：去掉谷歌FCM（groups/google-fcm.txt，10 条）：iOS 推送走 APNs，FCM 在 iOS 上没必要；其域名/IP 未被其他组覆盖的走首页节点。旧版 App 升级后自动清掉 tsuxray-google-fcm provider、规则行与同名组。
