import Foundation
import AppKit
import ServiceManagement

// MARK: - SOCKS-mode config conversion (313.71 local-proxy mode)

private struct SocksNodeInfo {
    var name: String
    var address: String
    var password: String
    var transport: String
    var look: String
    var sni: String
}

private func tomlQuote(_ s: String) -> String {
    var out = "\""
    for ch in s {
        switch ch {
        case "\\": out += "\\\\"
        case "\"": out += "\\\""
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        default: out.append(ch)
        }
    }
    return out + "\""
}

private func extractTomlStrings(_ text: String) -> [String] {
    var out: [String] = []
    var inStr = false
    var esc = false
    var cur = ""
    for ch in text {
        if inStr {
            if esc {
                switch ch {
                case "n": cur.append("\n")
                case "t": cur.append("\t")
                case "r": cur.append("\r")
                case "\"": cur.append("\"")
                case "\\": cur.append("\\")
                default: cur.append(ch)
                }
                esc = false
            } else if ch == "\\" {
                esc = true
            } else if ch == "\"" {
                out.append(cur)
                cur = ""
                inStr = false
            } else {
                cur.append(ch)
            }
        } else if ch == "\"" {
            inStr = true
            cur = ""
            esc = false
        }
    }
    return out
}

private func parseTsubasaNodeLink(_ link: String) -> SocksNodeInfo? {
    let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("tsubasa://") else { return nil }
    var rest = String(trimmed.dropFirst("tsubasa://".count))
    var fragment = ""
    if let h = rest.firstIndex(of: "#") {
        fragment = String(rest[rest.index(after: h)...])
        rest = String(rest[..<h])
    }
    var query = ""
    if let q = rest.firstIndex(of: "?") {
        query = String(rest[rest.index(after: q)...])
        rest = String(rest[..<q])
    }
    guard let at = rest.lastIndex(of: "@") else { return nil }
    let rawCred = String(rest[..<at])
    let password = rawCred.removingPercentEncoding ?? rawCred
    let address = String(rest[rest.index(after: at)...])
    guard !address.isEmpty else { return nil }
    var qd: [String: String] = [:]
    for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
        let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let k = (String(kv[0]).removingPercentEncoding ?? String(kv[0])).lowercased()
        let v = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
        qd[k] = v
    }
    let decodedFrag = fragment.removingPercentEncoding ?? fragment
    let name = decodedFrag.isEmpty ? address : decodedFrag
    // 313.71 链接只接受 canonical 字段；旧 x-transport/fec/cc/streams/hop/max-rate/obfs 等直接拒绝。
    let allowedKeys: Set<String> = ["password", "transport", "look", "sni", "hello", "via", "ip", "also"]
    guard qd.keys.allSatisfy({ allowedKeys.contains($0) }) else { return nil }
    let transport = (qd["transport"] ?? "udp").lowercased()
    guard ["udp", "faketcp", "faketcp-auto"].contains(transport) else { return nil }
    let look = (qd["look"] ?? "").lowercased()
    guard ["", "quic", "tls"].contains(look) else { return nil }
    if look == "quic" && !["udp", "faketcp-auto"].contains(transport) { return nil }
    if look == "tls" && transport != "faketcp" { return nil }
    let sni = qd["sni"] ?? ""
    return SocksNodeInfo(name: name, address: address, password: password, transport: transport, look: look, sni: sni)
}

private func topLevelArray(_ lines: [String], key: String) -> [String] {
    var section = ""
    var i = 0
    while i < lines.count {
        let line = lines[i]
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") && t.hasSuffix("]") {
            section = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
            i += 1
            continue
        }
        if section == "" && !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") {
            let k = t[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            if k == key {
                var value = String(t[t.index(after: eq)...])
                while !value.contains("]") && i + 1 < lines.count {
                    i += 1
                    value += "\n" + lines[i]
                }
                return extractTomlStrings(value)
            }
        }
        i += 1
    }
    return []
}

