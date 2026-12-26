import SwiftUI

@main
struct TsuXrayApp: App {
    @StateObject private var state = AppState()
    @StateObject private var tunnel = TunnelManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .environmentObject(tunnel)
                .task {
                    await tunnel.load()
                }
        }
    }
}
