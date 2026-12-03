import AppKit

// Entry point: a menu-bar-only app (LSUIElement = YES, no Dock icon, no main window).

#if DEBUG
// Test hook for kill -9 recovery. DEBUG builds only — compiled out of Release.
// When KEYNAP_DEBUG_SELFLOCK_SECONDS is set, install a mode A tap for that many seconds (≤ 20),
// print "LOCKED" and keep running so the integration test can kill -9 this process.
if let raw = ProcessInfo.processInfo.environment["KEYNAP_DEBUG_SELFLOCK_SECONDS"],
   let seconds = UInt64(raw), seconds > 0 {
    let service = EventTapService()
    let deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + min(seconds, 20) * 1_000_000_000
    do {
        try service.start(mode: .everything, deadlineNanos: deadline)
        print("LOCKED")
    } catch {
        print("TAP_FAILED")
    }
    // KEYNAP_DEBUG_SIGTERM=1: install the production SIGTERM handler (integration test).
    let sigterm = ProcessInfo.processInfo.environment["KEYNAP_DEBUG_SIGTERM"] == "1"
        ? AppDelegate.makeSigtermSource(stopping: service) : nil
    // KEYNAP_DEBUG_HANG_MAIN=1: block the main thread forever (SIGTERM must still work off-main).
    let hang = ProcessInfo.processInfo.environment["KEYNAP_DEBUG_HANG_MAIN"] == "1"
    fflush(stdout)
    withExtendedLifetime((service, sigterm)) {
        if hang { while true { sleep(1) } }
        RunLoop.main.run()
    }
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
