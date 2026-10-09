# Snoopy 0.4.0

Snoopy no longer has to be the one that launches your app. Two new ways in, and a crash fix.

## Capture Xcode runs

Tick **Capture Xcode runs** in the sidebar (also in the Capture menu). From your next Run,
every app Xcode runs on a simulator is captured while Snoopy is open. No scheme edits, and it
works with Main Thread Checker on — which the old scheme env var did not reliably do, because
Xcode sets its own `DYLD_INSERT_LIBRARIES` for it.

How it works: Snoopy adds a short, clearly marked block to `~/.lldbinit-Xcode`. It is a
breakpoint on `UIApplicationMain` whose condition loads Snoopy's hook and is always false, so
your app never stops and nothing is printed to the console. When Snoopy is closed the hook finds
nothing to connect to and does nothing. Unticking removes the block and leaves the rest of the
file exactly as it was.

## Attach to Running App

Select an app and press **Attach to Running App** (⇧⌘A) to start capturing it without a
relaunch. A green dot in the app list shows what is running. Snoopy attaches LLDB, loads the
hook, and detaches in about a second.

This covers apps started without a debugger: `bazel run`, `simctl launch`, the Home Screen, or
Xcode with *Debug executable* turned off. Two limits, both stated in the app when you hit them:
it needs a debug build, and it cannot attach while Xcode's debugger is attached (use Capture
Xcode runs for that). Capture starts at the moment of attaching, so traffic from before then —
including startup — needs a relaunch to see.

## Fixed

- **Export for Agent crashed the app** on almost any real capture. Every body went through the
  gzip decoder, and a body of three to five bytes (`true`, `{}`, `OK`) made it crash, after some
  of the export had already been written. Bodies are now only decompressed when the response says
  they are compressed, and the decoder no longer crashes on short input — which also fixes the
  same crash in the body viewer for a tiny body marked as gzip.
