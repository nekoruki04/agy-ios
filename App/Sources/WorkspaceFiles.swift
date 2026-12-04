import Foundation
import SwiptermKit
import UIKit
import UniformTypeIdentifiers

/// Shares the Linux workspace and the agent's scratch folder with the iOS Files app.
///
/// Host folders, mounted into the guest with SwiptermKit virtio-fs (`LinuxRuntime.mount`,
/// up to 4 slots):
/// - `Documents/workspace` → `/root/workspace` (agy's working / default project directory)
/// - `Documents/scratch` → `/root/.gemini/antigravity/scratch` (agent artifacts such as a
///   generated `.ipa`). Nothing else under `~/.gemini` is mounted or read (no tokens or
///   credentials). If agy also writes to `.../brain/scratch`, that path is a symlink in.
/// - `Documents/Downloads` is created on the host only (hub downloads via the share sheet).
///
/// Files shows these under "On My iPhone → Antigravity → …".
///
/// Portable: this file only depends on SwiptermKit (`LinuxRuntime`, `LinuxProcess`) and UIKit.
enum WorkspaceFiles {
    enum Status: Equatable {
        case pending
        case migrating
        case shared
        /// Guest kernel/VMM has no virtio-fs (or mounting failed); the workspace stays in the image.
        case unavailable(String)
    }

    static let guestPath = "/root/workspace"
    private static let legacyGuestPath = "/root/.workspace-ext4-src"
    private static let backupGuestPath = "/root/.workspace-ext4-backup"
    private static let migratedKey = "workspaceFilesMigratedV1"

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Host side of the workspace share, visible in Files.
    static var hostURL: URL {
        documents.appendingPathComponent("workspace", isDirectory: true)
    }

    /// Agent scratch / artifacts (not credentials). Visible in Files as "scratch".
    static var scratchHostURL: URL {
        documents.appendingPathComponent("scratch", isDirectory: true)
    }

    /// Canonical guest path for agy scratch (`--app_data_dir=antigravity` under ~/.gemini).
    static let scratchGuestPath = "/root/.gemini/antigravity/scratch"
    /// Alternate location some hub docs refer to (`<appDataDir>/brain/scratch`).
    static let scratchBrainGuestPath = "/root/.gemini/antigravity/brain/scratch"
    private static let scratchLegacyPath = "/root/.gemini/antigravity/.scratch-ext4-src"
    private static let scratchBackupPath = "/root/.gemini/antigravity/.scratch-ext4-backup"
    private static let scratchMigratedKey = "scratchFilesMigratedV1"

    static func prepareHostDirectory() throws {
        try FileManager.default.createDirectory(at: hostURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratchHostURL, withIntermediateDirectories: true)
        try WebDownloads.prepareDownloadsDirectory()
    }

    // MARK: Guest wiring

