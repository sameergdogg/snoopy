import Foundation

/// How the hook gets into an app Snoopy did not launch.
///
/// Launching sets `DYLD_INSERT_LIBRARIES`, which only works at process start. For a process
/// that already exists, the only way in is a debugger: LLDB evaluates an expression inside
/// the app that `dlopen`s the hook and calls its exported `SnoopyHookStart`. The same
/// expression serves two callers:
///
/// - **Attach**, which runs `lldb -p <pid>` against an app that is already running.
/// - **Xcode**, whose own LLDB evaluates it as the condition of a breakpoint on
///   `UIApplicationMain`. A condition is evaluated silently and, being always false, never
///   stops the app — so the hook loads on every Xcode run without a line in the console.
public enum HookLoader {

    /// Where Xcode's breakpoint connects. Snoopy's real socket is per-process
    /// (`/tmp/snoopy-<pid>.sock`); this is a symlink to whichever Snoopy is running, because
    /// the breakpoint is written once and has to keep working across Snoopy restarts.
    public static let stableSocketPath = "/tmp/snoopy.sock"

    /// The C symbol the hook exports for late loading.
    public static let startSymbol = "SnoopyHookStart"

    public enum Outcome: Equatable, Sendable {
        /// Capture is running in the app from now on.
        case started
        /// The hook was already capturing this app (launched or attached earlier).
        case alreadyRunning
        /// The hook loaded but found no Snoopy socket, so it stayed off.
        case notListening
        /// `dlopen` refused the hook.
        case loadFailed
        /// The hook loaded but has no `SnoopyHookStart` — an older build of it.
        case staleHook
        /// Another debugger, almost always Xcode's, already owns the process.
        case debuggerAttached
        /// The app does not allow debugging: a release or App Store build, or a system app.
        case notDebuggable
        /// Anything else LLDB said, verbatim.
        case failed(String)
    }

    /// An `int`-valued Objective-C expression: 1 started, 2 already running, 0 no Snoopy,
    /// -1 dlopen failed, -2 symbol missing. Paths must pass `isExpressionSafe`.
    public static func expression(dylibPath: String, socketPath: String) -> String {
        "(int)({ void *h = (void *)dlopen(\"\(dylibPath)\", 2); "
            + "void *f = h ? (void *)dlsym(h, \"\(startSymbol)\") : (void *)0; "
            + "f ? ((int (*)(const char *))f)(\"\(socketPath)\") : (h ? -2 : -1); })"
    }

    /// The same load as `expression`, shaped as a breakpoint condition that is always false.
    public static func breakpointCondition(dylibPath: String, socketPath: String) -> String {
        "({ void *h = (void *)dlopen(\"\(dylibPath)\", 2); "
            + "void *f = h ? (void *)dlsym(h, \"\(startSymbol)\") : (void *)0; "
            + "if (f) ((int (*)(const char *))f)(\"\(socketPath)\"); 0; })"
    }

    /// The expression embeds paths inside C string literals, and the breakpoint wraps that
    /// in LLDB single quotes. Rather than escape for both layers, refuse the characters
    /// either would mangle; a path to Snoopy.app containing them is vanishingly rare.
    public static func isExpressionSafe(_ path: String) -> Bool {
        !path.isEmpty && !path.contains(where: { "\"'\\\n\r".contains($0) })
    }

    /// Reads the result of `lldb --batch -p <pid> -o "expr -- <expression>"`. LLDB exits 0
    /// whether or not the attach worked, so the only signal is what it printed.
    public static func outcome(fromLLDBOutput output: String) -> Outcome {
        if output.contains("already being debugged") { return .debuggerAttached }
        if output.contains("Not allowed to attach") { return .notDebuggable }
        // `(int) $0 = 1`
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("(int) $"), let eq = trimmed.lastIndex(of: "=") else { continue }
            switch Int(trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)) {
            case 1: return .started
            case 2: return .alreadyRunning
            case 0: return .notListening
            case -1: return .loadFailed
            case -2: return .staleHook
            default: continue
            }
        }
        let errors = output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("error:") }
        return .failed(errors.first ?? output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Edits the block Snoopy owns inside an LLDB init file, leaving everything else as found.
///
/// The file is the user's. Snoopy only ever touches the lines between its two markers, so
/// turning the feature off restores the file byte for byte — or removes it, if Snoopy is
/// the one that created it and nothing else was ever added.
public enum LLDBInitFile {
    public static let beginMarker = "# >>> Snoopy: captures apps run from Xcode. Turn off in Snoopy, Capture menu. >>>"
    public static let endMarker = "# <<< Snoopy <<<"

    /// The lines of LLDB commands Snoopy needs Xcode's LLDB to run.
    ///
    /// LLDB reads `~/.lldbinit-Xcode` *instead of* `~/.lldbinit` when the former exists, so
    /// when Snoopy has to create it, `sourcing` names the general file to keep it in effect.
    public static func xcodeBlock(dylibPath: String, socketPath: String = HookLoader.stableSocketPath,
                                  sourcing defaultInit: String? = nil) -> String {
        var lines: [String] = []
        if let defaultInit { lines.append("command source -s true '\(defaultInit)'") }
        // `--shlib UIKitCore` matters: a bare name also matches UIKit's Swift overlay of the
        // same name, where the condition would be compiled as Swift and fail to parse.
        let condition = HookLoader.breakpointCondition(dylibPath: dylibPath, socketPath: socketPath)
        lines.append("breakpoint set --shlib UIKitCore --name UIApplicationMain "
                     + "--breakpoint-name snoopy --condition '\(condition)'")
        return lines.joined(separator: "\n")
    }

    /// The managed lines currently in `contents`, or nil if there is no Snoopy block.
    public static func managedBlock(in contents: String?) -> String? {
        guard let contents, let range = blockRange(in: contents) else { return nil }
        let inner = contents[range]
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropFirst().dropLast()
        return inner.joined(separator: "\n")
    }

    /// `contents` with the Snoopy block set to `block`: replaced in place if present,
    /// otherwise appended.
    public static func installing(_ block: String, into contents: String?) -> String {
        let wrapped = "\(beginMarker)\n\(block)\n\(endMarker)"
        guard let contents, !contents.isEmpty else { return wrapped + "\n" }
        if let range = blockRange(in: contents) {
            return contents.replacingCharacters(in: range, with: wrapped)
        }
        let separator = contents.hasSuffix("\n") ? "" : "\n"
        return contents + separator + wrapped + "\n"
    }

    /// `contents` without the Snoopy block, or nil if nothing else is left — the cue to
    /// delete a file Snoopy created.
    public static func removing(from contents: String) -> String? {
        guard let range = blockRange(in: contents) else {
            return contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : contents
        }
        var rest = contents
        var end = range.upperBound
        if end < rest.endIndex, rest[end] == "\n" { end = rest.index(after: end) }
        rest.removeSubrange(range.lowerBound..<end)
        return rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : rest
    }

    private static func blockRange(in contents: String) -> Range<String.Index>? {
        guard let begin = contents.range(of: beginMarker),
              let end = contents.range(of: endMarker, range: begin.upperBound..<contents.endIndex)
        else { return nil }
        return begin.lowerBound..<end.upperBound
    }
}
