import SwiftUI
import UIKit
import WebKit

/// Hosts the unmodified Antigravity hub UI served by `agy --hub` in the Linux VM.
/// Google sign-in pages never load here: they are handed to `AuthHandoff`
/// (ASWebAuthenticationSession), because Google blocks OAuth in embedded web views.
/// The web view is pinned to the screen edges (not the safe area) so `viewport-fit=cover`
/// reports the real insets; the hub itself pads for them (env(safe-area-inset-*)) and sizes
/// for the keyboard via visualViewport. We add no padding of our own (it was counted twice).
struct WebAppView: UIViewControllerRepresentable {
    let url: URL
    var onAppMenu: () -> Void
    var onSignIn: (URL) -> Void = { _ in }
    var localeBootstrap: (languages: [String], preference: String?)

    func makeCoordinator() -> WebAppController {
        WebAppController()
    }

    func makeUIViewController(context: Context) -> WebAppController {
        let controller = context.coordinator
        controller.onAppMenu = onAppMenu
        controller.onSignIn = onSignIn
        controller.localeBootstrap = localeBootstrap
        controller.load(url)
        return controller
    }

    func updateUIViewController(_ controller: WebAppController, context: Context) {
        controller.onAppMenu = onAppMenu
        controller.onSignIn = onSignIn
        let localeChanged = controller.localeBootstrap.languages != localeBootstrap.languages
            || controller.localeBootstrap.preference != localeBootstrap.preference
        controller.localeBootstrap = localeBootstrap
        if controller.requestedURL != url {
            controller.load(url)
        } else if localeChanged {
            controller.refreshLocaleBridge()
        }
    }
}

