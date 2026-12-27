import AppKit

/// Finds the launch step after which macOS stops showing OpenCast's windows. Started with
/// OPENCAST_WINDOW_TRIAL=1 (./probe-settings.command does), OpenCast starts one part at a
/// time, opens a small window after each and prints whether it reached the screen, then quits.
@MainActor
enum LaunchTrial {
    static var requested: Bool { ProcessInfo.processInfo.environment["OPENCAST_WINDOW_TRIAL"] != nil }

    private struct Step {
        let name: String
        let act: @MainActor (@escaping @MainActor () -> Void) -> Void
    }

    private static func step(_ name: String, _ act: @escaping @MainActor () -> Void) -> Step {
        Step(name: name) { next in
            act()
            next()
        }
    }

    private static let steps: [Step] = [
        step("nothing started") {},
        step("menu bar item") { OpenCastStatusBar.shared.install() },
        step("clipboard history") { ClipboardHistory.shared.install() },
        step("launcher panel created") { Model.shared.install() },
        Step(name: "engine started") { next in
            // Off the main thread, as at a normal launch: hotkeys register back on it.
            DispatchQueue.global(qos: .userInitiated).async {
                opencast_start(opencastCallback)
                DispatchQueue.main.async { next() }
            }
        },
        step("settings applied") {
            Model.shared.refreshSettings()
            Model.shared.ready = true
        },
        step("launcher shown") {
            Model.shared.show()
            Model.shared.search()
        },
        step("launcher hidden") { Model.shared.hide() },
        step("unhide called") { NSApp.unhide(nil) },
        step("Dock icon on") { NSApp.setActivationPolicy(.regular) },
        step("app activated") { NSApp.activate(ignoringOtherApps: true) },
        step("Dock icon off") { NSApp.setActivationPolicy(.accessory) },
        step("launcher shown again") { Model.shared.show() },
    ]

    static func start() {
        // Never leave a half-started copy behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
            say("gave up after 45 s")
            exit(1)
        }
        next(0)
    }

    private static func next(_ index: Int) {
        guard index < steps.count else {
            NSApp.terminate(nil)
            return
        }
        let current = steps[index]
        current.act {
            after(0.5) {
                let window = NSWindow(
                    contentRect: NSRect(x: 200, y: 200, width: 320, height: 120),
                    styleMask: [.titled, .closable], backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                window.title = "OpenCast window check"
                window.orderFrontRegardless()
                after(0.5) {
                    let panel = NSApp.windows.first { $0 is IslandPanel && $0.isVisible }
                    let launcher = panel.map { WindowTrial.onScreen($0) ? ", launcher shown" : ", launcher NOT shown" } ?? ""
                    say("\(WindowTrial.onScreen(window) ? "shown    " : "NOT shown") after: \(current.name)\(launcher)")
                    window.close()
                    next(index + 1)
                }
            }
        }
    }

    private static func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
    }

    nonisolated private static func say(_ line: String) {
        print("  \(line)")
        fflush(stdout)
    }
}
