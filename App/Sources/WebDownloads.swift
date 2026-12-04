import Foundation
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Saves files the hub (or any page in the WKWebView) tries to download, and offers the iOS
/// share sheet (Save to Files, AirDrop, Open in…). A copy is always written to
/// `Documents/Downloads`, which the Files app shows under On My iPhone → Antigravity → Downloads.
///
/// Two intake paths:
/// - `WKDownload` (iOS 14.5+): `Content-Disposition: attachment`, non-previewable MIME types,
///   and `<a download>` navigations.
/// - A JavaScript hook (`window.downloadBlobOverride` plus a click interceptor for `blob:` /
///   `data:` links), because the Antigravity hub's "Download File" button builds a Blob and
///   clicks an `<a download>` — WKWebView ignores that.
enum WebDownloads {
    static var downloadsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    static func prepareDownloadsDirectory() throws {
        try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
    }

    static func sanitizeFilename(_ raw: String) -> String {
        var name = URL(fileURLWithPath: raw).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." { name = "download" }
        let illegal = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        name = name.components(separatedBy: illegal).joined(separator: "_")
        if name.hasPrefix(".") { name = "download" + name }
        return name
    }

    static func uniqueURL(for name: String, in directory: URL) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let ns = name as NSString
        let base = ns.deletingPathExtension
        let ext = ns.pathExtension
        var index = 2
        repeat {
            let fileName = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = directory.appendingPathComponent(fileName)
            index += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }

    /// Copies `source` into Documents/Downloads under a unique, sanitized name.
    static func saveToDownloads(from source: URL, suggestedName: String) throws -> URL {
        try prepareDownloadsDirectory()
        let name = sanitizeFilename(suggestedName.isEmpty ? source.lastPathComponent : suggestedName)
        let destination = uniqueURL(for: name, in: downloadsDirectory)
        if source.standardizedFileURL == destination.standardizedFileURL {
            return destination
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    /// Share sheet, with a popover anchor so it does not crash on iPad.
    @MainActor
    static func presentShare(fileURL: URL, from presenter: UIViewController, sourceView: UIView?) {
        var host = presenter
        while let next = host.presentedViewController { host = next }
        let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            let anchor = sourceView ?? host.view!
            popover.sourceView = anchor
            let bounds = anchor.bounds
            popover.sourceRect = CGRect(x: bounds.midX, y: bounds.maxY - 12, width: 1, height: 1)
            popover.permittedArrowDirections = [.down, .up]
        }
        host.present(activity, animated: true)
    }

    @MainActor
    static func presentSavedFile(_ url: URL, from presenter: UIViewController, sourceView: UIView?) {
        presentShare(fileURL: url, from: presenter, sourceView: sourceView)
    }
}

/// Owns in-flight `WKDownload`s and the chunked JS transfer, then presents the share sheet.
final class WebDownloadSession: NSObject, WKDownloadDelegate {
    weak var presenter: UIViewController?
    weak var sourceView: UIView?

    private var destinations: [ObjectIdentifier: (url: URL, name: String)] = [:]
    private var transfers: [String: Transfer] = [:]

    private struct Transfer {
        let url: URL
        let name: String
        let handle: FileHandle
    }

    func take(_ download: WKDownload) {
        download.delegate = self
    }

    // MARK: WKDownloadDelegate

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String
    ) async -> URL? {
        let name = WebDownloads.sanitizeFilename(
            suggestedFilename.isEmpty ? (response.suggestedFilename ?? "download") : suggestedFilename
        )
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-dl-\(UUID().uuidString)-\(name)")
        destinations[ObjectIdentifier(download)] = (tmp, name)
        return tmp
    }

    func downloadDidFinish(_ download: WKDownload) {
        let id = ObjectIdentifier(download)
        guard let dest = destinations.removeValue(forKey: id) else { return }
        finish(temp: dest.url, name: dest.name)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let id = ObjectIdentifier(download)
        if let dest = destinations.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: dest.url)
        }
        Task { @MainActor in
            self.presentError(error.localizedDescription)
        }
    }

    // MARK: JavaScript hook (dshChrome messages)

    func handleMessage(_ body: [String: Any]) {
        let type = body["type"] as? String ?? ""
        switch type {
        case "download":
            // Single-shot data URL (small files / fallback).
            guard let dataURL = body["data"] as? String,
                  let data = Self.data(fromDataURL: dataURL) else {
                Task { @MainActor in self.presentError(L10n.text("Couldn’t save the download.")) }
                return
            }
            let name = WebDownloads.sanitizeFilename(body["filename"] as? String ?? "download")
            writeAndFinish(data: data, name: name)
        case "downloadStart":
            let id = body["id"] as? String ?? ""
            guard !id.isEmpty else { return }
            let name = WebDownloads.sanitizeFilename(body["filename"] as? String ?? "download")
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("agy-dl-\(UUID().uuidString)-\(name)")
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            do {
                let handle = try FileHandle(forWritingTo: tmp)
                transfers[id] = Transfer(url: tmp, name: name, handle: handle)
            } catch {
                Task { @MainActor in self.presentError(error.localizedDescription) }
            }
        case "downloadChunk":
            let id = body["id"] as? String ?? ""
            guard let transfer = transfers[id],
                  let b64 = body["data"] as? String,
                  let raw = Data(base64Encoded: b64) else { return }
            try? transfer.handle.write(contentsOf: raw)
        case "downloadEnd":
            let id = body["id"] as? String ?? ""
            guard let transfer = transfers.removeValue(forKey: id) else { return }
            try? transfer.handle.close()
            finish(temp: transfer.url, name: transfer.name)
        default:
            break
        }
    }

    // MARK: Internals

    private func writeAndFinish(data: Data, name: String) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-dl-\(UUID().uuidString)-\(name)")
        do {
            try data.write(to: tmp, options: .atomic)
            finish(temp: tmp, name: name)
        } catch {
            Task { @MainActor in self.presentError(error.localizedDescription) }
        }
    }

    private func finish(temp: URL, name: String) {
        Task { @MainActor in
            do {
                let saved = try WebDownloads.saveToDownloads(from: temp, suggestedName: name)
                try? FileManager.default.removeItem(at: temp)
                guard let presenter = self.presenter else { return }
                WebDownloads.presentSavedFile(saved, from: presenter, sourceView: self.sourceView)
            } catch {
                try? FileManager.default.removeItem(at: temp)
                self.presentError(error.localizedDescription)
            }
        }
    }

    @MainActor
    private func presentError(_ message: String) {
        guard let presenter = presenter else { return }
        var host = presenter
        while let next = host.presentedViewController { host = next }
        let alert = UIAlertController(
            title: L10n.text("Couldn’t save the download."),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.text("OK"), style: .default))
        host.present(alert, animated: true)
    }

    private static func data(fromDataURL string: String) -> Data? {
        if let comma = string.firstIndex(of: ","),
           string[string.startIndex..<comma].lowercased().contains("base64") {
            return Data(base64Encoded: String(string[string.index(after: comma)...]))
        }
        if let raw = Data(base64Encoded: string) { return raw }
        return nil
    }
}