final class WebAppController: UIViewController, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    var onAppMenu: () -> Void = {}
    var onSignIn: (URL) -> Void = { _ in }
    var localeBootstrap: (languages: [String], preference: String?) = (AppLanguage.preferredLanguageTags, nil)
    private(set) var requestedURL: URL?
    private var attempts = 0
    private static let maxAttempts = 120

    private let zoomLock = ZoomLockDelegate()
    let downloads = WebDownloadSession()
    private var webView: WKWebView!
    private var errorView: ErrorOverlay?
    private var isDark = false
    private var startedLoad = false

    override var preferredStatusBarStyle: UIStatusBarStyle {
        isDark ? .lightContent : .darkContent
    }

    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WebViewChrome.canvasColor(for: traitCollection)
        isDark = traitCollection.userInterfaceStyle == .dark

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        if #available(iOS 15.0, *) {
            configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        }
        configuration.ignoresViewportScaleLimits = false
        configuration.userContentController.add(ChromeMessageHandler(self), name: "dshChrome")
        configuration.userContentController.addUserScript(WebViewChrome.userScript(localeJSON: Self.encodeLocale(localeBootstrap)))

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        self.webView = webView
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        WebViewChrome.configure(webView, zoomLock: zoomLock)
        downloads.presenter = self
        downloads.sourceView = webView
        installMenuGestures(on: webView)
        installMenuGestures(on: view)
        NotificationCenter.default.addObserver(
            self, selector: #selector(applyDebugOverlaySetting),
            name: UserDefaults.didChangeNotification, object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private var lastDebugOverlay = WebViewChrome.debugOverlayEnabled

    /// Settings > "Layout debug overlay" flips the on-page overlay without reloading the hub.
    @objc private func applyDebugOverlaySetting() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let on = WebViewChrome.debugOverlayEnabled
            guard on != self.lastDebugOverlay else { return }
            self.lastDebugOverlay = on
            self.webView.evaluateJavaScript("window.__agyDebug && window.__agyDebug(\(on ? "true" : "false"));", completionHandler: nil)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        WebViewChrome.disableDoubleTapZoom(on: webView.scrollView)
        WebViewChrome.applyAppearance(webView, dark: isDark)
        setNeedsStatusBarAppearanceUpdate()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        webView.scrollView.zoomScale = 1
        WebViewChrome.disableDoubleTapZoom(on: webView.scrollView)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            WebViewChrome.applyAppearance(webView, dark: isDark)
        }
    }

    func load(_ url: URL) {
        requestedURL = url
        attempts = 0
        startedLoad = true
        hideError()
        if isViewLoaded {
            webView.load(URLRequest(url: url))
        } else {
            loadViewIfNeeded()
            webView.load(URLRequest(url: url))
        }
    }

    func refreshLocaleBridge() {
        let json = Self.encodeLocale(localeBootstrap)
        webView.evaluateJavaScript("window.__DSH_IOS_LOCALE__ = \(json);") { [weak self] _, _ in
            self?.webView.reload()
        }
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        attempts = 0
        hideError()
        WebViewChrome.disableDoubleTapZoom(on: webView.scrollView)
        webView.scrollView.zoomScale = 1
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(error, provisional: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    private func handleLoadFailure(_ error: Error, provisional: Bool = true) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return } // Frame load interrupted

        let retryable = Self.isRetryable(ns)
        if provisional, retryable, startedLoad, attempts < Self.maxAttempts, let url = requestedURL {
            attempts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.requestedURL == url else { return }
                self.webView.load(URLRequest(url: url))
            }
            return
        }
        showError(message: error.localizedDescription, canRetry: true)
    }

    private static func isRetryable(_ error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain else { return false }
        switch error.code {
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
             NSURLErrorTimedOut, NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet:
            return true
        default:
            return false
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.shouldPerformDownload {
            return .download
        }
        guard let url = navigationAction.request.url else { return .allow }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "blob" || scheme == "data" {
            return .download
        }
        if scheme == "about" || scheme == "javascript" {
            return .allow
        }
        if scheme == "http" || scheme == "https" {
            if Self.isLoopback(url) { return .allow }
            if AuthHandoff.isSignInURL(url) {
                onSignIn(url)
                return .cancel
            }
            // Keep the main app on the local hub UI. External documents open in a popup
            // (createWebViewWith) or, for a same-window link, in a hosted popup instead
            // of wiping this page (the previous "black screen" after Sign in).
            if navigationAction.targetFrame?.isMainFrame ?? true, webView === self.webView {
                if navigationAction.navigationType == .linkActivated {
                    presentPopup(configuration: webView.configuration, loading: navigationAction.request)
                    return .cancel
                }
                return .allow
            }
            return .allow
        }
        await UIApplication.shared.open(url)
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if !navigationResponse.canShowMIMEType {
            return .download
        }
        if let http = navigationResponse.response as? HTTPURLResponse {
            let disposition = (http.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
            if disposition.contains("attachment") {
                return .download
            }
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloads.take(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloads.take(download)
    }

    /// Sign-in opens `about:blank` in a new window, then navigates that window to
    /// the real target URL. We must return a real WKWebView
    /// so `location.replace` works — loading `about:blank` in the main view was the black screen.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, AuthHandoff.isSignInURL(url) {
            onSignIn(url)
            return nil
        }
        return presentPopup(configuration: configuration, loading: navigationAction.request)
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView !== self.webView {
            webView.dsh_popupHost?.close()
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await presentDialog(title: message, confirm: false, field: nil)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await presentDialog(title: message, confirm: true, field: nil) != nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        await presentDialog(title: prompt, confirm: true, field: defaultText ?? "")
    }

    @discardableResult
    private func presentPopup(configuration: WKWebViewConfiguration, loading request: URLRequest?) -> WKWebView {
        let popup = WebPopupController(configuration: configuration, localeBootstrap: localeBootstrap, isDark: isDark)
        popup.onClose = { [weak popup] in
            popup?.dismiss(animated: true)
        }
        popup.onSignIn = onSignIn
        let navigation = UINavigationController(rootViewController: popup)
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        let presenter = presentedViewController ?? self
        presenter.present(navigation, animated: true)
        if let request, !Self.isBlank(request.url) {
            popup.webView.load(request)
        }
        return popup.webView
    }

    private func presentDialog(title: String, confirm: Bool, field: String?) async -> String? {
        let presenter = presentedViewController ?? self
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: nil, message: title, preferredStyle: .alert)
            if let field {
                alert.addTextField { $0.text = field }
            }
            alert.addAction(UIAlertAction(title: L10n.text("OK"), style: .default) { [weak alert] _ in
                continuation.resume(returning: alert?.textFields?.first?.text ?? "")
            })
            if confirm {
                alert.addAction(UIAlertAction(title: L10n.text("Cancel"), style: .cancel) { _ in
                    continuation.resume(returning: nil)
                })
            }
            presenter.present(alert, animated: true)
        }
    }

    // MARK: Error overlay

    private func showError(message: String, canRetry: Bool) {
        if errorView == nil {
            let overlay = ErrorOverlay()
            overlay.translatesAutoresizingMaskIntoConstraints = false
            overlay.onRetry = { [weak self] in
                guard let self, let url = self.requestedURL else { return }
                self.attempts = 0
                self.hideError()
                self.webView.load(URLRequest(url: url))
            }
            view.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: view.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
            errorView = overlay
        }
        errorView?.isDark = isDark
        errorView?.set(message: message, canRetry: canRetry)
        errorView?.isHidden = false
    }

    private func hideError() {
        errorView?.isHidden = true
    }

    // MARK: Gestures

    private func installMenuGestures(on host: UIView) {
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(openAppMenu))
        swipe.numberOfTouchesRequired = 3
        swipe.direction = .down
        swipe.delegate = self
        swipe.cancelsTouchesInView = false
        host.addGestureRecognizer(swipe)

        let press = UILongPressGestureRecognizer(target: self, action: #selector(openAppMenuPress(_:)))
        press.numberOfTouchesRequired = 2
        press.minimumPressDuration = 0.5
        press.allowableMovement = 16
        press.delegate = self
        press.cancelsTouchesInView = false
        host.addGestureRecognizer(press)
    }

    @objc private func openAppMenu() {
        onAppMenu()
    }

    @objc private func openAppMenuPress(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began {
            onAppMenu()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        true
    }

    // MARK: Helpers

    static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    static func isBlank(_ url: URL?) -> Bool {
        guard let url else { return true }
        let value = url.absoluteString
        return value.isEmpty || value == "about:blank" || url.scheme == "about"
    }

    static func encodeLocale(_ bootstrap: (languages: [String], preference: String?)) -> String {
        var object: [String: Any] = ["languages": bootstrap.languages]
        if let preference = bootstrap.preference {
            object["preference"] = preference
        } else {
            object["preference"] = NSNull()
        }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    func applyTheme(dark: Bool, background: UIColor?) {
        isDark = dark
        if let background {
            webView.isOpaque = true
            webView.backgroundColor = background
            webView.underPageBackgroundColor = background
            webView.scrollView.backgroundColor = background
            view.backgroundColor = background
            webView.window?.backgroundColor = background
        } else {
            WebViewChrome.applyAppearance(webView, dark: dark)
            view.backgroundColor = WebViewChrome.canvasColor(dark: dark)
        }
        setNeedsStatusBarAppearanceUpdate()
    }
}

extension WebAppController {
    func handleChromeMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if type == "theme" {
            let dark = body["dark"] as? Bool ?? isDark
            let color = Self.parseCSSColor(body["background"] as? String)
            applyTheme(dark: dark, background: color)
            return
        }
        if type == "download" || type == "downloadStart" || type == "downloadChunk" || type == "downloadEnd" {
            downloads.handleMessage(body)
        }
    }
}

/// Avoids a retain cycle: WKUserContentController keeps the script-message handler strongly.
private final class ChromeMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WebAppController?
    init(_ target: WebAppController) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleChromeMessage(message)
    }
}

