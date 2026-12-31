import SwiftUI

struct SettingsView: View {
    @ObservedObject var manager: CoreManager

    var body: some View {
        Form {
            Section("通用") {
                Toggle("开机自动启动 TsuBasa", isOn: Binding(
                    get: { manager.launchAtLogin },
                    set: { manager.setLaunchAtLogin($0) }
                ))
                Toggle("打开应用时自动启动核心", isOn: $manager.autoStartCore)
                Picker("默认模式", selection: $manager.selectedMode) {
                    Text("TUN 全局模式（需要管理员密码）").tag("tun")
                    Text("本地代理 SOCKS5 / HTTP 127.0.0.1:1080").tag("socks")
                }
                Picker("外观", selection: $manager.appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                Text("关闭主窗口后，TsuBasa 会保留在菜单栏继续运行；从菜单栏图标可以启停核心或退出。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("核心与配置") {
                Text("节点、订阅、规则、传输方式、DNS、MTU 等核心设置在主窗口左侧的「代理 / 订阅 / 规则 / 设置」页面中修改，保存后重启核心生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("打开配置文件") { manager.openConfig() }
                    Button("查看日志") { manager.openLog() }
                    Button("打开数据文件夹") { manager.openSupportFolder() }
                }
                LabeledContent("配置文件", value: "~/Library/Application Support/Yamabiko/yamabiko.toml")
                LabeledContent("日志", value: "~/Library/Logs/Yamabiko/yamabiko.log")
                LabeledContent("本地面板", value: "http://127.0.0.1:9377")
                LabeledContent("控制接口", value: "http://127.0.0.1:9301")
            }

            Section("关于") {
                LabeledContent("应用版本", value: Bundle.main.appVersion)
                LabeledContent("核心版本", value: manager.coreVersion.isEmpty ? "未运行" : manager.coreVersion)
                LabeledContent("当前状态", value: manager.statusLine)
                Text("本机自构建版本，未经 Apple 公证。TUN 模式需要管理员权限创建 utun 网卡并设置路由与 DNS，停止时自动恢复；macOS 不支持按应用路由。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 560)
    }
}

private extension Bundle {
    /// Read the version from Info.plist so the About panel never drifts from the bundle.
    var appVersion: String {
        let short = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}