private func topLevelString(_ lines: [String], key: String) -> String? {
    var section = ""
    for line in lines {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") && t.hasSuffix("]") {
            section = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
            continue
        }
        if section == "" && !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") {
            let k = t[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            if k == key {
                let value = String(t[t.index(after: eq)...])
                return extractTomlStrings(value).first
            }
        }
    }
    return nil
}

private func sectionStringMap(_ lines: [String], sectionName: String) -> [String: String] {
    var section = ""
    var out: [String: String] = [:]
    for line in lines {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") && t.hasSuffix("]") {
            section = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
            continue
        }
        if section == sectionName && !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") {
            let k = t[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let v = String(t[t.index(after: eq)...])
            if let s = extractTomlStrings(v).first {
                out[k] = s
            }
        }
    }
    return out
}

private func mapRulesLine(_ line: String, laneMap: [String: String]) -> String {
    guard let lb = line.firstIndex(of: "["), let rb = line.lastIndex(of: "]"), lb < rb else { return line }
    let inside = String(line[line.index(after: lb)..<rb])
    let vals = extractTomlStrings(inside)
    if vals.isEmpty { return line }
    var changed = false
    let mapped: [String] = vals.map { rule in
        let parts = rule.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return rule }
        let target = parts[2].trimmingCharacters(in: .whitespaces).lowercased()
        guard let v = laneMap[target] else { return rule }
        changed = true
        let verdict = (v == "direct" || v == "block") ? v : "proxy"
        return "\(parts[0]),\(parts[1]),\(verdict)"
    }
    if !changed { return line }
    return String(line[..<lb]) + "[" + mapped.map(tomlQuote).joined(separator: ", ") + "]" + String(line[line.index(after: rb)...])
}

struct CoreStatusStats: Decodable {
    var rtt_ms: Double?
    var loss_pct: Double?
    var bytes_up: Int64?
    var bytes_down: Int64?
}

struct CoreStatus: Decodable {
    var active: String?
    var version: String?
    var offline: Bool?
    var stats: CoreStatusStats?
}

private func socksConfigText(_ text: String) -> String {
    let lines = text.components(separatedBy: "\n")
    let originalControl = topLevelString(lines, key: "control") ?? ""
    let socksControl = originalControl.hasPrefix("unix:") ? originalControl : "unix:yamabiko.sock"

    // 313.71 + TsuXray core patch: keep nodes/active/[lanes] and route rules
    // intact so the local proxy can use every node a policy lane names (and
    // direct/block/proxy lanes), instead of collapsing to one exit.
    var out: [String] = []
    out.append("# yamabiko-socks.toml — generated by TsuBasa (local proxy mode)")
    out.append("socks-listen = \"127.0.0.1:1080\"")
    out.append("control = \(tomlQuote(socksControl))")

    var section = ""
    var skipSection = false
    for line in lines {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") && t.hasSuffix("]") {
            let sec = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
            skipSection = (sec == "gateway" || sec == "mesh")
            section = sec
            if !skipSection { out.append(line) }
            continue
        }
        if skipSection { continue }
        if section == "" {
            if t.isEmpty || t.hasPrefix("#") { out.append(line); continue }
            if let eq = t.firstIndex(of: "=") {
                let k = t[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                // 本地代理没有 TUN；其余顶层键（nodes/active/lanes/route 等）保留。
                if ["socks-listen", "tun-addr", "tun", "control", "mode"].contains(k) { continue }
            }
            out.append(line)
            continue
        }
        if section == "route" {
            let key = t.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: true)
                .first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
            if key == "default-lane" { continue }
            if key == "ipv6" {
                // socks mode has no adapter/tun-addr: "tunnel" would need an IPv6 tun-addr.
                out.append("ipv6 = \"block\"")
                continue
            }
        }
        out.append(line)
    }
    return out.joined(separator: "\n")
}

@MainActor
final class CoreManager: ObservableObject {
    static weak var shared: CoreManager?
    @Published var running = false
    @Published var activeNode = ""
    var lastRestartWant = ""
    @Published var coreVersion = ""
    @Published var rttText = "—"
    @Published var speedText = ""
    private var lastBytes: (up: Int64, down: Int64, at: Date)?
    @Published var busy = false
    @Published var message = ""
    @Published var panelReady = false
    @Published var reloadToken = 0

