import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var language: LanguageSettings
    @State private var showAppMenu = false

    private var sheetVisible: Bool {
        model.showTerminal || model.showLog || model.showSettings
    }

    var body: some View {
        ZStack {
            switch model.phase {
            case let .ready(url):
                WebAppView(
                    url: url,
                    onAppMenu: { showAppMenu = true },
                    onSignIn: { model.openSignIn($0) },
                    localeBootstrap: language.language.webBootstrap
                )
                .ignoresSafeArea()
            default:
                SetupView()
            }

            if language.showOverflowButton && !sheetVisible {
                DraggableMenuButton()
                    .padding(.trailing, 12)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .background(MenuGestureCatcher(enabled: !sheetVisible) { showAppMenu = true })
        .authHandoff()
        .confirmationDialog("Antigravity menu", isPresented: $showAppMenu, titleVisibility: .visible) {
            Button("Terminal") { model.showTerminal = true }
                .disabled(model.runtime == nil)
            Button("Linux / agy log") { model.showLog = true }
            Button("Open in Files") { WorkspaceFiles.openInFiles() }
            Button("Import files…") { importFiles() }
            Button("Restart agy") { model.restartServer() }
                .disabled(model.runtime == nil)
            Button("Sign in with a code") {
                Task {
                    if let url = await model.switchToCodeSignIn() {
                        model.pendingAuthURL = url
                    } else {
                        model.showLog = true
                    }
                }
            }
            .disabled(model.runtime == nil)
            Button("Settings") { model.showSettings = true }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $model.showTerminal) {
            TerminalScreen()
                .environmentObject(model)
                .environment(\.locale, language.language.resolved)
        }
        .sheet(isPresented: $model.showLog) {
            LogScreen()
                .environmentObject(model)
                .environment(\.locale, language.language.resolved)
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsScreen()
                .environmentObject(model)
                .environmentObject(language)
                .environment(\.locale, language.language.resolved)
        }
        .alert("How to open the menu", isPresented: hintBinding) {
            Button("Got it", role: .cancel) {
                language.didShowGestureHint = true
            }
        } message: {
            Text("Swipe down with three fingers, or press and hold with two fingers, to open Terminal, logs, and Settings.")
        }
    }

    private func importFiles() {
        // Let the confirmation dialog finish dismissing before presenting the picker.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            WorkspaceImportPicker.shared.present { urls in
                Task { _ = await WorkspaceFiles.importItems(urls) }
            }
        }
    }

    private var hintBinding: Binding<Bool> {
        Binding(
            get: { !language.didShowGestureHint },
            set: { if !$0 { language.didShowGestureHint = true } }
        )
    }
}

/// Adds a three-finger swipe down and a two-finger long-press on the window,
/// recognized simultaneously with the WKWebView's own gestures.
struct MenuGestureCatcher: UIViewControllerRepresentable {
    var enabled: Bool
    var onMenu: () -> Void

    func makeUIViewController(context: Context) -> MenuGestureController {
        let controller = MenuGestureController()
        controller.onMenu = onMenu
        controller.enabled = enabled
        return controller
    }

    func updateUIViewController(_ controller: MenuGestureController, context: Context) {
        controller.onMenu = onMenu
        controller.enabled = enabled
    }
}

final class MenuGestureController: UIViewController, UIGestureRecognizerDelegate {
    var onMenu: () -> Void = {}
    var enabled = true
    private var attached = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attach(to: view.window ?? view)
    }

    private func attach(to host: UIView) {
        guard !attached else { return }
        attached = true
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear

        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(fire))
        swipe.numberOfTouchesRequired = 3
        swipe.direction = .down
        swipe.delegate = self
        swipe.cancelsTouchesInView = false
        host.addGestureRecognizer(swipe)

        let press = UILongPressGestureRecognizer(target: self, action: #selector(firePress(_:)))
        press.numberOfTouchesRequired = 2
        press.minimumPressDuration = 0.5
        press.allowableMovement = 16
        press.delegate = self
        press.cancelsTouchesInView = false
        host.addGestureRecognizer(press)
    }

    @objc private func fire() {
        guard enabled else { return }
        onMenu()
    }

    @objc private func firePress(_ recognizer: UILongPressGestureRecognizer) {
        guard enabled, recognizer.state == .began else { return }
        onMenu()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// Optional overflow button (off by default). Lives in the bottom-right, above the home indicator.
struct DraggableMenuButton: View {
    @AppStorage("overflowOffsetX") private var storedX: Double = 0
    @AppStorage("overflowOffsetY") private var storedY: Double = 0
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        ControlMenu()
            .opacity(0.9)
            .offset(x: storedX + drag.width, y: storedY + drag.height)
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .updating($drag) { value, state, _ in
                        state = value.translation
                    }
                    .onEnded { value in
                        storedX += value.translation.width
                        storedY += value.translation.height
                    }
            )
    }
}

