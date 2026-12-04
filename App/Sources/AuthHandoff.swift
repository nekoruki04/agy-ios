import AuthenticationServices
import SwiftUI
import UIKit

/// Opens Google sign-in outside the WebView. Google rejects OAuth in embedded web views
/// (`disallowed_useragent`), and we do not fake the user agent. ASWebAuthenticationSession
/// uses Safari's engine while the app stays in the foreground, so the VM keeps running and
/// the `http://localhost:<port>` callback reaches agy through the forwarded port.
@MainActor
final class AuthHandoff: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = AuthHandoff()

    private var session: ASWebAuthenticationSession?
    private var anchor: ASPresentationAnchor?

    var isActive: Bool { session != nil }

    /// Calls `completion` when the sheet closes (callback to `agyios://`, or the user tapped Cancel/Done).
    func start(_ url: URL, completion: @escaping (_ finishedByCallback: Bool) -> Void) {
        session?.cancel()
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: Config.authCallbackScheme) { [weak self] callback, error in
            Task { @MainActor in
                self?.session = nil
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    completion(false)
                } else {
                    completion(callback != nil)
                }
            }
        }
        // Share Safari cookies so an existing Google login can be reused.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        anchor = windows.first(where: \.isKeyWindow) ?? windows.first
        session.prefersEphemeralWebBrowserSession = false
        session.presentationContextProvider = self
        self.session = session
        if !session.start() {
            self.session = nil
            UIApplication.shared.open(url)
            completion(false)
        }
    }

    func cancel() {
        session?.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }

    /// Google / OAuth hosts that must not load inside the WKWebView.
    static func isSignInURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == "accounts.google.com" || host.hasSuffix(".accounts.google.com") { return true }
        if host == "oauth2.googleapis.com" { return true }
        if host == "accounts.youtube.com" { return true }
        if url.path.contains("/o/oauth2/") { return true }
        return false
    }
}

/// Watches `model.pendingAuthURL` and runs the hand-off; offers code sign-in as a fallback.
struct AuthHandoffModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @State private var showFallback = false

    func body(content: Content) -> some View {
        content
            .onChange(of: model.pendingAuthURL) { url in
                guard let url else { return }
                model.pendingAuthURL = nil
                AuthHandoff.shared.start(url) { finishedByCallback in
                    model.appendLog("[agy-ios] Sign-in sheet closed\(finishedByCallback ? " (callback)" : "").\n")
                    if !finishedByCallback {
                        showFallback = true
                    }
                }
            }
            .alert("Finished signing in?", isPresented: $showFallback) {
                Button("Done", role: .cancel) {}
                Button("Use a sign-in code instead") {
                    Task {
                        if let url = await model.switchToCodeSignIn() {
                            model.pendingAuthURL = url
                        } else {
                            model.showLog = true
                        }
                    }
                }
            } message: {
                Text("If AGY still asks you to sign in, try code sign-in: Google shows a code that you paste into AGY.")
            }
    }
}

extension View {
    func authHandoff() -> some View { modifier(AuthHandoffModifier()) }
}
