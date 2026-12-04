import Darwin
import Foundation
import SwiptermKit

/// JIT helpers. Without JIT, SwiptermKit runs guest code in its interpreter (slower but works
/// everywhere). On TrollStore / jailbreak builds (`com.apple.private.security.no-sandbox` +
/// `get-task-allow`) on iOS < 26, a child that calls `ptrace(PT_TRACE_ME)` marks the parent
/// CS_DEBUGGED, which lets SwiptermKit map executable memory.
/// Technique adapted from Swipterm (GPLv3, © nekohasekai), `Swipterm/JIT/SwiptJIT.swift`.
enum JITSupport {
    private static let childArgument = "--dsh-enable-jit"
    private static let ptTraceMe: CInt = 0
    private static let ptDetach: CInt = 11
    private static let csOpsStatus: UInt32 = 0
    private static let csDebugged: UInt32 = 0x1000_0000

    static var statusDescription: String {
        if LinuxRuntime.isJITPrepared {
            return L10n.text("Enabled")
        }
        return isCodeSigningDebugged ? L10n.text("Debugged (not prepared)") : L10n.text("Off (interpreter)")
    }

    static func enableUnsandboxedJITIfPossible() {
        #if !targetEnvironment(simulator)
            let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
            guard let ptraceSymbol = dlsym(rtldDefault, "ptrace") else { return }
            typealias PTrace = @convention(c) (CInt, pid_t, UnsafeMutableRawPointer?, CInt) -> CInt
            let ptrace = unsafeBitCast(ptraceSymbol, to: PTrace.self)

            if CommandLine.argc == 2,
               let argument = CommandLine.unsafeArgv[1],
               String(cString: argument) == childArgument
            {
                _exit(ptrace(ptTraceMe, 0, nil, 0) == 0 ? 0 : 1)
            }

            if #available(iOS 26, *) {
                return
            }
            guard !isCodeSigningDebugged, hasNoSandboxEntitlement, let executable = CommandLine.unsafeArgv[0] else {
                return
            }
            var argumentBytes = Array(childArgument.utf8CString)
            var pid: pid_t = 0
            let spawned = argumentBytes.withUnsafeMutableBufferPointer { buffer -> Int32 in
                var argv: [UnsafeMutablePointer<CChar>?] = [executable, buffer.baseAddress, nil]
                return posix_spawn(&pid, executable, nil, nil, &argv, currentEnviron())
            }
            guard spawned == 0 else { return }
            var status: CInt = 0
            guard waitpid(pid, &status, WUNTRACED) == pid else { return }
            if (status & 0x7F) == 0x7F {
                _ = ptrace(ptDetach, pid, nil, 0)
                _ = kill(pid, SIGTERM)
                _ = waitpid(pid, nil, 0)
            }
            // Not traced (P_TRACED clear), so SwiptermKit skips its debugger handshake on iOS < 26.
            if isCodeSigningDebugged, (try? LinuxRuntime.prepareJIT()) != nil {
                LinuxRuntime.isJITEnabled = true
            }
        #endif
    }

    private static func currentEnviron() -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_NSGetEnviron") else {
            return nil
        }
        typealias GetEnviron = @convention(c) () -> UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>
        return unsafeBitCast(symbol, to: GetEnviron.self)().pointee
    }

    static var isCodeSigningDebugged: Bool {
        typealias CSOps = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer, Int) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops") else { return false }
        let csops = unsafeBitCast(symbol, to: CSOps.self)
        var flags: UInt32 = 0
        return csops(getpid(), csOpsStatus, &flags, MemoryLayout<UInt32>.size) == 0 && flags & csDebugged != 0
    }

    private static var hasNoSandboxEntitlement: Bool {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let createSymbol = dlsym(rtldDefault, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(rtldDefault, "SecTaskCopyValueForEntitlement")
        else {
            return false
        }
        typealias SecTaskCreate = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias SecTaskCopy = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFTypeRef>?
        let create = unsafeBitCast(createSymbol, to: SecTaskCreate.self)
        let copy = unsafeBitCast(copySymbol, to: SecTaskCopy.self)
        guard let task = create(nil)?.takeRetainedValue(),
              let value = copy(task, "com.apple.private.security.no-sandbox" as CFString, nil)?.takeRetainedValue()
        else {
            return false
        }
        return (value as? Bool) == true
    }
}