struct ControlMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Menu {
            Button {
                model.showTerminal = true
            } label: {
                Label("Terminal", systemImage: "terminal")
            }
            .disabled(model.runtime == nil)
            Button {
                model.showLog = true
            } label: {
                Label("Linux / agy log", systemImage: "doc.plaintext")
            }
            Button {
                model.restartServer()
            } label: {
                Label("Restart agy", systemImage: "arrow.clockwise")
            }
            .disabled(model.runtime == nil)
            Button {
                model.showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 28))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .padding(10)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Antigravity menu")
    }
}

struct SetupView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            Text("Antigravity")
                .font(.title2.weight(.semibold))
            status
                .frame(maxWidth: 360)
            Spacer()
            Text(lastLogLine)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .padding(.horizontal)
            Button("Show log") { model.showLog = true }
                .font(.footnote)
                .padding(.bottom)
        }
        .padding()
    }

    private var lastLogLine: String {
        let lines = ServerOutput.stripANSI(model.log).split(whereSeparator: \.isNewline)
        return lines.last.map(String.init) ?? ""
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .idle:
            ProgressView("Preparing…")
        case let .downloading(received, total):
            VStack(spacing: 8) {
                if let total, total > 0 {
                    ProgressView(value: Double(received), total: Double(total))
                    Text(L10n.format("Downloading Linux image %@ / %@", format(received), format(total)))
                } else {
                    ProgressView()
                    Text(L10n.format("Downloading Linux image %@", format(received)))
                }
                Text("First launch only. Keep the app open.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case let .extracting(fraction):
            VStack(spacing: 8) {
                ProgressView(value: fraction)
                Text(L10n.format("Installing Linux image %d%%", Int(fraction * 100)))
            }
        case .booting:
            ProgressView("Starting Linux…")
        case .preparingFiles:
            ProgressView("Preparing files…")
        case .installingAgy:
            VStack(spacing: 8) {
                ProgressView()
                Text("Installing the Antigravity CLI with Google's official installer…")
                    .multilineTextAlignment(.center)
                Text("First launch only (about 100 MB). Keep the app open.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .startingServer:
            ProgressView("Starting agy…")
        case .ready:
            ProgressView()
        case let .failed(message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                Text(message)
                    .multilineTextAlignment(.center)
                Button("Retry") { model.retry() }
                    .buttonStyle(.borderedProminent)
                if model.runtime != nil {
                    Button("Open Terminal") { model.showTerminal = true }
                }
            }
        }
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct LogScreen: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(ServerOutput.stripANSI(model.log))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    Color.clear.frame(height: 1).id("bottom")
                }
                .onAppear { proxy.scrollTo("bottom") }
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        UIPasteboard.general.string = model.log
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .accessibilityLabel("Copy")
                }
            }
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(false)
    }
}

