# TsuXray 在线分流规则

按策略组分类（类似 Clash 配置）：

| 分组 | 文件 | 动作 | 条数 |
|---|---|---|---|
| 全球直连 | groups/global-direct.txt | DIRECT | 147 |
| 全球拦截 | groups/global-reject.txt | REJECT | 17 |
| 应用净化 | groups/app-purify.txt | REJECT | 15 |
| 微软服务 | groups/microsoft.txt | 微软服务 | 27 |
| 苹果服务 | groups/apple.txt | 苹果服务 | 226 |
| 电报信息 | groups/telegram.txt | 电报信息 | 28 |
| OpenAI | groups/openai.txt | OpenAI | 8 |
| Antigravity | groups/antigravity.txt | Antigravity | 7 |
| 油管视频 | groups/youtube.txt | 油管视频 | 25 |
| 奈飞视频 | groups/netflix.txt | 奈飞视频 | 17 |
| TikTok | groups/tiktok.txt | TikTok | 57 |
| 国外媒体 | groups/foreign-media.txt | 国外媒体 | 43 |
| 王者荣耀国际服 | groups/honor-of-kings.txt | 王者荣耀国际服 | 14 |

顺序：全球拦截→应用净化→王者荣耀国际服→全球直连→微软服务→苹果服务→电报信息→OpenAI→Antigravity→油管视频→奈飞视频→TikTok→国外媒体。
没有兜底组（v10 去掉漏网之鱼）：都没命中的流量走首页选中的节点。
可选节点分组在 App「分组」页选节点（也可直连）；全球直连/拦截/净化固定动作。
旧版 proxy.txt/direct.txt/reject.txt 保留兼容（domain 格式，不含局域网/GEOIP；direct.txt 已含 apple/icloud 域名表，共 334 条）。
IPA 原内置规则已合并：国内直连后缀 83 条进全球直连（snssdk.com 在 TikTok 组，避免抢匹配）、局域网/保留 CIDR 7 条与 GEOIP,CN 进全球直连（classical 格式）；App 内保留同一名单作离线兜底，在线规则下载成功后不重复写。DNS/IPv6 处理是机制不是规则，仍在 App 内。来源：blackmatrix7/ios_rule_script、Loyalsoldier/clash-rules、ACL4SSR、SynlenceLab/SynlenceRule 公开规则精选。

原默认在线规则（Loyalsoldier/clash-rules 精简预设）已合并（v7）：apple.txt 165 条 + icloud.txt 53 条进苹果服务（去重后 225 条，默认直连）；lancidr.txt 28 条进全球直连（与原局域网 CIDR 去重，新增 21 条）；预设的 GEOSITE,category-ads-all 进全球拦截、GEOSITE,cn 进全球直连、GEOIP,cn 已在全球直连、MATCH,PROXY 不再设兜底组，未命中走首页节点。cncidr.txt 5404 条不逐条嵌入：全球直连的 GEOIP,CN（Xray）与 tsubasa 核心 domestic=cn 内置约 5500 条 CN 网段就是同一张表的等价实现，逐条展开进 iOS 50MB 扩展只会重复占内存、有 jetsam 风险；分组规则总计 699 条，远低于单表 8000/总 20000 上限。


## v8 IP 规则
同名组补 IP-CIDR,no-resolve（Telegram/YouTube/FCM/Netflix/TikTok/Microsoft/Apple/国外媒体/Antigravity），分组表转 classical。GEOIP 仅 CN 直连；OpenAI 走共享 CDN 无专属段不加。

## v9 去掉两组
去掉 IP检测（groups/ip-check.txt，14 条）与 节点选择（groups/node-select.txt，110 条）；其域名/IP 不再单独分组，未被其他组覆盖的走首页节点。分组表共 13 张，总计 627 条。

## v10 去掉兜底组
去掉漏网之鱼（原 MATCH 兜底分组）：分组页不再有这一组，在线规则不再带 MATCH 行；未命中任何分组的流量直接走首页选中的节点，不存在兜底选的节点与首页节点冲突。旧版 App 升级后自动清掉 MATCH,漏网之鱼 行与同名组。

## v11 去掉谷歌FCM
去掉谷歌FCM（groups/google-fcm.txt，10 条）：iOS 推送走 APNs，FCM 在 iOS 上没必要；其域名/IP 未被其他组覆盖的走首页节点。分组表共 12 张，总计 617 条。旧版 App 升级后自动清掉 tsuxray-google-fcm provider、规则行与同名组。

## v12 新增王者荣耀国际服
新增王者荣耀国际服（groups/honor-of-kings.txt，14 条：11 条域名 + 2 条 IP-CIDR,no-resolve + 1 条 GEOIP,CN,DIRECT），排在 全球直连 之前；分组页可选节点或直连。域名覆盖核心域 sgameglobal.com、intlgame.com、honorofkings.com，以及腾讯国际发行/账号/GCloud/充值共享域 levelinfinite.com、proximabeta.com、gcloudcs.com、gcloudsdk.com、gcloudsvcs.com、hkgcloudcs.com、nagcloudcs.com、midasbuy.com（后 8 个为共享服务，其他腾讯国际游戏也会命中）。IP 段 43.132.0.0/16 与 183.192.0.0/16 取自 fmz200 的 HonorOfKings.list 并归一化为网络地址。行内 `GEOIP,CN,DIRECT` 覆盖分组策略，让非 HoK 的国内 IP 继续直连；不加 `GEOIP,SG/HK` 是因为本 App 内置的 Xray geoip.dat 只有 CN/PRIVATE/分类共 22 项，没有 SG/HK 等国家数据，写了会让 Xray 加载规则失败，而且按国家会误伤该地区全部流量。分组表共 13 张，总计 631 条。
