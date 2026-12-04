import Foundation
import Security

enum Config {
    /// URL of the prebuilt Linux root filesystem (Debian arm64 + launcher; no Google binaries).
    /// Overridable from Settings; the default comes from Info.plist (`AGYRootfsURL`).
    static var defaultRootfsURL: URL {
        if let string = Bundle.main.object(forInfoDictionaryKey: "AGYRootfsURL") as? String,
           let url = URL(string: string) {
            return url
        }
        return URL(string: "https://github.com/nekoruki04/agy-ios/releases/download/rootfs-latest/agy-rootfs-arm64.tar.gz")!
    }

    static var rootfsURL: URL {
        if let override = UserDefaults.standard.string(forKey: "rootfsURL"),
           !override.isEmpty, let url = URL(string: override) {
            return url
        }
        return defaultRootfsURL
    }

    /// Port `agy --hub` listens on inside the VM (mirrored to the device's 127.0.0.1).
    static let hubPort: UInt16 = 4400
    static let hostname = "agy"
    static let serverCommand = "/usr/local/bin/agy-ios-start"
    static let guestPath = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    static let authCallbackScheme = "agyios"
    static let sourceURL = URL(string: "https://github.com/nekoruki04/agy-ios")!
}

enum Paths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("AGY", isDirectory: true)
    }

    /// Directory holding SwiptermKit's root image (`root.ext4` + `swipterm.json`).
    static var rootImage: URL { support.appendingPathComponent("root", isDirectory: true) }

    static var downloads: URL { support.appendingPathComponent("downloads", isDirectory: true) }
}

/// Sign-in options. The Gemini API key lives in the iOS Keychain and is passed to the VM
/// only as `GEMINI_API_KEY` when agy starts.
enum AgySettings {
    static var codeSignIn: Bool {
        get { UserDefaults.standard.bool(forKey: "codeSignIn") }
        set { UserDefaults.standard.set(newValue, forKey: "codeSignIn") }
    }

    private static let keychainService = "io.github.nekoruki04.agy.gemini-api-key"

    static var geminiAPIKey: String? {
        get {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            let base: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
            ]
            SecItemDelete(base as CFDictionary)
            guard let newValue, !newValue.isEmpty else { return }
            var add = base
            add[kSecValueData as String] = Data(newValue.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

enum AppError: LocalizedError {
    case http(Int)
    case notRunning
    case serverExited(String)

    var errorDescription: String? {
        switch self {
        case let .http(code):
            L10n.format("Download failed (HTTP %d).", code)
        case .notRunning:
            L10n.text("Linux is not running.")
        case let .serverExited(reason):
            L10n.format("agy exited: %@", reason)
        }
    }
}
