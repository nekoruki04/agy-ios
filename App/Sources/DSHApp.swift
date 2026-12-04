// DSH for iOS — runs DeepSeek Harness (MIT, © DeepSeek) inside a Linux VM powered by
// SwiptermKit (GPLv3, © nekohasekai). This app is licensed under GPLv3; see LICENSE and NOTICE.md.
import SwiftUI

@main
struct DSHApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        JITSupport.enableUnsandboxedJITIfPossible()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await model.start() }
        }
        .onChange(of: scenePhase) { phase in
            model.scenePhaseChanged(phase)
        }
    }
}
