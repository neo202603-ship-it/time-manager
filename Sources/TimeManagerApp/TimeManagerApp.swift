import SwiftUI
import AppKit

@main
struct TimeManagerApp: App {
    var body: some Scene {
        MenuBarExtra("시간관리", systemImage: "timer") {
            Text("추적 준비됨")
            Divider()
            Button("종료") { NSApplication.shared.terminate(nil) }
        }
        .menuBarExtraStyle(.window)
    }
}
