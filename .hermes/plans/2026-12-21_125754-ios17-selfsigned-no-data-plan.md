# iOS 17.3.1 自签用户「界面数据全空」——开发计划

> **For Hermes:** 这是一份待办计划，不要自动执行。用户说「下次有别的想法顺便换条路」——每次只走一条，先看结果再换。

**Goal:** iOS 17.3.1 非 TrollStore 自签包上，节点能连、能上网，但 App 里流量/网速/延迟全是 0、首页日志空白。要把这些数据显示出来。

**Architecture:** 数据只有一条入口 `TunnelManager.refresh()`（`ios/App/TunnelManager.swift`），它依赖两条通道：
① `NETunnelProviderSession.sendProviderMessage`（问扩展 `/status`、`/logs`）；
② App Group 共享文件 `MirrorStore`（`group.cc.bgb.tsuxray/tunnel-mirror.json`，扩展每 2 秒写一次）。
「能连上但界面空」= 这两条通道在这个环境上都拿不到东西，或 `refresh()` 根本没被调用。

**Tech Stack:** Swift 5.9 / SwiftUI，iOS 15.0+，NetworkExtension（NEPacketTunnelProvider + NETunnelProviderManager）。

**当前状态：** iOS 0.3.2 已发布，仍不行。

---

## 已确认的事实（用户反馈）

- **状态显示「已连接」** → `manager.connection.status == .connected`。也就是说 0.3.2 放宽 poll 条件那条**根本没解决问题所在**：poll 在跑，`refresh()` 也在跑。
- **流量 / 丢包 / 网速 / 延迟都不显示** → `bytesDown == 0`，`take(status:)` 没拿到可用的 `/status` 数据。
- **首页日志空白** → 日志也是 `refresh()` 里那条 `send(TunnelRequest(op: "logs"))` 拿的。
- TrollStore 装的机器一切正常。差别只在「自签方式」和「系统版本」。

**推论（重要）：** status 是 `.connected` 说明 VPN 状态机是好的、`refresh()` 在跑；但界面数据全空，只剩两种可能：
- **(a)** `sendProviderMessage` 始终 4 秒超时（返回 nil），且回退的 `MirrorStore.read()` 也是 nil（App Group 不可用）；
- **(b)** `/status` 拿到了，但 `stats` 里的 `bytes_up/bytes_down` 确实是 0（核心统计没在涨）。

---

## 已排除（不要再重复）

| 版本 | 假设 | 做法 | 结果 |
|---|---|---|---|
| 0.3.2 | `refresh()` 只在 `status == .connected` 时轮询，17 自签上系统可能报成 `.connecting`/`.reasserting` | poll 条件放宽为 `status != .disconnected && status != .invalid` | ❌ 仍不显示 |
| 0.3.2 | `sendProviderMessage` 在无签名包上不送达，每次 `refresh()` 白等 4 秒超时 | 连续 3 次超时后只走 App Group 快照，`connect()` 时清零重开 | ❌ 仍不显示 |

> 注：TrollStore 装的机器在 0.3.1/0.3.2 上一切正常。差别只在「自签方式」和「系统版本」。

---

## 关键事实（改之前先确认）

- 数据入口只有一个：`refresh()`。流量/网速/延迟来自 `take(status:)` 解析 `/status` 的 JSON；日志来自 `send(TunnelRequest(op: "logs"))`。
- App 显示流量的条件是 `tunnel.bytesDown > 0`（`ios/App/HomeViews.swift:97`）。
- 扩展每 2 秒 `mirror()` 写快照：`running`、`statusBody`（`/status` 的 body）、`logs`、`coreError`、`reply`。
- `MirrorStore` / `CommandStore` 都依赖 `FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.cc.bgb.tsuxray")`，返回 nil 时**静默失败**（`guard let url` 直接 return，没有任何日志）。
- 换节点指令走 App Group 文件（不走 sendProviderMessage），按用户反馈**切节点是好的**——这条是重要旁证，详见路线 D。
- 无自签测试机，改完只能发给用户，**所以每一步都要先埋可观测证据，别一次改一个大东西**。

---

## 路线 A（第一优先）：让 App 自己把「拿不到数据」的原因显示出来

现在失败是静默的：`guard let url` / `containerURL(...)` 返回 nil 之后什么都不写。先让症状可见，再谈修。

### Task A1: 给 MirrorStore / CommandStore 的 nil 情况留痕

**Files:**
- Modify: `ios/Shared/Shared.swift`（`MirrorStore.fileURL`、`MirrorStore.read`、`CommandStore.fileURL`）

**做法：** `FileManager.default.containerURL(...)` 返回 nil 时，往 `UserDefaults.standard` 写一个标记（`appGroupBroken = true`），App 侧在首页底部/问题区显示「App Group 不可用（自签包）。快照读写失败」。同时 `MirrorStore.read()` 在文件不存在 vs 解码失败要能区分。

**验证：** 用户装 0.3.3 后，首页若出现这行字 → 直接锁定路线 D。没出现 → 快照路径通，转路线 B。

### Task A2: 显示 `status` 的实际值

**Files:**
- Modify: `ios/App/HomeViews.swift`（状态区）

**做法：** 把 `tunnel.statusText` 的原文（`.connected` / `.connecting` / `.reasserting` …）以及 `channel`（「ok」/「拿不到隧道状态」…）在界面上显示出来。现在 `channel` 只有调试时能看到。

