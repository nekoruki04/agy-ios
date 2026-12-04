import SwiftUI
import UIKit
import WebKit

/// Hosts the unmodified dsh web UI (the same UI the Electron desktop app renders) served by
/// `dsh web` inside the Linux VM and mirrored to 127.0.0.1 on the device.
struct WebAppView: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.keyboardDismissMode = .interactive
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
        context.coordinator.webView = webView
        context.coordinator.load(url)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.requestedURL != url {
            context.coordinator.load(url)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        private(set) var requestedURL: URL?
        private var attempts = 0
        private static let maxAttempts = 120

        func load(_ url: URL) {
            requestedURL = url
            attempts = 0
            webView?.load(URLRequest(url: url))
        }

        private func isLocal(_ url: URL) -> Bool {
            guard let host = url.host else { return true }
            return host == "127.0.0.1" || host == "localhost" || host == "::1"
        }

        // The port mirror may need a moment after dsh starts listening; retry the first load.
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            retry(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {}

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.reload()
        }

        private func retry(_ webView: WKWebView) {
            guard let url = requestedURL, attempts < Self.maxAttempts else { return }
            attempts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak webView] in
                webView?.load(URLRequest(url: url))
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .allow }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" {
                if isLocal(url) { return .allow }
                if navigationAction.targetFrame?.isMainFrame ?? true {
                    await UIApplication.shared.open(url)
                    return .cancel
                }
                return .allow
            }
            if scheme == "about" || scheme == "blob" || scheme == "data" {
                return .allow
            }
            await UIApplication.shared.open(url)
            return .cancel
        }

        // window.open / target=_blank
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                if isLocal(url) {
                    webView.load(navigationAction.request)
                } else {
                    UIApplication.shared.open(url)
                }
            }
            return nil
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
            _ = await present(title: message, confirm: false, field: nil)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
            await present(title: message, confirm: true, field: nil) != nil
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo
        ) async -> String? {
            await present(title: prompt, confirm: true, field: defaultText ?? "")
        }

        /// Returns nil when cancelled, otherwise the text field value (or "" without a field).
        private func present(title: String, confirm: Bool, field: String?) async -> String? {
            guard let presenter = webView?.window?.rootViewController?.topMostPresented else {
                return confirm ? nil : ""
            }
            return await withCheckedContinuation { continuation in
                let alert = UIAlertController(title: nil, message: title, preferredStyle: .alert)
                if let field {
                    alert.addTextField { $0.text = field }
                }
                alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                    continuation.resume(returning: alert?.textFields?.first?.text ?? "")
                })
                if confirm {
                    alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                        continuation.resume(returning: nil)
                    })
                }
                presenter.present(alert, animated: true)
            }
        }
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