    /// Mounts the host folder at `/root/workspace`, migrating any workspace that already lives
    /// in the ext4 image (from versions before Files support) into it. Never deletes user data:
    /// the old copy is kept at `/root/.workspace-ext4-backup`.
    static func attach(
        to runtime: LinuxRuntime,
        log: @escaping @Sendable (String) -> Void,
        progress: @escaping @Sendable (Status) -> Void
    ) async -> Status {
        do {
            try prepareHostDirectory()
        } catch {
            log("[agy-ios] Files: cannot create \(hostURL.path): \(error.localizedDescription)\n")
            return .unavailable(error.localizedDescription)
        }

        let migrated = UserDefaults.standard.bool(forKey: migratedKey)
        if !migrated {
            progress(.migrating)
        }

        // 1. Make git trust the share (files appear owned by the iOS user, not guest root),
        //    and move an existing in-image workspace out of the way of the mount.
        let prepare = """
        if command -v git >/dev/null 2>&1; then
          git config --system --get-all safe.directory 2>/dev/null | grep -qx '\\*' || git config --system --add safe.directory '*' || true
        fi
        mkdir -p \(guestPath)
        if [ "\(migrated ? "1" : "0")" = "0" ] && [ ! -e \(legacyGuestPath) ] && [ -n "$(ls -A \(guestPath) 2>/dev/null)" ]; then
          mv \(guestPath) \(legacyGuestPath) && mkdir -p \(guestPath)
        fi
        """
        _ = await runGuest(runtime, prepare)

        // 2. Mount the host folder.
        do {
            try await runtime.mount(hostURL, at: guestPath, readOnly: false)
        } catch {
            let reason = (error as? LinuxError) == .ENODEV
                ? "this Linux kernel has no virtio-fs"
                : error.localizedDescription
            log("[agy-ios] Files: shared folder unavailable (\(reason)); workspace stays inside the Linux image.\n")
            // Put an in-image workspace back where agy expects it.
            _ = await runGuest(runtime, """
            if [ -d \(legacyGuestPath) ]; then
              rmdir \(guestPath) 2>/dev/null || true
              [ -e \(guestPath) ] || mv \(legacyGuestPath) \(guestPath)
            fi
            """)
            return .unavailable(reason)
        }
        log("[agy-ios] Files: \(hostURL.lastPathComponent) shared at \(guestPath) (virtio-fs).\n")

        // 3. Copy the old in-image workspace into the share once, keep a backup.
        if !migrated {
            let copy = """
            if [ -d \(legacyGuestPath) ]; then
              cp -ruP --preserve=mode,timestamps \(legacyGuestPath)/. \(guestPath)/ || exit 1
              rm -rf \(backupGuestPath)
              mv \(legacyGuestPath) \(backupGuestPath)
            fi
            exit 0
            """
            if case .exited(0) = await runGuest(runtime, copy) {
                UserDefaults.standard.set(true, forKey: migratedKey)
                log("[agy-ios] Files: existing workspace migrated (backup at \(backupGuestPath)).\n")
            } else {
                // Leave /root/.workspace-ext4-src in place and retry next launch.
                log("[agy-ios] Files: migration did not finish; will retry next launch.\n")
            }
        }
        return .shared
    }

    /// Mounts `Documents/scratch` at the agy scratch directory. Never reads or mounts
    /// the rest of `~/.gemini` (settings, tokens, credentials stay in the ext4 image).
    @discardableResult
    static func attachScratch(
        to runtime: LinuxRuntime,
        log: @escaping @Sendable (String) -> Void,
        progress: @escaping @Sendable (Status) -> Void
    ) async -> Status {
        do {
            try FileManager.default.createDirectory(at: scratchHostURL, withIntermediateDirectories: true)
            try WebDownloads.prepareDownloadsDirectory()
        } catch {
            log("[agy-ios] Files: cannot create scratch share: \(error.localizedDescription)\n")
            return .unavailable(error.localizedDescription)
        }

        let migrated = UserDefaults.standard.bool(forKey: scratchMigratedKey)
        if !migrated {
            progress(.migrating)
        }

        // Collect any already-written scratch (top-level or brain/scratch) out of the way,
        // then mkdir the mount point. Do not walk or copy anything else under ~/.gemini.
        let prepare = """
        mkdir -p /root/.gemini/antigravity /root/.gemini/antigravity/brain
        if [ "\(migrated ? "1" : "0")" = "0" ] && [ ! -e \(scratchLegacyPath) ]; then
          if [ -d \(scratchGuestPath) ] && [ ! -L \(scratchGuestPath) ] && [ -n "$(ls -A \(scratchGuestPath) 2>/dev/null)" ]; then
            mv \(scratchGuestPath) \(scratchLegacyPath)
          elif [ -d \(scratchBrainGuestPath) ] && [ ! -L \(scratchBrainGuestPath) ] && [ -n "$(ls -A \(scratchBrainGuestPath) 2>/dev/null)" ]; then
            mv \(scratchBrainGuestPath) \(scratchLegacyPath)
          fi
        fi
        mkdir -p \(scratchGuestPath)
        """
        _ = await runGuest(runtime, prepare)

        do {
            try await runtime.mount(scratchHostURL, at: scratchGuestPath, readOnly: false)
        } catch {
            let reason = (error as? LinuxError) == .ENODEV
                ? "this Linux kernel has no virtio-fs"
                : error.localizedDescription
            log("[agy-ios] Files: scratch folder unavailable (\(reason)).\n")
            _ = await runGuest(runtime, """
            if [ -d \(scratchLegacyPath) ]; then
              rmdir \(scratchGuestPath) 2>/dev/null || true
              [ -e \(scratchGuestPath) ] || mv \(scratchLegacyPath) \(scratchGuestPath)
            fi
            """)
            return .unavailable(reason)
        }
        log("[agy-ios] Files: scratch shared at \(scratchGuestPath) (virtio-fs).\n")

        if !migrated {
            let copy = """
            if [ -d \(scratchLegacyPath) ]; then
              cp -ruP --preserve=mode,timestamps \(scratchLegacyPath)/. \(scratchGuestPath)/ || exit 1
              rm -rf \(scratchBackupPath)
              mv \(scratchLegacyPath) \(scratchBackupPath)
            fi
            exit 0
            """
            if case .exited(0) = await runGuest(runtime, copy) {
                UserDefaults.standard.set(true, forKey: scratchMigratedKey)
                log("[agy-ios] Files: existing scratch migrated (backup at \(scratchBackupPath)).\n")
            } else {
                log("[agy-ios] Files: scratch migration did not finish; will retry next launch.\n")
            }
        }

        // If agy writes under brain/scratch, fold it into the share and replace with a symlink.
        // Never read or change other files under brain/ or ~/.gemini.
        _ = await runGuest(runtime, """
        mkdir -p /root/.gemini/antigravity/brain
        if [ -d \(scratchBrainGuestPath) ] && [ ! -L \(scratchBrainGuestPath) ]; then
          if [ -n "$(ls -A \(scratchBrainGuestPath) 2>/dev/null)" ]; then
            cp -ruP --preserve=mode,timestamps \(scratchBrainGuestPath)/. \(scratchGuestPath)/ || exit 0
            mv \(scratchBrainGuestPath) \(scratchBrainGuestPath).migrated
          else
            rmdir \(scratchBrainGuestPath) 2>/dev/null || true
          fi
        fi
        ln -sfn \(scratchGuestPath) \(scratchBrainGuestPath)
        """)
        return .shared
    }