**验证：** 用户截图能看出 status 与 channel 的原文。

---

## 路线 B：`refresh()` 到底有没有在跑

若 A2 显示 channel 一直是空的、且 status 正常：

### Task B1: 埋点计数

**Files:**
- Modify: `ios/App/TunnelManager.swift`（`refresh()` 开头）

**做法：** `refreshCount += 1`，显示在首页（临时调试用）。

**验证：** 数字每秒涨 → refresh 在跑，问题在通道；不涨 → poll 没启动/被取消。

### Task B2: 如果 refresh 没跑，检查 poll 的生命周期

**Files:**
- Modify: `ios/App/TunnelManager.swift`（`statusChanged()`、`follow(_:)`）

**风险点：** `follow(_:)` 注册 `NEVPNStatusDidChange` 的 observer 绑在 `manager.connection` 上；如果 `manager` 对象被替换（`load()` 里）而旧 observer 没摘，或 `statusChanged()` 里 `status` 被覆盖成旧值，poll 会被反复 cancel。

---

## 路线 C：App Group 是通的，但快照里就是空的

若 A1 证明 App Group 没问题、B1 证明 refresh 在跑、channel 显示拿到了、但 `bytesDown` 还是 0：

### Task C1: 看 `/status` 的 `stats`

**Files:**
- Modify: `ios/Tunnel/PacketTunnelProvider.swift`（`mirror()`）

**做法：** `mirror()` 里把 `TsuxrayTsubasaControl("GET","/status","")` 的原始返回（截断 256 字符）也塞进 `Mirror`（加字段要加在最后，`Mirror` 的成员在 `ios/Shared/Shared.swift:44` 附近，注释已写明「加成员要加在最后」）。

**验证：** 用户截图里能看到 `bytes_up`/`bytes_down` 是否真的为 0。若核心确实在报 0 → 转到核心侧统计（`metrics.Snapshot` 只在有流量时涨，可能隧道跑的是另一条路径，比如 streams）。

### Task C2: 注意 `Mirror` 结构体的字段顺序

**Files:**
- Modify: `ios/Shared/Shared.swift`
- 相关调用处：`ios/Tunnel/PacketTunnelProvider.swift:82,517,627,658`

**风险：** 注释写明「加成员要加在最后：调用处按声明顺序传参」。加字段时所有构造点都要跟着改，否则编译不过。

---

## 路线 D：App Group 在自签包上是 nil（最可能）

**旁证反扑：** 如果 App Group 不工作，换节点指令（也走 App Group 文件）也应该坏掉。用户说切节点是好的——所以这条要么不成立，要么**切节点走的是内存路径**（`switchLive` 在 `connected` 时写文件……）。**先确认切节点到底写没写文件**，再决定是否押这条。

### Task D1: 核实「切节点能好的原因」

**Files (read only):**
- `ios/App/TunnelManager.swift`（`switchLive`，约 485 行）
- `ios/Tunnel/PacketTunnelProvider.swift`（`runCommand()`，约 519 行）

**要确认：** 切节点是不是真的靠 `CommandStore.write` → 扩展 `CommandStore.read()`（App Group 文件），还是靠 App 侧另外的路径。

### Task D2: 若确认 App Group 不可用，改走它路

候选（每一条都要单独验证，别一次全上）：
1. **把 state 写进 `UserDefaults(suiteName:)`**（App Group 容器），或改写到系统共享路径（自签环境下 `/var/mobile/...` 的权限可能不同）。
2. **改用 Darwin 通知 + 文件路径写死**：App 把文件写到 `NSHomeDirectory()` 下的固定位置，扩展也从同一位置读（两边 home 不同，这条路通常不通，需要先验证）。
3. **让扩展把数据存进 `NETunnelProviderProtocol` 可共享的位置**（例如 `nehelper` 能读的地方）。
4. **App 侧直接问对方**：自签包上 `sendProviderMessage` 若能通（0.3.2 的假设是它不通），就用它。

---

## 路线 E：数据在别的路径上

若上述全否，重新看：

- `liveActive` 显示吗？（它是 `/status` 的 `active` 字段，跟 bytes 同一个 JSON）
  - 若 `liveActive` 有而 `bytesDown` 是 0 → 核心的 `stats` 就是 0，问题在核心统计，不在通道。
  - 若 `liveActive` 也空 → 整条 `/status` 都没拿到，回路线 B/C。

---

## 下一步（等用户）

1. 按 **A1 + A2** 做一版（最小改动、只加显示不动逻辑），让下一轮的反馈自带信息量。
2. 用户装 0.3.3 后发回：`channel` 原文 + App Group 提示 + `messageTimeouts` 数值。
3. 根据那三个数走 B / C / D 中的一条。

> status 已确认是「已连接」，所以不用再问状态字了。

## 改完的验证流程（每次都一样）

1. 改完本地 `swiftc -frontend -parse`（box 机，`/workspace/swift-6.0.3-RELEASE-ubuntu24.04`）。
2. cline-re 审查：`node /root/cline-re/src/cli.js -p -m cline-free/nemotron-3.5-super-vl "<任务>"`，审查前备份、审后 md5 比对。
3. `git push` → CI 自动发到 `ios-vX.Y.Z`（tag 跟 `project.yml` 的 `MARKETING_VERSION` 走）。
4. 让用户装、测、发回结果。
