import SwiftUI

@main
struct PauseFitDemoApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        #if os(macOS)
        .defaultSize(width: 560, height: 520)
        #endif
    }
}