extension WebAppController {
    static func parseCSSColor(_ value: String?) -> UIColor? {
        guard var value, !value.isEmpty, value != "transparent" else { return nil }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") {
            let hex = String(value.dropFirst())
            var int: UInt64 = 0
            guard Scanner(string: hex).scanHexInt64(&int) else { return nil }
            if hex.count == 6 {
                return UIColor(
                    red: CGFloat((int >> 16) & 0xFF) / 255,
                    green: CGFloat((int >> 8) & 0xFF) / 255,
                    blue: CGFloat(int & 0xFF) / 255,
                    alpha: 1
                )
            }
        }
        if let match = value.range(of: #"rgba?\(([^)]+)\)"#, options: .regularExpression) {
            let inner = value[match].drop { $0 != "(" }.dropFirst().dropLast()
            let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 3, let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2]) else { return nil }
            let a = parts.count > 3 ? Double(parts[3]) ?? 1 : 1
            if a <= 0 { return nil }
            return UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
        }
        return nil
    }
}

/// Child window for `window.open` (docs, external links). Google sign-in is diverted to `AuthHandoff`.
final class WebPopupController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    var onClose: () -> Void = {}
    var onSignIn: (URL) -> Void = { _ in }
    private let zoomLock = ZoomLockDelegate()
    private let isDark: Bool
    let downloads = WebDownloadSession()

    init(configuration: WKWebViewConfiguration, localeBootstrap: (languages: [String], preference: String?), isDark: Bool) {
        self.isDark = isDark
        // Reuse the configuration WebKit created for the new window (cookies, process).
        if !configuration.userContentController.userScripts.contains(where: { $0.source.contains("agy-ios-chrome") }) {
            configuration.userContentController.addUserScript(WebViewChrome.userScript(localeJSON: WebAppController.encodeLocale(localeBootstrap), debug: false))
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        webView.dsh_popupHost = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var preferredStatusBarStyle: UIStatusBarStyle { isDark ? .lightContent : .darkContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WebViewChrome.canvasColor(dark: isDark)
        title = L10n.text("Web page")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: L10n.text("Close"),
            style: .done,
            target: self,
            action: #selector(close)
        )
        webView.navigationDelegate = self
        webView.uiDelegate = self
        downloads.presenter = self
        downloads.sourceView = webView
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        WebViewChrome.configure(webView, zoomLock: zoomLock)
        // Authorization pages are full documents — allow them to scroll, still without rubber-band zoom.
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.bounces = false
        webView.scrollView.alwaysBounceVertical = false
    }

    @objc func close() {
        onClose()
        if presentingViewController != nil {
            dismiss(animated: true)
        }
    }

    func webViewDidClose(_ webView: WKWebView) {
        close()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.shouldPerformDownload {
            return .download
        }
        guard let url = navigationAction.request.url else { return .allow }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "blob" || scheme == "data" {
            return .download
        }
        if (scheme == "http" || scheme == "https"), AuthHandoff.isSignInURL(url) {
            onSignIn(url)
            close()
            return .cancel
        }
        if scheme == "http" || scheme == "https" || scheme == "about" {
            return .allow
        }
        await UIApplication.shared.open(url)
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if !navigationResponse.canShowMIMEType { return .download }
        if let http = navigationResponse.response as? HTTPURLResponse {
            let disposition = (http.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
            if disposition.contains("attachment") { return .download }
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloads.take(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloads.take(download)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let request = Optional(navigationAction.request), !WebAppController.isBlank(request.url) {
            webView.load(request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        let alert = UIAlertController(title: L10n.text("Couldn’t load the page"), message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("OK"), style: .default))
        present(alert, animated: true)
    }
}

private final class ErrorOverlay: UIView {
    var onRetry: () -> Void = {}
    var isDark = true {
        didSet { applyColors() }
    }

    private let messageLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        retryButton.addTarget(self, action: #selector(tapRetry), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [titleLabel, messageLabel, retryButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func set(message: String, canRetry: Bool) {
        titleLabel.text = L10n.text("Couldn’t load the page")
        messageLabel.text = message
        retryButton.setTitle(L10n.text("Retry"), for: .normal)
        retryButton.isHidden = !canRetry
    }

    private func applyColors() {
        backgroundColor = WebViewChrome.canvasColor(dark: isDark)
        titleLabel.textColor = isDark ? .white : .black
        messageLabel.textColor = isDark ? UIColor(white: 0.8, alpha: 1) : UIColor(white: 0.2, alpha: 1)
    }

    @objc private func tapRetry() { onRetry() }
}

private var dshPopupHostKey: UInt8 = 0

extension WKWebView {
    fileprivate var dsh_popupHost: WebPopupController? {
        get { objc_getAssociatedObject(self, &dshPopupHostKey) as? WebPopupController }
        set { objc_setAssociatedObject(self, &dshPopupHostKey, newValue, .OBJC_ASSOCIATION_ASSIGN) }
    }
}

extension UIViewController {
    var topMostPresented: UIViewController {
        var controller = self
        while let presented = controller.presentedViewController {
            controller = presented
        }
        return controller
    }
}
