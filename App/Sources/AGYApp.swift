// AGY for iOS — an unofficial launcher that runs the Antigravity CLI hub (`agy --hub`) inside a
// Linux VM powered by SwiptermKit (GPLv3, © nekohasekai). The app ships no Google software: the
// CLI is installed on the device by Google's official installer. Not affiliated with Google.
// Forked from DSH for iOS (https://github.com/nekoruki04/deepseek-harness-ios).
// This app is licensed under GPLv3; see LICENSE and NOTICE.md.
import SwiftUI

@main
struct AGYApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var language = LanguageSettings()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        JITSupport.enableUnsandboxedJITIfPossible()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(language)
                .environment(\.locale, language.language.resolved)
                .task { await model.start() }
                .onOpenURL { _ in
                    // agyios:// is only used to finish the system sign-in sheet.
                }
        }
        .onChange(of: scenePhase) { phase in
            model.scenePhaseChanged(phase)
        }
    }
}
