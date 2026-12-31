import SwiftUI
import WebKit

struct PanelWebView: NSViewRepresentable {
    let url: URL
    let reloadToken: Int

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.load(URLRequest(url: url))
        context.coordinator.lastToken = reloadToken
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastToken != reloadToken {
            context.coordinator.lastToken = reloadToken
            webView.load(URLRequest(url: url))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastToken = -1
    }
}

struct ContentView: View {
    @ObservedObject var manager: CoreManager

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            PanelWebView(url: manager.panelURL, reloadToken: manager.reloadToken)
                .frame(minWidth: 860, minHeight: 560)
        }
        .frame(minWidth: 980, minHeight: 680)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.title2)
                .foregroundStyle(manager.running ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("TsuBasa")
                    .font(.headline)
                Text(manager.statusLine + (manager.running ? " · RTT \(manager.rttText)" : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("", selection: $manager.selectedMode) {
                Text("TUN 全局").tag("tun")
                Text("本地代理").tag("socks")
            }
            .pickerStyle(.segmented)
            .frame(width: 210)
            .disabled(manager.running || manager.busy)

            if manager.running {
                Button(role: .destructive) {
                    manager.stopCore()
                } label: {
                    Label("停止", systemImage: "stop.fill")
                }
                .disabled(manager.busy)
                Button {
                    manager.restartCore()
                } label: {
                    Label("重启", systemImage: "arrow.clockwise")
                }
                .disabled(manager.busy)
            } else {
                Button {
                    manager.startCore()
                } label: {
                    Label(manager.selectedMode == "tun" ? "启动 TUN" : "启动代理",
                          systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(manager.busy)
            }

            if manager.busy {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                manager.reloadToken += 1
                Task { await manager.refreshStatus() }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .help("刷新面板")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