struct SettingsScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var language: LanguageSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rootfsURL") private var rootfsURL = ""
    @AppStorage("codeSignIn") private var codeSignIn = false
    @AppStorage("debugOverlay") private var debugOverlay = false
    @State private var apiKey = AgySettings.geminiAPIKey ?? ""
    @State private var confirmReset = false
    @State private var importMessage: String?

    private var filesStatusText: String {
        switch model.workspaceStatus {
        case .shared:
            L10n.text("The Linux workspace (/root/workspace) is shared with the Files app: On My iPhone › Antigravity › workspace. Agent scratch files (for example a generated .ipa) appear under scratch, and files you download from the hub are saved to Downloads and offered in the share sheet (Save to Files, AirDrop, Open in…). These folders stay when you reinstall the Linux image.")
        case .pending, .migrating:
            L10n.text("The workspace folder is being prepared.")
        case let .unavailable(reason):
            L10n.format("The workspace could not be shared with Files (%@). It stays inside the Linux image.", reason)
        }
    }

    private func importFiles() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            WorkspaceImportPicker.shared.present { urls in
                Task {
                    let result = await WorkspaceFiles.importItems(urls)
                    importMessage = result.failed == 0
                        ? L10n.format("Imported %d item(s) into the workspace.", result.copied)
                        : L10n.format("Imported %d item(s); %d failed.", result.copied, result.failed)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Language") {
                    Picker("Language", selection: $language.language) {
                        ForEach(AppLanguage.allCases) { option in
                            Text(LocalizedStringKey(option.titleKey)).tag(option)
                        }
                    }
                    Text("Applies to AGY's own screens and menus. The Antigravity UI uses its own language settings.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Files") {
                    Button {
                        WorkspaceFiles.openInFiles()
                    } label: {
                        Label("Open in Files", systemImage: "folder")
                    }
                    Button {
                        importFiles()
                    } label: {
                        Label("Import files…", systemImage: "square.and.arrow.down")
                    }
                    if let importMessage {
                        Text(importMessage).font(.footnote)
                    }
                    Text(filesStatusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Menu") {
                    Toggle("Show ⋯ button", isOn: $language.showOverflowButton)
                    Text("The button is hidden by default. Swipe down with three fingers, or press and hold with two fingers, to open the menu.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Display") {
                    Toggle("Layout debug overlay", isOn: $debugOverlay)
                    Text("Shows window and visual-viewport sizes, safe-area insets and the hub's header and composer positions on top of the Antigravity screen, with red lines at the safe-area edges. Turn it on and send a screenshot if the layout looks wrong.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Sign-in") {
                    Toggle("Use code sign-in", isOn: $codeSignIn)
                    Text("Google sign-in opens in a system sheet (Google does not allow sign-in inside the app's web view). If the automatic return fails, turn this on: Google shows a code you paste into AGY. Restart agy to apply.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    SecureField("Gemini API key (optional)", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { AgySettings.geminiAPIKey = apiKey }
                    Text("Stored in the iOS Keychain and passed to agy as GEMINI_API_KEY. agy's hub may ignore API-key mode and still ask for Google sign-in.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Save and restart agy") {
                        AgySettings.geminiAPIKey = apiKey
                        dismiss()
                        model.restartServer()
                    }
                    .disabled(model.runtime == nil)
                }
                Section("Antigravity CLI") {
                    Text("AGY does not include Google software. On first launch it runs Google's official installer inside Linux; by using it you accept Google's Antigravity terms.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Link("Google Antigravity terms", destination: URL(string: "https://antigravity.google/terms")!)
                    Button("Reinstall / update agy") {
                        dismiss()
                        model.reinstallAgy()
                    }
                    .disabled(model.runtime == nil)
                }
                Section("Linux image") {
                    TextField(Config.defaultRootfsURL.absoluteString, text: $rootfsURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    Text("Leave empty to use the default image built by this project's CI.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Re-download and reinstall image", role: .destructive) {
                        confirmReset = true
                    }
                }
                Section("Runtime") {
                    LabeledContent("JIT", value: JITSupport.statusDescription)
                    LabeledContent("Image installed", value: model.isImageInstalled ? L10n.text("Yes") : L10n.text("No"))
                    LabeledContent("Hub port", value: String(Config.hubPort))
                }
                Section("About") {
                    Text("Unofficial launcher for the Antigravity CLI hub. Not affiliated with or endorsed by Google. Linux engine: SwiptermKit (GPLv3, © nekohasekai). Based on DSH for iOS. This app is free software under GPLv3.")
                        .font(.footnote)
                    Link("Source code", destination: Config.sourceURL)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .confirmationDialog("Delete the Linux image and all files inside it?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Delete and reinstall", role: .destructive) {
                    dismiss()
                    model.resetImage()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The Linux disk is deleted. Your Files app workspace (On My iPhone › Antigravity › workspace) is kept.")
            }
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(false)
    }
}
