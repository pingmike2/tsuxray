import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let w = sender.windows.first(where: { $0.title == "TsuBasa" }) {
            w.makeKeyAndOrderFront(nil)
            return false
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Cmd+Q bypasses quitApp(); never leave an orphan panel serving a
        // stale UI to the next launch.
        MainActor.assumeIsolated {
            CoreManager.shared?.noteTerminate()
            CoreManager.shared?.stopPanel()
        }
    }
}

struct MenuContent: View {
    @ObservedObject var manager: CoreManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(manager.statusLine + (manager.running ? " · RTT \(manager.rttText)" : ""))
        if manager.running && !manager.speedText.isEmpty {
            Text("速度 " + manager.speedText)
        }
        Divider()
        Button("打开主窗口") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        if manager.running {
            Button("重启核心") { manager.restartCore() }
                .disabled(manager.busy)
            Button("停止核心（断开代理）") { manager.stopCore() }
                .disabled(manager.busy)
        } else {
            Button("启动 TUN 全局模式") {
                manager.selectedMode = "tun"
                manager.startCore()
            }
            .disabled(manager.busy)
            Button("启动本地代理（SOCKS5 1080）") {
                manager.selectedMode = "socks"
                manager.startCore()
            }
            .disabled(manager.busy)
        }
        Divider()
        SettingsLink {
            Text("设置…")
        }
        Button("打开配置文件") { manager.openConfig() }
        Button("查看日志") { manager.openLog() }
        Button("打开数据文件夹") { manager.openSupportFolder() }
        Divider()
        Button("退出 TsuBasa") { manager.quitApp() }
    }
}

@main
struct YamabikoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var manager = CoreManager()

    var body: some Scene {
        Window("TsuBasa", id: "main") {
            ContentView(manager: manager)
        }
        .defaultSize(width: 1180, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            MenuContent(manager: manager)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: manager.running
                      ? "antenna.radiowaves.left.and.right.circle.fill"
                      : "antenna.radiowaves.left.and.right.circle")
                if manager.running && !manager.speedText.isEmpty {
                    Text(manager.speedText)
                        .font(.system(size: 11, design: .monospaced))
                }
            }
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(manager: manager)
        }
    }
}
