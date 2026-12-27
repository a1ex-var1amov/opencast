import AppKit

/// A launch that opens the launcher, a small window and Settings, prints which of them reached
/// the screen, and quits. ./probe-settings.command runs it several times, with
/// OPENCAST_WINDOW_TRIAL=launcher-first (no `FirstWindow`) and =fixed (as in a normal launch).
@MainActor
enum LaunchTrial {
    static var mode: String? { ProcessInfo.processInfo.environment["OPENCAST_WINDOW_TRIAL"] }

    static func start(_ mode: String) {
        // Never leave a half-started copy behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            say("gave up after 15 s")
            exit(1)
        }
        if mode != "launcher-first" { FirstWindow.show() }
        Model.shared.install()
        OpenCastStatusBar.shared.install()
        ClipboardHistory.shared.install()
        // Off the main thread, as at a normal launch: hotkeys register back on it.
        DispatchQueue.global(qos: .userInitiated).async {
            opencast_start(opencastCallback)
            DispatchQueue.main.async { launched() }
        }
    }

    private static func launched() {
        Model.shared.refreshSettings()
        Model.shared.ready = true
        Model.shared.show()
        Model.shared.search()
        after(0.6) {
            let small = NSWindow(
                contentRect: NSRect(x: 200, y: 200, width: 320, height: 120),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            small.isReleasedWhenClosed = false
            small.title = "OpenCast window check"
            small.orderFrontRegardless()
            after(0.5) {
                let first = shown(NSApp.windows.first { $0 is IslandPanel && $0.isVisible })
                let second = shown(small)
                small.close()
                Model.shared.hide(openingWindow: true)
                SettingsWindowController.shared.show()
                after(0.8) {
                    let settings = shown(NSApp.windows.first { $0 is PresentedWindow })
                    say("launcher \(first), small window \(second), Settings \(settings)")
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private static func shown(_ window: NSWindow?) -> String {
        guard let window else { return "missing" }
        return WindowTrial.onScreen(window) ? "shown" : "NOT shown"
    }

    private static func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
    }

    nonisolated private static func say(_ line: String) {
        print("  \(line)")
        fflush(stdout)
    }
}
