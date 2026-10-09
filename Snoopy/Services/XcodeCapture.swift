import Foundation
import SnoopyCore

/// Makes every app Xcode runs on a simulator load the hook, with no per-scheme setup.
///
/// Xcode already has LLDB attached to the app it runs, so Attach cannot get in, and an env
/// var in the scheme loses to the `DYLD_INSERT_LIBRARIES` Xcode sets for Main Thread Checker.
/// Xcode's LLDB does read `~/.lldbinit-Xcode` at the start of every debug session, though,
/// and a breakpoint set there before any target exists is copied into every target after.
/// Snoopy's block in that file is a breakpoint on `UIApplicationMain` whose condition loads
/// the hook (see `HookLoader`). With Snoopy closed the hook finds no socket and stays off.
///
/// The file itself is the state: on means Snoopy's block is in it. There is no separate
/// preference that could disagree with what Xcode will actually read.
enum XcodeCapture {
    static var initFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lldbinit-Xcode")
    }
    private static var defaultInitFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lldbinit")
    }

    static var isEnabled: Bool {
        LLDBInitFile.managedBlock(in: try? String(contentsOf: initFile, encoding: .utf8)) != nil
    }

    static func enable(dylibPath: String) throws {
        guard HookLoader.isExpressionSafe(dylibPath) else {
            throw message("Snoopy is in a folder whose path contains a quote or backslash. Move Snoopy.app and try again.")
        }
        let existing = try? String(contentsOf: initFile, encoding: .utf8)
        try write(LLDBInitFile.installing(block(dylibPath: dylibPath, existing: existing), into: existing))
    }

    static func disable() throws {
        guard let existing = try? String(contentsOf: initFile, encoding: .utf8) else { return }
        if let rest = LLDBInitFile.removing(from: existing) {
            if rest != existing { try write(rest) }
        } else {
            try FileManager.default.removeItem(at: initFile)
        }
    }

    /// Re-points the breakpoint at this copy of Snoopy if it was written by one somewhere
    /// else — Snoopy moved to /Applications, or a build run from Xcode — so the setting keeps
    /// meaning what it says. Does nothing when the feature is off.
    static func refreshIfEnabled(dylibPath: String) {
        guard let existing = try? String(contentsOf: initFile, encoding: .utf8),
              let current = LLDBInitFile.managedBlock(in: existing),
              HookLoader.isExpressionSafe(dylibPath) else { return }
        let wanted = block(dylibPath: dylibPath, existing: existing)
        if current != wanted { try? write(LLDBInitFile.installing(wanted, into: existing)) }
    }

    /// Keeps a `~/.lldbinit` working when Snoopy is the one creating `~/.lldbinit-Xcode`:
    /// LLDB reads only the program-specific file once it exists. A block that already
    /// sources it keeps doing so, so the decision survives later refreshes.
    private static func block(dylibPath: String, existing: String?) -> String {
        let fm = FileManager.default
        let alreadySources = LLDBInitFile.managedBlock(in: existing)?.hasPrefix("command source") ?? false
        let creating = existing == nil || existing?.isEmpty == true
        let defaultInit = defaultInitFile.path
        let source = (alreadySources || (creating && fm.fileExists(atPath: defaultInit)))
            && HookLoader.isExpressionSafe(defaultInit)
        return LLDBInitFile.xcodeBlock(dylibPath: dylibPath, sourcing: source ? defaultInit : nil)
    }

    private static func write(_ contents: String) throws {
        try Data(contents.utf8).write(to: initFile, options: .atomic)
    }

    private static func message(_ text: String) -> NSError {
        NSError(domain: "Snoopy", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    // MARK: Stable socket

    /// Points `/tmp/snoopy.sock` at this Snoopy's socket. Swapped in with a rename, so a
    /// hook connecting at that moment sees the old link or the new one, never neither.
    static func linkStableSocket(to socketPath: String) {
        let stable = HookLoader.stableSocketPath
        let staging = "\(stable).\(getpid())"
        unlink(staging)
        guard symlink(socketPath, staging) == 0 else { return }
        if rename(staging, stable) != 0 { unlink(staging) }
    }

    /// Removes the link on quit, but only if it is still ours: a second Snoopy started
    /// later owns it now.
    static func unlinkStableSocket(ifPointingTo socketPath: String) {
        let stable = HookLoader.stableSocketPath
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: stable)) == socketPath {
            unlink(stable)
        }
    }
}
