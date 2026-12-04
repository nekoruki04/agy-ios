import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            switch model.phase {
            case let .ready(url):
                WebAppView(url: url)
                    .ignoresSafeArea(.container, edges: .bottom)
            default:
                SetupView()
            }
            DraggableMenuButton()
        }
        .sheet(isPresented: $model.showTerminal) {
            TerminalScreen()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showLog) {
            LogScreen()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsScreen()
                .environmentObject(model)
        }
    }
}

/// The floating menu button can be dragged anywhere so it never hides part of the web UI.
struct DraggableMenuButton: View {
    @AppStorage("menuOffsetX") private var storedX: Double = -8
    @AppStorage("menuOffsetY") private var storedY: Double = 2
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        ControlMenu()
            .opacity(0.85)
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

/// Small floating menu for the native pieces that the desktop shell provides outside the web UI.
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
                Label("Linux / dsh log", systemImage: "doc.plaintext")
            }
            Button {
                model.restartServer()
            } label: {
                Label("Restart dsh", systemImage: "arrow.clockwise")
            }
            .disabled(model.runtime == nil)
            Button {
                model.showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 22))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .padding(6)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("DSH menu")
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
            Text("DeepSeek Harness")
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
                    Text("Downloading Linux image \(format(received)) / \(format(total))")
                } else {
                    ProgressView()
                    Text("Downloading Linux image \(format(received))")
                }
                Text("First launch only. Keep the app open.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case let .extracting(fraction):
            VStack(spacing: 8) {
                ProgressView(value: fraction)
                Text("Installing Linux image \(Int(fraction * 100))%")
            }
        case .booting:
            ProgressView("Starting Linux…")
        case .startingServer:
            ProgressView("Starting DeepSeek Harness…")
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
        NavigationView {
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
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        UIPasteboard.general.string = model.log
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct SettingsScreen: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rootfsURL") private var rootfsURL = ""
    @State private var confirmReset = false

    var body: some View {
        NavigationView {
            Form {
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
                    LabeledContent("Image installed", value: model.isImageInstalled ? "Yes" : "No")
                    LabeledContent("Web port", value: String(Config.webPort))
                }
                Section("About") {
                    Text("Unofficial iOS port of DeepSeek Harness (MIT, © DeepSeek). Linux engine: SwiptermKit (GPLv3, © nekohasekai). This app is free software under GPLv3.")
                        .font(.footnote)
                    Link("Source code", destination: URL(string: "https://github.com/nekoruki04/deepseek-harness-ios")!)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Delete the Linux image and all files inside it?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Delete and reinstall", role: .destructive) {
                    dismiss()
                    model.resetImage()
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