    @discardableResult
    private static func runGuest(_ runtime: LinuxRuntime, _ script: String) async -> LinuxProcess.Termination? {
        do {
            let process = try await runtime.spawn(LinuxProcess.Configuration(
                executablePath: "/bin/sh",
                arguments: ["-c", script],
                environment: ["PATH": Config.guestPath, "HOME": "/root", "LANG": "C.UTF-8"],
                workingDirectory: "/"
            ))
            return await process.termination
        } catch {
            return nil
        }
    }

    // MARK: Files app

    static func openInFiles() {
        try? prepareHostDirectory()
        let path = hostURL.path
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let folder = URL(string: "shareddocuments://" + encoded)
        let fallback = URL(string: "shareddocuments://")!
        Task { @MainActor in
            if let folder, await UIApplication.shared.open(folder) { return }
            _ = await UIApplication.shared.open(fallback)
        }
    }

    // MARK: Import

    /// Copies files/folders picked in the document picker into the workspace root.
    @discardableResult
    static func importItems(_ urls: [URL]) async -> (copied: Int, failed: Int) {
        try? prepareHostDirectory()
        let destination = hostURL
        return await Task.detached(priority: .userInitiated) {
            var copied = 0
            var failed = 0
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var coordinationError: NSError?
                var ok = false
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
                    let target = uniqueURL(for: readURL.lastPathComponent, in: destination)
                    do {
                        try FileManager.default.copyItem(at: readURL, to: target)
                        ok = true
                    } catch {
                        ok = false
                    }
                }
                if ok && coordinationError == nil { copied += 1 } else { failed += 1 }
            }
            return (copied, failed)
        }.value
    }

    private static func uniqueURL(for name: String, in directory: URL) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var index = 2
        repeat {
            let fileName = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = directory.appendingPathComponent(fileName)
            index += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }
}

/// Presents `UIDocumentPickerViewController` (files and folders) from the top-most view controller.
@MainActor
final class WorkspaceImportPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = WorkspaceImportPicker()
    private var completion: (([URL]) -> Void)?

    func present(completion: @escaping ([URL]) -> Void) {
        guard let top = Self.topViewController() else { return }
        self.completion = completion
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .folder], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        top.present(picker, animated: true)
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Task { @MainActor in
            let done = completion
            completion = nil
            done?(urls)
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in completion = nil }
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ??
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