    @Published var selectedMode: String {
        didSet { UserDefaults.standard.set(selectedMode, forKey: "selectedMode") }
    }
    @Published var autoStartCore: Bool {
        didSet { UserDefaults.standard.set(autoStartCore, forKey: "autoStartCore") }
    }
    @Published var appearance: String {
        didSet {
            UserDefaults.standard.set(appearance, forKey: "appearance")
            applyAppearance()
        }
    }
    @Published var launchAtLogin: Bool = false

    let panelURL = URL(string: "http://127.0.0.1:9377/")!
    private var panelProcess: Process?
    private var timer: Timer?
    private var terminating = false
    private var restartingPanel = false

    func logApp(_ msg: String) {
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Yamabiko")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("app.log")
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(msg)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); if let d = line.data(using: .utf8) { h.write(d) }; try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Yamabiko")
    }
    private var logDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Yamabiko")
    }
    private var binDir: URL { supportDir.appendingPathComponent("bin") }
    private var coreBin: URL { binDir.appendingPathComponent("yamabiko") }
    private var panelBin: URL { binDir.appendingPathComponent("yamabiko-panel") }
    private var runner: URL { binDir.appendingPathComponent("run-core.sh") }
    var configPath: URL { supportDir.appendingPathComponent("yamabiko.toml") }
    private var socksConfigPath: URL { supportDir.appendingPathComponent("yamabiko-socks.toml") }
    var logPath: URL { logDir.appendingPathComponent("yamabiko.log") }
    private var panelLogPath: URL { logDir.appendingPathComponent("panel.log") }
    private var pidPath: URL { supportDir.appendingPathComponent("yamabiko.pid") }

    init() {
        selectedMode = UserDefaults.standard.string(forKey: "selectedMode") ?? "tun"
        autoStartCore = UserDefaults.standard.bool(forKey: "autoStartCore")
        appearance = UserDefaults.standard.string(forKey: "appearance") ?? "system"
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        CoreManager.shared = self
        applyAppearance()
        prepareFiles()
        logApp("app launched version=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") build=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?")")
        Task {
            await ensurePanel()
            await refreshStatus()
            if autoStartCore && !running {
                startCore()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshStatus()
            }
        }
    }

    // MARK: - Setup

    private func applyAppearance() {
        switch appearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    private func prepareFiles() {
        let fm = FileManager.default
        try? fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: logPath.path) { fm.createFile(atPath: logPath.path, contents: nil) }
        if !fm.fileExists(atPath: panelLogPath.path) { fm.createFile(atPath: panelLogPath.path, contents: nil) }

        // Install bundled binaries into Application Support so we can chmod
        // them without touching the signed app bundle.
        let items: [(String, String?, URL)] = [
            ("yamabiko", nil, coreBin),
            ("yamabiko-panel", nil, panelBin),
            ("run-core", "sh", runner),
        ]
        for (name, ext, dest) in items {
            guard let src = Bundle.main.url(forResource: name, withExtension: ext) else { continue }
            let srcData = try? Data(contentsOf: src)
            let dstData = try? Data(contentsOf: dest)
            if srcData != dstData {
                try? fm.removeItem(at: dest)
                try? fm.copyItem(at: src, to: dest)
            }
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
        }

        if !fm.fileExists(atPath: configPath.path),
           let example = Bundle.main.url(forResource: "yamabiko.example", withExtension: "toml") {
            try? fm.copyItem(at: example, to: configPath)
            message = "首次使用：已创建配置文件，请先在「设置」里打开配置，填写 password 和服务器地址（exits 或 nodes），保存后再启动。"
        }
    }

    private func configIsPlaceholder() -> Bool {
        guard let text = try? String(contentsOf: configPath, encoding: .utf8) else { return true }
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") { continue }
            if t.contains("tsubasa://") && !t.contains(".example") { return false }
        }
        return true
    }

    // MARK: - Panel

    func ensurePanel() async {
        // Kill any orphan panel from a previous version holding 9377.
        let kill = Process(); kill.executableURL = URL(fileURLWithPath: "/bin/sh")
        kill.arguments = ["-c", "lsof -ti tcp:9377 -sTCP:LISTEN | xargs kill 2>/dev/null; sleep 0.3"]
        try? kill.run(); kill.waitUntilExit()
        let proc = Process()
        proc.executableURL = panelBin
        proc.arguments = ["-listen", "127.0.0.1:9377", "-control", "127.0.0.1:9301", "-config", configPath.path]
        if let handle = try? FileHandle(forWritingTo: panelLogPath) {
            handle.seekToEndOfFile()
            proc.standardOutput = handle
            proc.standardError = handle
        }
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
            panelProcess = proc
            logApp("panel started pid=\(proc.processIdentifier)")
            proc.terminationHandler = { [weak self, weak proc] p in
                Task { @MainActor in
                    guard let self, let proc, self.panelProcess === proc, !self.terminating else { return }
                    self.panelProcess = nil
                    self.panelReady = false
                    self.logApp("panel exited unexpectedly status=\(p.terminationStatus) reason=\(p.terminationReason.rawValue)")
                    guard !self.restartingPanel else { return }
                    self.restartingPanel = true
                    self.message = "本地面板已退出，正在自动重启…"
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    await self.ensurePanel()
                    self.restartingPanel = false
                }
            }
        } catch {
            message = "本地面板启动失败：\(error.localizedDescription)"
            logApp("panel start failed: \(error.localizedDescription)")
            return
        }
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if await panelHealthy() {
                panelReady = true
                reloadToken += 1
                return
            }
        }
    }

    private func panelHealthy() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:9377/api/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return false }
        return true
    }

    func stopPanel() {
        panelProcess?.terminationHandler = nil
        panelProcess?.terminate()
        panelProcess = nil
        panelReady = false
    }

    func noteTerminate() {
        terminating = true
        logApp("app terminating")
    }

    // MARK: - Status

    static func rate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 { return String(format: "%.0fB/s", bytesPerSec) }
        if bytesPerSec < 1024 * 1024 { return String(format: "%.0fK/s", bytesPerSec / 1024) }
        return String(format: "%.1fM/s", bytesPerSec / 1024 / 1024)
    }

    func refreshStatus() async {
        // 313.71: ask the panel (which talks to the core's unix control socket)
        // so status works whether control is TCP+unix or unix only.
        guard let url = URL(string: "http://127.0.0.1:9377/api/status") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                running = false
                return
            }
            let status = try JSONDecoder().decode(CoreStatus.self, from: data)
            if status.offline == true {
                running = false
                activeNode = status.active ?? ""
                coreVersion = ""
                rttText = "—"
                speedText = ""
                lastBytes = nil
                return
            }
            running = true
            activeNode = status.active ?? ""
            coreVersion = status.version ?? ""
            let st = status.stats
            if let rtt = st?.rtt_ms, rtt > 0 {
                rttText = String(format: "%.0f ms", rtt)
            } else {
                rttText = "—"
            }
            let now = Date()
            if let up = st?.bytes_up, let down = st?.bytes_down {
                if let last = lastBytes {
                    let dt = max(now.timeIntervalSince(last.at), 0.1)
                    let upRate = Double(max(up - last.up, 0)) / dt
                    let downRate = Double(max(down - last.down, 0)) / dt
                    speedText = "↑\(Self.rate(upRate)) ↓\(Self.rate(downRate))"
                }
                lastBytes = (up, down, now)
            }
        } catch {
            running = false
            rttText = "—"
            speedText = ""
            lastBytes = nil
        }
    }

    var statusLine: String {
        if running {
            return activeNode.isEmpty ? "运行中" : "运行中 · \(activeNode)"
        }
        return "未运行"
    }

    // MARK: - Start / stop core

    func startCore() {
        guard !busy else { return }
        if running {
            message = "TsuBasa 已在运行，如需切换模式请先停止。"
            return
        }
        prepareFiles()
        if configIsPlaceholder() {
            message = "还不能启动：配置文件里仍是示例占位内容（main.example）。请填写 password 和真实服务器地址后保存，再启动。"
            openConfig()
            return
        }
        busy = true
        message = selectedMode == "tun" ? "正在启动 TUN 模式，需要管理员密码…" : "正在启动本地代理…"
        Task {
            await ensurePanel()
            let ok: Bool
            let detail: String
            if selectedMode == "tun" {
                (ok, detail) = await startTUN()
            } else {
                (ok, detail) = await startSOCKS()
            }
            busy = false
            try? await Task.sleep(nanoseconds: 800_000_000)
            await refreshStatus()
            if ok && running {
                message = selectedMode == "tun"
                    ? "已启动（TUN 全局模式）。当前节点：\(activeNode.isEmpty ? "—" : activeNode)"
                    : "已启动本地代理：SOCKS5 / HTTP 127.0.0.1:1080。"
                reloadToken += 1
            } else if ok {
                message = "核心进程已拉起但控制接口未响应，请查看日志。\(detail)"
            } else {
                message = "启动失败。\(detail) 日志：\(logPath.path)"
            }
        }
    }

    private var helperPath: String { "/Library/PrivilegedHelperTools/yamabiko-helper" }
    private var helperInstalled: Bool {
        FileManager.default.fileExists(atPath: helperPath)
            && FileManager.default.fileExists(atPath: "/etc/sudoers.d/yamabiko")
    }

    // One-time install: root-owned helper + passwordless sudo rule for it.
    // After this, TUN start/stop never asks for a password again.
    private func installHelper() async -> (Bool, String) {
        guard let src = Bundle.main.url(forResource: "yamabiko-helper", withExtension: nil) else {
            return (false, "应用包里缺少特权助手文件。")
        }
        let user = NSUserName()
        let cmd = "/bin/mkdir -p /Library/PrivilegedHelperTools && "
            + "/bin/cp \(shellQuote(src.path)) \(shellQuote(helperPath)) && "
            + "/usr/sbin/chown root:wheel \(shellQuote(helperPath)) && "
            + "/bin/chmod 755 \(shellQuote(helperPath)) && "
            + "/usr/bin/printf '%s\\n' \(shellQuote("\(user) ALL=(root) NOPASSWD: \(helperPath)")) > /etc/sudoers.d/yamabiko && "
            + "/usr/sbin/chown root:wheel /etc/sudoers.d/yamabiko && "
            + "/bin/chmod 440 /etc/sudoers.d/yamabiko && "
            + "/usr/sbin/visudo -c -f /etc/sudoers.d/yamabiko"
        return await runAdmin(cmd)
    }

    private func runHelper(_ action: String) async -> (Bool, String) {
        let helper = helperPath
        return await Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            proc.arguments = ["-n", helper, action]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            do {
                try proc.run()
                proc.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return (proc.terminationStatus == 0, out.trimmingCharacters(in: .whitespacesAndNewlines))
            } catch {
                return (false, error.localizedDescription)
            }
        }.value
    }

    private func startTUN() async -> (Bool, String) {
        // Passwordless via privileged helper; install/update it once
        // (one admin password) when missing or outdated.
        let bundled = Bundle.main.url(forResource: "yamabiko-helper", withExtension: nil)
            .flatMap { try? Data(contentsOf: $0) }
        let installed = try? Data(contentsOf: URL(fileURLWithPath: helperPath))
        if !helperInstalled || bundled != installed {
            message = "首次启动需安装特权助手，请输入管理员密码（仅此一次）…"
            let (ok, detail) = await installHelper()
            if !ok { return (false, "特权助手安装失败：\(detail)") }
        }
        message = "正在启动 TUN 模式…"
        return await runHelper("start")
    }

    private func setSystemProxy(_ on: Bool) {
        let cmd = on
          ? "for s in Wi-Fi Ethernet; do networksetup -setsocksfirewallproxy \"$s\" 127.0.0.1 1080 2>/dev/null; networksetup -setsocksfirewallproxystate \"$s\" on 2>/dev/null; networksetup -setwebproxy \"$s\" 127.0.0.1 1080 2>/dev/null; networksetup -setwebproxystate \"$s\" on 2>/dev/null; networksetup -setsecurewebproxy \"$s\" 127.0.0.1 1080 2>/dev/null; networksetup -setsecurewebproxystate \"$s\" on 2>/dev/null; done"
          : "for s in Wi-Fi Ethernet; do networksetup -setsocksfirewallproxystate \"$s\" off 2>/dev/null; networksetup -setwebproxystate \"$s\" off 2>/dev/null; networksetup -setsecurewebproxystate \"$s\" off 2>/dev/null; done"
        let proc = Process(); proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", cmd]; try? proc.run(); proc.waitUntilExit()
    }

    private func startSOCKS() async -> (Bool, String) {
        makeSocksConfig()
        setSystemProxy(true)
        let runnerPath = runner.path
        let args = [coreBin.path, socksConfigPath.path, logPath.path, pidPath.path]
        return await Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [runnerPath] + args
            do {
                try proc.run()
                proc.waitUntilExit()
                return (proc.terminationStatus == 0, "")
            } catch {
                return (false, error.localizedDescription)
            }
        }.value
    }

    private func makeSocksConfig() {
        guard let text = try? String(contentsOf: configPath, encoding: .utf8) else { return }
        let out = socksConfigText(text)
        try? out.write(to: socksConfigPath, atomically: true, encoding: .utf8)
    }

    func stopCore(completion: (() -> Void)? = nil) {
        setSystemProxy(false)
        guard !busy else { completion?(); return }
        busy = true
        message = "正在停止…"
        Task {
            if let url = URL(string: "http://127.0.0.1:9377/api/quit") {
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("1", forHTTPHeaderField: "X-Yamabiko-Panel")
                req.timeoutInterval = 5
                _ = try? await URLSession.shared.data(for: req)
            }
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 700_000_000)
                await refreshStatus()
                if !running { break }
            }
            if running {
                let kill = Process(); kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
                kill.arguments = ["-x", "yamabiko"]; try? kill.run(); kill.waitUntilExit()
                try? await Task.sleep(nanoseconds: 800_000_000)
                await refreshStatus()
            }
            if running {
                if helperInstalled {
                    _ = await runHelper("stop")
                } else {
                    _ = await runAdmin("/usr/bin/pkill -x yamabiko")
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
                await refreshStatus()
            }
            busy = false
            message = running ? "停止失败，进程仍在运行，请查看日志。" : "已停止 TsuBasa。"
            reloadToken += 1
            completion?()
        }
    }

    func restartCore() {
        if running {
            stopCore { [weak self] in
                Task { @MainActor in self?.startCore() }
            }
        } else {
            startCore()
        }
    }

    func quitApp() {
        terminating = true
        logApp("quit requested running=\(running)")
        if running {
            stopCore { [weak self] in
                Task { @MainActor in
                    self?.stopPanel()
                    CoreManager.terminateNow()
                }
            }
        } else {
            stopPanel()
            NSApp.terminate(nil)
        }
    }

    private static func terminateNow() {
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    private func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func runAdmin(_ command: String) async -> (Bool, String) {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"
        return await Task.detached {
            var error: NSDictionary?
            let script = NSAppleScript(source: source)
            let result = script?.executeAndReturnError(&error)
            if let error {
                let number = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
                if number == -128 {
                    return (false, "已取消（需要管理员密码）。")
                }
                let msg = (error[NSAppleScript.errorMessage] as? String) ?? "未知错误"
                return (false, msg)
            }
            return (true, result?.stringValue ?? "")
        }.value
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            message = "开机自启设置失败：\(error.localizedDescription)"
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    func openConfig() {
        prepareFiles()
        NSWorkspace.shared.open(configPath)
    }

    func openLog() {
        NSWorkspace.shared.open(logPath)
    }

    func openSupportFolder() {
        NSWorkspace.shared.open(supportDir)
    }
}
