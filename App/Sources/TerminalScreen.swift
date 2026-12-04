import SwiftUI
import SwiptermKit
import WebKit

/// A root shell inside the Linux VM, rendered with xterm.js (MIT) in a local WKWebView.
struct TerminalScreen: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = TerminalSession()

    var body: some View {
        NavigationStack {
            XtermView(session: session)
                .ignoresSafeArea()
                .background(Color(red: 21/255, green: 21/255, blue: 23/255))
                .navigationTitle("Terminal")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Close") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .navigationBarLeading) {
                        Button("Esc") { session.send("\u{1B}") }
                        Button("Tab") { session.send("\t") }
                        Button("^C") { session.send("\u{03}") }
                    }
                }
        }
        .presentationDragIndicator(.visible)
        .onAppear {
            session.model = model
            session.startIfPossible()
        }
        .onDisappear { session.close() }
    }
}

@MainActor
final class TerminalSession: NSObject, ObservableObject, WKScriptMessageHandler {
    weak var model: AppModel?
    weak var webView: WKWebView?
    private var terminal: LinuxTerminal?
    private var process: LinuxProcess?
    private var starting = false
    private var closed = false
    private var pendingSize: LinuxTerminal.Size?
    private var pageReadySize: LinuxTerminal.Size?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            pageReadySize = Self.size(from: body)
            startIfPossible()
        case "resize":
            let size = Self.size(from: body)
            if let terminal {
                terminal.resize(size)
            } else {
                pendingSize = size
            }
        case "input":
            if let text = body["data"] as? String {
                send(text)
            }
        case "binary":
            if let text = body["data"] as? String {
                let bytes = Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
                write(bytes)
            }
        default:
            break
        }
    }

    private static func size(from body: [String: Any]) -> LinuxTerminal.Size {
        let cols = (body["cols"] as? NSNumber)?.intValue ?? 80
        let rows = (body["rows"] as? NSNumber)?.intValue ?? 24
        return LinuxTerminal.Size(columns: UInt16(clamping: max(cols, 2)), rows: UInt16(clamping: max(rows, 2)))
    }

    func send(_ text: String) {
        write(Data(text.utf8))
    }

    private func write(_ data: Data) {
        guard let terminal else { return }
        Task {
            await terminal.write(data)
        }
    }

    /// Starts the shell once both the xterm page has reported its size and the model is attached.
    func startIfPossible() {
        guard let size = pageReadySize, let model else { return }
        start(size: size, model: model)
    }

    private func start(size: LinuxTerminal.Size, model: AppModel) {
        guard terminal == nil, !starting, !closed else { return }
        starting = true
        Task {
            defer { starting = false }
            do {
                let (terminal, process) = try await model.openShell(columns: size.columns, rows: size.rows)
                if closed {
                    terminal.close()
                    return
                }
                self.terminal = terminal
                self.process = process
                if let pending = pendingSize {
                    terminal.resize(pending)
                }
                Task.detached { [weak self] in
                    for await chunk in terminal.output {
                        await self?.output(chunk)
                    }
                    await self?.output(Data(("\r\n" + L10n.text("[process exited]") + "\r\n").utf8))
                }
            } catch {
                output(Data((L10n.format("Failed to open shell: %@", error.localizedDescription) + "\r\n").utf8))
            }
        }
    }

    func output(_ data: Data) {
        guard let webView else { return }
        let encoded = data.base64EncodedString()
        webView.evaluateJavaScript("window.dshWrite('\(encoded)')", completionHandler: nil)
    }

    func close() {
        closed = true
        terminal?.close()
        terminal = nil
        process = nil
    }
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: TerminalSession?

    init(_ target: TerminalSession) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            target?.userContentController(userContentController, didReceive: message)
        }
    }
}

struct XtermView: UIViewRepresentable {
    let session: TerminalSession

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(WeakMessageHandler(session), name: "dsh")
        configuration.ignoresViewportScaleLimits = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        WebViewChrome.configure(webView, zoomLock: context.coordinator.zoomLock)
        webView.backgroundColor = WebViewChrome.darkBackground
        webView.scrollView.backgroundColor = WebViewChrome.darkBackground
        webView.scrollView.isScrollEnabled = false
        session.webView = webView
        if let directory = Bundle.main.url(forResource: "terminal", withExtension: nil) {
            webView.loadFileURL(directory.appendingPathComponent("index.html"), allowingReadAccessTo: directory)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        WebViewChrome.disableDoubleTapZoom(on: webView.scrollView)
    }

    final class Coordinator {
        let zoomLock = ZoomLockDelegate()
    }
}
