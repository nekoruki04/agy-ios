import Foundation
import Security
import SwiftUI
import SwiptermKernel
import SwiptermKit

/// Owns the Linux VM lifecycle: first-launch image download → root disk build → boot →
/// `agy-ios-start` inside the guest (installs the Antigravity CLI with Google's official
/// installer on first run, then `agy --hub`) → hand the tokenized hub URL to the WebView.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(received: Int64, total: Int64?)
        case extracting(Double)
        case booting
        case preparingFiles
        case installingAgy
        case startingServer
        case ready(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var log = ""
    @Published var showTerminal = false
    @Published var showLog = false
    @Published var showSettings = false
    @Published private(set) var workspaceStatus: WorkspaceFiles.Status = .pending
    /// A sign-in URL agy asked us to open (`ANTIGRAVITY_OPEN_URL:` / `$BROWSER`).
    @Published var pendingAuthURL: URL?
    @Published private(set) var forwardedAuthPorts: Set<UInt16> = []

    @Published private(set) var runtime: LinuxRuntime?
    private var serverProcess: LinuxProcess?
    private var serverTerminal: LinuxTerminal?
    private var serverGeneration = 0
    private var started = false
    private var running = false
    private var reinstallOnNextStart = false
    private var fallbackHubURL: URL?
    /// Per-launch CSRF token for the hub's local RPCs (same mechanism the official
    /// Antigravity extension uses via `ANTIGRAVITY_SERVER_CSRF_TOKEN`).
    private var csrfToken = AppModel.randomToken()

    private static let maxLogLength = 200_000

    // MARK: Lifecycle

    func start() async {
        guard !started else { return }
        started = true
        await run()
    }

    func retry() {
        Task { await run() }
    }

    private func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        do {
            try await ensureImage()
            try await bootIfNeeded()
            try await startServer()
        } catch is CancellationError {
            phase = .failed(L10n.text("Cancelled"))
        } catch {
            appendLog("\n[agy-ios] ERROR: \(error.localizedDescription)\n")
            phase = .failed(error.localizedDescription)
        }
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        guard let runtime else { return }
        switch scenePhase {
        case .background:
            runtime.suspend()
        case .active:
            runtime.resume()
        default:
            break
        }
    }

    // MARK: Root image

    var isImageInstalled: Bool {
        LinuxRootImage.isInstalled(at: Paths.rootImage)
    }

    private func ensureImage() async throws {
        let root = Paths.rootImage
        if LinuxRootImage.isInstalled(at: root) {
            return
        }
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        try fm.createDirectory(at: Paths.downloads, withIntermediateDirectories: true)
        let archive = Paths.downloads.appendingPathComponent("rootfs.tar.gz")
        if !fm.fileExists(atPath: archive.path) {
            let partial = archive.appendingPathExtension("partial")
            try? fm.removeItem(at: partial)
            let url = Config.rootfsURL
            phase = .downloading(received: 0, total: nil)
            appendLog("[agy-ios] Downloading Linux image: \(url.absoluteString)\n")
            let response = try await HTTPClient.download(from: url, to: partial) { [weak self] written, total in
                Task { @MainActor in
                    self?.phase = .downloading(received: written, total: total)
                }
            }
            guard (200 ..< 300).contains(response.statusCode) else {
                try? fm.removeItem(at: partial)
                throw AppError.http(response.statusCode)
            }
            try fm.moveItem(at: partial, to: archive)
        }
        phase = .extracting(0)
        appendLog("[agy-ios] Building root disk…\n")
        do {
            let builder = try LinuxRootImageBuilder(root: root)
            try await builder.add(.archive(at: archive)) { [weak self] fraction in
                Task { @MainActor in
                    self?.phase = .extracting(fraction)
                }
            }
            try await builder.finish()
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
        try? fm.removeItem(at: archive)
        appendLog("[agy-ios] Root disk ready.\n")
    }

    /// Deletes the installed Linux image (and any partial download) so it is fetched again.
    func resetImage() {
        shutdown()
        try? FileManager.default.removeItem(at: Paths.rootImage)
        try? FileManager.default.removeItem(at: Paths.downloads)
        phase = .idle
        log = ""
        retry()
    }

    // MARK: VM

    private func bootIfNeeded() async throws {
        if runtime != nil {
            return
        }
        phase = .booting
        appendLog("[agy-ios] Booting Linux (JIT: \(LinuxRuntime.isJITPrepared ? "on" : "off"))…\n")
        forwardedAuthPorts = []
        let configuration = LinuxRuntime.Configuration(
            root: Paths.rootImage,
            kernel: .native(.swipterm),
            hostname: Config.hostname,
            forwarding: [LinuxPort(.tcp, Config.hubPort): true],
            consoleOutput: { [weak self] data in
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor in
                    self?.appendLog(text)
                }
            },
            haltHandler: { [weak self] reason in
                Task { @MainActor in
                    self?.runtimeHalted(reason)
                }
            }
        )
        let booted = try await LinuxRuntime.boot(configuration) { runtime in
            try await runtime.fileSystem.writeFile(
                "/etc/hostname",
                contents: Data("\(Config.hostname)\n".utf8),
                permissions: 0o644
            )
        }
        runtime = booted
        try await booted.waitReady(timeout: 15 * 60)
        appendLog("[agy-ios] Linux is ready.\n")
        // Mount Documents/workspace at /root/workspace (agy-ios-start cds there) before the hub starts.
        let status = await WorkspaceFiles.attach(
            to: booted,
            log: { [weak self] text in Task { @MainActor in self?.appendLog(text) } },
            progress: { [weak self] status in
                Task { @MainActor in
                    self?.workspaceStatus = status
                    if status == .migrating { self?.phase = .preparingFiles }
                }
            }
        )
        workspaceStatus = status
        // Scratch only (not the rest of ~/.gemini). Independent of the workspace mount.
        _ = await WorkspaceFiles.attachScratch(
            to: booted,
            log: { [weak self] text in Task { @MainActor in self?.appendLog(text) } },
            progress: { [weak self] status in
                Task { @MainActor in
                    if status == .migrating { self?.phase = .preparingFiles }
                }
            }
        )
    }

    private func runtimeHalted(_ reason: LinuxRuntime.HaltReason) {
        appendLog("\n[agy-ios] Linux halted: \(reason)\n")
        runtime = nil
        serverProcess = nil
        serverTerminal = nil
        forwardedAuthPorts = []
        if case .ready = phase {
            phase = .failed(L10n.text("Linux halted"))
        }
    }

    func shutdown() {
        serverTerminal?.close()
        serverTerminal = nil
        serverProcess = nil
        if let runtime {
            self.runtime = nil
            Task.detached {
                runtime.shutdown()
            }
        }
    }

    // MARK: agy hub

    private func startServer() async throws {
        guard let runtime else {
            throw AppError.notRunning
        }
        phase = .startingServer
        serverGeneration += 1
        let generation = serverGeneration
        csrfToken = Self.randomToken()
        fallbackHubURL = nil
        let reinstall = reinstallOnNextStart
        reinstallOnNextStart = false
        appendLog("[agy-ios] Starting agy-ios-start\(reinstall ? " (reinstall)" : "")…\n")
        let terminal = try runtime.makeTerminal(size: LinuxTerminal.Size(columns: 400, rows: 50))
        var environment: [String: String] = [
            "PATH": Config.guestPath,
            "HOME": "/root",
            "LANG": "C.UTF-8",
            "TERM": "dumb",
            "NO_COLOR": "1",
            "TZ": TimeZone.current.identifier,
            "AGY_IOS_PORT": String(Config.hubPort),
            "ANTIGRAVITY_SERVER_CSRF_TOKEN": csrfToken,
        ]
        if reinstall { environment["AGY_IOS_REINSTALL"] = "1" }
        if AgySettings.codeSignIn { environment["AGY_IOS_OOB"] = "1" }
        if let key = AgySettings.geminiAPIKey, !key.isEmpty {
            environment["GEMINI_API_KEY"] = key
            environment["AGY_IOS_API_KEY_MODE"] = "1"
        }
        let process: LinuxProcess
        do {
            process = try await runtime.spawn(LinuxProcess.Configuration(
                executablePath: Config.serverCommand,
                arguments: [],
                environment: environment,
                workingDirectory: "/root",
                standardInput: .terminal(terminal),
                standardOutput: .terminal(terminal),
                standardError: .terminal(terminal)
            ))
        } catch {
            terminal.close()
            throw error
        }
        serverTerminal = terminal
        serverProcess = process

        Task.detached { [weak self] in
            var pending = ""
            var announced = false
            for await chunk in terminal.output {
                let text = String(decoding: chunk, as: UTF8.self)
                await self?.appendLog(text)
                pending += text
                // Process complete lines; keep the partial tail for the next chunk.
                guard let lastNewline = pending.lastIndex(where: \.isNewline) else {
                    if pending.count > 64_000 { pending = String(pending.suffix(8_000)) }
                    continue
                }
                let complete = String(pending[..<lastNewline])
                pending = String(pending[pending.index(after: lastNewline)...])
                for rawLine in complete.split(whereSeparator: \.isNewline) {
                    let line = ServerOutput.stripANSI(String(rawLine))
                    if let authURL = ServerOutput.authURL(in: line) {
                        await self?.authRequested(authURL, generation: generation)
                        continue
                    }
                    if line.contains("[agy-ios] phase: install") {
                        await self?.installing(generation: generation)
                    }
                    if !announced, let url = ServerOutput.hubURL(in: line) {
                        if ServerOutput.hasLaunchToken(url) {
                            announced = true
                            await self?.serverReady(url, generation: generation)
                        } else {
                            await self?.untokenizedHubURL(url, generation: generation)
                        }
                    }
                }
            }
        }
        Task.detached { [weak self] in
            let termination = await process.termination
            await self?.serverExited(termination, generation: generation)
        }
    }

    private func installing(generation: Int) {
        guard generation == serverGeneration else { return }
        phase = .installingAgy
    }

    /// A plain hub address (no `#t=`) is used only if no tokenized one follows soon.
    private func untokenizedHubURL(_ url: URL, generation: Int) {
        guard generation == serverGeneration, fallbackHubURL == nil else { return }
        fallbackHubURL = url
        Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard generation == serverGeneration, let fallback = fallbackHubURL else { return }
            if case .ready = phase { return }
            if case .failed = phase { return }
            appendLog("[agy-ios] No tokenized hub URL seen; opening the plain address.\n")
            serverReady(fallback, generation: generation)
        }
    }

    private func serverReady(_ url: URL, generation: Int) {
        guard generation == serverGeneration else { return }
        appendLog("[agy-ios] agy hub is listening on \(url.host ?? ""):\(url.port ?? 0)\n")
        phase = .ready(url)
    }

    private func serverExited(_ termination: LinuxProcess.Termination, generation: Int) {
        guard generation == serverGeneration else { return }
        appendLog("\n[agy-ios] agy exited: \(termination)\n")
        serverProcess = nil
        serverTerminal?.close()
        serverTerminal = nil
        phase = .failed(AppError.serverExited("\(termination)").localizedDescription)
    }

    func restartServer() {
        serverGeneration += 1
        if let process = serverProcess {
            try? process.send(.kill)
        }
        serverProcess = nil
        serverTerminal?.close()
        serverTerminal = nil
        phase = .startingServer
        Task {
            do {
                try await Task.sleep(nanoseconds: 800_000_000)
                if runtime == nil {
                    await run()
                } else {
                    try await startServer()
                }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Deletes `~/.local/bin/agy` and runs Google's installer again (gets the newest agy).
    func reinstallAgy() {
        reinstallOnNextStart = true
        restartServer()
    }

    // MARK: Sign-in hand-off

    /// agy wants a browser. Google blocks OAuth inside embedded web views, so the URL goes to
    /// ASWebAuthenticationSession (see `AuthHandoff`). If the redirect is a loopback URL, its
    /// port is mirrored from the guest to the device so the callback reaches agy in the VM.
    private func authRequested(_ url: URL, generation: Int) {
        guard generation == serverGeneration else { return }
        appendLog("[agy-ios] Sign-in requested; opening the system sign-in sheet.\n")
        prepareCallbackForwarding(for: url)
        pendingAuthURL = url
    }

    /// Handles a sign-in URL the hub UI tried to open in the WebView itself.
    func openSignIn(_ url: URL) {
        prepareCallbackForwarding(for: url)
        pendingAuthURL = url
    }

    private func prepareCallbackForwarding(for url: URL) {
        guard let runtime, let port = ServerOutput.loopbackRedirectPort(in: url) else { return }
        guard !forwardedAuthPorts.contains(port), port != Config.hubPort else { return }
        runtime.setForwarding(LinuxPort(.tcp, port), enabled: true)
        forwardedAuthPorts.insert(port)
        appendLog("[agy-ios] Forwarding sign-in callback port \(port) to the VM.\n")
    }

    /// Asks the hub to switch the pending sign-in to authorization-code mode (copy/paste code),
    /// like the official extension does when a loopback callback can't be tunneled.
    func switchToCodeSignIn() async -> URL? {
        guard let url = URL(string: "http://127.0.0.1:\(Config.hubPort)/exa.language_server_pb.LanguageServerService/SwitchLoginToAuthCode") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
        request.httpBody = Data(#"{"openBrowser":false}"#.utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["active"] as? Bool == true,
                  let string = (object["authUrl"] as? String)?.trimmingCharacters(in: .whitespaces),
                  let authURL = URL(string: string),
                  ["https", "http"].contains(authURL.scheme?.lowercased() ?? "")
            else {
                appendLog("[agy-ios] Code sign-in is not available right now (no pending sign-in).\n")
                return nil
            }
            appendLog("[agy-ios] Switched sign-in to code mode.\n")
            return authURL
        } catch {
            appendLog("[agy-ios] Code sign-in request failed: \(error.localizedDescription)\n")
            return nil
        }
    }

    // MARK: Shell sessions

    func openShell(columns: UInt16, rows: UInt16) async throws -> (LinuxTerminal, LinuxProcess) {
        guard let runtime else {
            throw AppError.notRunning
        }
        let terminal = try runtime.makeTerminal(size: LinuxTerminal.Size(columns: columns, rows: rows))
        do {
            let process = try await runtime.login(user: "root", on: terminal, environment: [
                "TERM": "xterm-256color",
                "COLORTERM": "truecolor",
                "LANG": "C.UTF-8",
                "TZ": TimeZone.current.identifier,
                "PATH": "/root/.local/bin:" + Config.guestPath,
            ])
            return (terminal, process)
        } catch {
            terminal.close()
            throw error
        }
    }

    // MARK: Log

    func appendLog(_ text: String) {
        log += ServerOutput.redact(text)
        if log.count > Self.maxLogLength {
            log = String(log.suffix(Self.maxLogLength / 2))
        }
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

enum ServerOutput {
    /// `agy --hub` prints its UI address as `http://127.0.0.1:<port>/#t=<token>`.
    /// Prefer the tokenized URL; accept a plain loopback URL on the hub port too.
    static func hubURL(in line: String) -> URL? {
        if line.hasPrefix("ANTIGRAVITY_OPEN_URL:") { return nil }
        let pattern = #"https?://(?:127\.0\.0\.1|localhost):([0-9]{2,5})/?[^\s"'<>]*"#
        guard let range = line.range(of: pattern, options: .regularExpression) else { return nil }
        var string = String(line[range])
        while let last = string.last, ".,;)]".contains(last) { string.removeLast() }
        guard let url = URL(string: string), let port = url.port, port == Int(Config.hubPort) else { return nil }
        return url
    }

    static func hasLaunchToken(_ url: URL) -> Bool {
        url.fragment?.hasPrefix("t=") == true || url.absoluteString.contains("#t=")
    }

    /// `ANTIGRAVITY_OPEN_URL: <url>` (printed by agy in host mode, or by our `$BROWSER` shim).
    static func authURL(in line: String) -> URL? {
        let marker = "ANTIGRAVITY_OPEN_URL:"
        guard let range = line.range(of: marker) else { return nil }
        let value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// Port of an `http://localhost:<port>/…` / `127.0.0.1` `redirect_uri` in an OAuth URL.
    static func loopbackRedirectPort(in url: URL) -> UInt16? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
              let redirectURL = URL(string: redirect),
              redirectURL.scheme == "http",
              let host = redirectURL.host?.lowercased(),
              ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host),
              let port = redirectURL.port, port > 0, port < 65536
        else { return nil }
        return UInt16(port)
    }

    /// Hides the hub's `#t=` launch token and OAuth query parameters in the visible log.
    static func redact(_ text: String) -> String {
        var out = text.replacingOccurrences(of: #"#t=[A-Za-z0-9_.~%-]+"#, with: "#t=•••", options: .regularExpression)
        out = out.replacingOccurrences(of: #"([?&](?:code|state|code_challenge|token|access_token)=)[^&\s]+"#, with: "$1•••", options: .regularExpression)
        return out
    }

    static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }
}
