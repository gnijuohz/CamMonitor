import SwiftUI

@main
struct CamMonitorApp: App {
    @StateObject private var storeManager = StoreManager()

    var body: some Scene {
        WindowGroup {
            ContentView(storeManager: storeManager)
                .preferredColorScheme(.dark)
        }
    }
}
