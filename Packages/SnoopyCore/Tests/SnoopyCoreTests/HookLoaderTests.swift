import XCTest
@testable import SnoopyCore

final class HookLoaderTests: XCTestCase {

    /// The lines below are what `lldb --batch -p <pid>` actually printed against an iOS 26.4
    /// simulator, including the attach failures, which LLDB reports with exit status 0.
    func testReadsEachResultLLDBPrints() {
        let attached = """
        (lldb) process attach --pid 87132
        Process 87132 stopped
        (lldb) expr -l objc -- (int)({ ... })
        (int) $0 = 1
        (lldb) detach
        Process 87132 detached
        """
        XCTAssertEqual(HookLoader.outcome(fromLLDBOutput: attached), .started)
        XCTAssertEqual(HookLoader.outcome(fromLLDBOutput: "(int) $0 = 2"), .alreadyRunning)
        XCTAssertEqual(HookLoader.outcome(fromLLDBOutput: "(int) $0 = 0"), .notListening)
        XCTAssertEqual(HookLoader.outcome(fromLLDBOutput: "(int) $0 = -1"), .loadFailed)
        XCTAssertEqual(HookLoader.outcome(fromLLDBOutput: "(int) $3 = -2"), .staleHook)
    }

    func testRecognisesTheTwoAttachRefusals() {
        XCTAssertEqual(HookLoader.outcome(fromLLDBOutput: """
            (lldb) process attach --pid 87132
            error: attach failed: tried to attach to process already being debugged
            """), .debuggerAttached)
        XCTAssertEqual(HookLoader.outcome(fromLLDBOutput: """
            (lldb) process attach --pid 87264
            error: attach failed: attach failed (Not allowed to attach to process.  Look in the console messages (Console.app), near the debugserver entries, when the attach failed.)
            """), .notDebuggable)
    }

    func testAnythingElseSurfacesLLDBsOwnError() {
        XCTAssertEqual(HookLoader.outcome(fromLLDBOutput: "(lldb) process attach --pid 1\nerror: no such process\n"),
                       .failed("error: no such process"))
    }

    func testExpressionNamesTheHookAndTheSocket() {
        let e = HookLoader.expression(dylibPath: "/Applications/Snoopy.app/Contents/Resources/libSnoopyHook.dylib",
                                      socketPath: "/tmp/snoopy-42.sock")
        XCTAssertTrue(e.hasPrefix("(int)"))
        XCTAssertTrue(e.contains("dlopen(\"/Applications/Snoopy.app/Contents/Resources/libSnoopyHook.dylib\", 2)"))
        XCTAssertTrue(e.contains("dlsym(h, \"SnoopyHookStart\")"))
        XCTAssertTrue(e.contains("(\"/tmp/snoopy-42.sock\")"))
    }

    /// A condition that ever evaluated true would stop every app Xcode runs.
    func testBreakpointConditionIsAlwaysFalse() {
        let c = HookLoader.breakpointCondition(dylibPath: "/a/libSnoopyHook.dylib", socketPath: "/tmp/snoopy.sock")
        XCTAssertTrue(c.hasSuffix("0; })"))
        XCTAssertFalse(c.contains("'"), "the condition sits inside LLDB single quotes")
    }

    func testRejectsPathsThatWouldBreakQuoting() {
        XCTAssertTrue(HookLoader.isExpressionSafe("/Applications/Snoopy Beta.app/x.dylib"))
        XCTAssertFalse(HookLoader.isExpressionSafe("/Users/o'brien/Snoopy.app/x.dylib"))
        XCTAssertFalse(HookLoader.isExpressionSafe("/tmp/a\"b"))
        XCTAssertFalse(HookLoader.isExpressionSafe("/tmp/a\\b"))
        XCTAssertFalse(HookLoader.isExpressionSafe(""))
    }
}

final class LLDBInitFileTests: XCTestCase {

    private let block = LLDBInitFile.xcodeBlock(dylibPath: "/Applications/Snoopy.app/Contents/Resources/libSnoopyHook.dylib")

    func testCreatesAFileHoldingOnlyTheBlock() {
        let created = LLDBInitFile.installing(block, into: nil)
        XCTAssertTrue(created.hasPrefix(LLDBInitFile.beginMarker))
        XCTAssertTrue(created.hasSuffix(LLDBInitFile.endMarker + "\n"))
        XCTAssertEqual(LLDBInitFile.managedBlock(in: created), block)
    }

    /// Turning the feature off must hand the user's file back exactly as it was.
    func testRoundTripLeavesTheUsersLinesUntouched() {
        let users = "settings set target.x86-disassembly-flavor intel\ncommand alias pj po\n"
        let installed = LLDBInitFile.installing(block, into: users)
        XCTAssertTrue(installed.hasPrefix(users))
        XCTAssertEqual(LLDBInitFile.removing(from: installed), users)
    }

    func testAppendsAfterAFileWithoutATrailingNewline() {
        let installed = LLDBInitFile.installing(block, into: "command alias pj po")
        XCTAssertTrue(installed.hasPrefix("command alias pj po\n" + LLDBInitFile.beginMarker))
    }

    /// Re-enabling with a new path (Snoopy moved, or updated in place) replaces the block
    /// rather than stacking a second breakpoint next to the first.
    func testReplacesAnExistingBlockInPlace() {
        let before = "a\n" + LLDBInitFile.installing(block, into: nil) + "b\n"
        let moved = LLDBInitFile.xcodeBlock(dylibPath: "/Users/me/Downloads/Snoopy.app/Contents/Resources/libSnoopyHook.dylib")
        let after = LLDBInitFile.installing(moved, into: before)
        XCTAssertEqual(after.components(separatedBy: LLDBInitFile.beginMarker).count, 2)
        XCTAssertEqual(LLDBInitFile.managedBlock(in: after), moved)
        XCTAssertTrue(after.hasPrefix("a\n"))
        XCTAssertTrue(after.hasSuffix("b\n"))
    }

    func testRemovingTheOnlyContentMeansDeleteTheFile() {
        XCTAssertNil(LLDBInitFile.removing(from: LLDBInitFile.installing(block, into: nil)))
    }

    func testRemovingWhenThereIsNoBlockChangesNothing() {
        XCTAssertEqual(LLDBInitFile.removing(from: "command alias pj po\n"), "command alias pj po\n")
        XCTAssertNil(LLDBInitFile.managedBlock(in: "command alias pj po\n"))
    }

    /// Creating `~/.lldbinit-Xcode` hides `~/.lldbinit` from Xcode, so the block re-reads it.
    func testSourcesTheDefaultInitFileWhenAsked() {
        let b = LLDBInitFile.xcodeBlock(dylibPath: "/a/libSnoopyHook.dylib", sourcing: "/Users/me/.lldbinit")
        XCTAssertTrue(b.hasPrefix("command source -s true '/Users/me/.lldbinit'\n"))
        XCTAssertTrue(b.contains("--shlib UIKitCore --name UIApplicationMain"))
        XCTAssertTrue(b.contains("/tmp/snoopy.sock"))
    }
}
