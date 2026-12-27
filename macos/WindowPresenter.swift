import AppKit

/// Titled windows from an LSUIElement / `.accessory` app need this or
/// `makeKeyAndOrderFront` is a no-op on Tahoe (window never appears).
final class PresentedWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The one way Settings, Notes, Compare Models and Debug come on screen and go
/// away. Isolated from Engine / SwiftUI so `./test-appkit.command` can create
/// real windows and fail the release.
///
/// Not `@MainActor`: Settings opens from AppKit menu actions, which are on the
/// main thread but not always on the MainActor executor.
enum WindowPresenter {
    /// Set at launch to `WindowCheck`, which this file cannot name: the tests compile it alone.
    static var didOpen: ((NSWindow) -> Void)?
    static var didClose: ((NSWindow?) -> Void)?

    static func open(_ window: NSWindow, app: NSApplication = NSApp) {
        // The app must be unhidden and regular before the window can be keyed.
        app.unhide(nil)
        if app.activationPolicy() != .regular {
            app.setActivationPolicy(.regular)
        }
        app.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        // A pinned window is on every Space already; AppKit throws on both flags.
        if !window.collectionBehavior.contains(.canJoinAllSpaces) {
            window.collectionBehavior.insert(.moveToActiveSpace)
        }
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // The islands float above normal windows and would cover this one. They go
        // last, so the app is never without a window in between.
        for island in app.windows where island is IslandPanel && island.isVisible {
            island.orderOut(nil)
        }
        didOpen?(window)
    }

    /// Back to menu-bar-only once the last window closes. Call from `windowWillClose`.
    static func closed(_ window: NSWindow?, app: NSApplication = NSApp) {
        didClose?(window)
        if frontWindow(app, except: window) == nil {
            app.setActivationPolicy(.accessory)
        }
    }

    /// A visible window the user can work in. The menu bar item and the overlays are
    /// also in `NSApp.windows`, but they are borderless; `FirstWindow` is transparent.
    static func frontWindow(_ app: NSApplication = NSApp, except: NSWindow? = nil) -> NSWindow? {
        app.windows.first { $0.isVisible && $0.alphaValue > 0 && $0.styleMask.contains(.titled) && $0 !== except }
    }
}
