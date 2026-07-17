import SwiftUI

@main
struct TimeManagerApp: App {
    @StateObject private var model: AppModel

    init() {
        do {
            let liveModel = try AppModel.live
            _model = StateObject(wrappedValue: liveModel)
        } catch {
            fatalError("시간관리 데이터를 초기화하지 못했습니다: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        MenuBarExtra("시간관리", systemImage: "timer") {
            MenuBarView(model: model)
        }
        .menuBarExtraStyle(.window)

        WindowGroup(id: "details") {
            DetailView(model: model)
        }
        .defaultSize(width: 900, height: 620)

        Settings {
            SettingsView(model: model)
        }
    }
}
