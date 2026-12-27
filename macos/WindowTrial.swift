import AppKit

/// Opens small windows of different kinds, one at a time, and reports which ones the window
/// server puts on screen. Runs inside OpenCast when one of its windows stays off screen, and
/// as a program of its own from ./probe-settings.command, to tell the app from the Mac.
enum WindowTrial {
    struct Kind {
        let name: String
        /// Run as a normal app with a Dock icon, or as a menu bar app.
        let regular: Bool
        let make: () -> NSWindow
    }

    private static let box = NSRect(x: 200, y: 200, width: 320, height: 120)

    static let kinds: [Kind] = [
        Kind(name: "titled window, Dock app", regular: true) {
            NSWindow(contentRect: box, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        },
        Kind(name: "titled window, menu bar app", regular: false) {
            NSWindow(contentRect: box, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        },
        Kind(name: "resizable titled window, Dock app", regular: true) {
            NSWindow(contentRect: box, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        },
        Kind(name: "titled non-activating panel, menu bar app", regular: false) {
            NSPanel(contentRect: box, styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        },
        Kind(name: "borderless panel, menu bar app", regular: false) {
            NSPanel(contentRect: box, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        },
    ]

    /// Main thread. `report` gets one line per kind, `done` runs after the last.
    static func run(_ index: Int = 0, report: @escaping (String) -> Void, done: @escaping () -> Void) {
        guard index < kinds.count else {
            done()
            return
        }
        let kind = kinds[index]
        let policy: NSApplication.ActivationPolicy = kind.regular ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
        // The policy change settles first, so it cannot be what hides the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let window = kind.make()
            window.isReleasedWhenClosed = false
            window.title = "OpenCast window check"
            if kind.regular { NSApp.activate(ignoringOtherApps: true) }
            window.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                report("\(onScreen(window) ? "shown    " : "NOT shown") \(kind.name)")
                window.close()
                run(index + 1, report: report, done: done)
            }
        }
    }

    /// What the window server shows, not what AppKit believes (`isVisible`).
    static func onScreen(_ window: NSWindow) -> Bool {
        // Menu bar item windows can carry numbers that are not window server ids.
        guard window.windowNumber > 0, let id = CGWindowID(exactly: window.windowNumber) else { return false }
        let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
        return rows?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    /// Every window this process has, for the log.
    static func inventory() -> [String] {
        NSApp.windows.map { window in
            let size = NSStringFromSize(window.frame.size)
            let state = "visible \(window.isVisible), \(onScreen(window) ? "shown" : "NOT shown")"
            return "\(type(of: window)) \(size) level \(window.level.rawValue) \(state)"
        }
    }
}
