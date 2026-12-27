import AppKit
import SwiftUI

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

    private static var opened: NSWindow?
    private static var listed = false

    /// The kind of window Settings uses, ordered front with nothing else done to it.
    private static func plain(_ behavior: NSWindow.CollectionBehavior = [], content: NSView? = nil) {
        closeOpened()
        let window = PresentedWindow(
            contentRect: NSRect(x: 600, y: 200, width: 680, height: 540),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "OpenCast window check"
        window.collectionBehavior.insert(behavior)
        if let content { window.contentView = content }
        opened = window
    }

    private static func closeOpened() {
        opened?.close()
        opened = nil
    }

    private static let steps: [Step] = [
        // Every part up to here passed one by one on macOS 27.2.1, also with the launcher
        // shown and hidden, the Dock icon on and off, and the app activated.
        Step(name: "launch, as before") { next in
            OpenCastStatusBar.shared.install()
            ClipboardHistory.shared.install()
            Model.shared.install()
            // Off the main thread, as at a normal launch: hotkeys register back on it.
            DispatchQueue.global(qos: .userInitiated).async {
                opencast_start(opencastCallback)
                DispatchQueue.main.async {
                    Model.shared.refreshSettings()
                    Model.shared.ready = true
                    Model.shared.show()
                    Model.shared.search()
                    next()
                }
            }
        },
        step("hotkeys checked, icons loaded") {
            Model.shared.checkHotkeys()
            Model.shared.prefetchAppIcons()
        },
        step("snippets loaded") { SnippetExpander.shared.reload() },
        step("config watched") {
            ConfigWatcher.shared.start(configDir: Engine.call(["op": "configDir"])["path"] as? String ?? "")
        },
        step("calendar read") { if Schedule.shared.authorized { Schedule.shared.refresh(force: true) } },
        step("warnings shown") {
            Model.shared.showWarnings(Engine.call(["op": "warnings"])["warnings"] as? [String] ?? [])
        },
        step("launcher hidden for a window") {
            Model.shared.show()
            Model.shared.hide(openingWindow: true)
        },
        step("window that moves to this Space") {
            plain([.moveToActiveSpace])
            opened?.orderFrontRegardless()
        },
        step("window allowed over full screen") {
            plain([.moveToActiveSpace, .fullScreenAuxiliary])
            opened?.orderFrontRegardless()
        },
        step("window made key") {
            plain()
            opened?.makeKeyAndOrderFront(nil)
        },
        step("window made key, launcher up") {
            Model.shared.show()
            plain()
            opened?.makeKeyAndOrderFront(nil)
            opened?.orderFrontRegardless()
        },
        step("window opened by WindowPresenter") {
            Model.shared.show()
            plain()
            if let opened { WindowPresenter.open(opened) }
        },
        step("that window closed") {
            WindowPresenter.closed(opened)
            closeOpened()
        },
        step("Settings form in a plain window") {
            plain(content: NSHostingView(rootView: SettingsView(state: SettingsState.shared)))
            opened?.orderFrontRegardless()
        },
        step("Settings values loaded") { SettingsState.shared.load() },
        step("form closed") { closeOpened() },
        step("window switcher dismissed") { WindowSwitcher.shared.dismiss() },
        step("Settings opened") {
            Model.shared.show()
            Model.shared.hide(openingWindow: true)
            SettingsWindowController.shared.show()
        },
    ]

    static func start() {
        // Never leave a half-started copy behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            say("gave up after 60 s")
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
                    let shown = WindowTrial.onScreen(window)
                    let others = NSApp.windows.filter { $0.isVisible && $0 !== window && ($0 is IslandPanel || $0 is PresentedWindow) }
                    let notes = others.map { other -> String in
                        let name = other is IslandPanel ? "launcher" : "its window"
                        return ", \(name) \(WindowTrial.onScreen(other) ? "shown" : "NOT shown")"
                    }
                    say("\(shown ? "shown    " : "NOT shown") after: \(current.name)\(notes.joined())")
                    if !shown, !listed {
                        listed = true
                        WindowTrial.inventory().forEach { say("    \($0)") }
                    }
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
