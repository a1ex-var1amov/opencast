import AppKit

/// AppKit's `isVisible` can be true while the window server shows nothing (seen with
/// Settings on macOS 27.2.1). This asks the window server after each open. When the window
/// is not on screen it logs its state, and once per launch which kinds of window do show.
enum WindowCheck {
    private static weak var watched: NSWindow?
    private static var run = 0
    private static var tried = false

    /// Call on the main thread, right after the window was opened.
    static func opened(_ window: NSWindow) {
        watched = window
        run += 1
        let id = run
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard id == run, let window = watched, !window.isMiniaturized, !WindowTrial.onScreen(window) else { return }
            Telemetry.event("warn", "window check: \(window.title) NOT on screen: \(state(window))")
            guard !tried else { return }
            tried = true
            WindowTrial.inventory().forEach { Telemetry.event("warn", "window check: has \($0)") }
            WindowTrial.run(report: { Telemetry.event("warn", "window check: \($0)") }, done: {
                NSApp.setActivationPolicy(WindowPresenter.frontWindow() == nil ? .accessory : .regular)
            })
        }
    }

    /// A window closed in the meantime is not a failure.
    static func closed(_ window: NSWindow?) {
        if window === watched { watched = nil }
    }

    private static func state(_ window: NSWindow) -> String {
        let active: UInt64 = Spaces.activeMid() ?? 0
        let space: UInt64 = window.windowNumber > 0 ? Spaces.spaceByWindow()[UInt32(window.windowNumber)] ?? 0 : 0
        let fullscreen: Bool = Spaces.list().first { $0.mid == active }?.fullscreen ?? false
        let drawn: Bool = window.occlusionState.contains(.visible)
        var parts: [String] = []
        parts.append("number \(window.windowNumber), visible \(window.isVisible), key \(window.isKeyWindow), drawn \(drawn)")
        parts.append("on active Space \(window.isOnActiveSpace), Space \(space), active Space \(active), full screen \(fullscreen)")
        parts.append("app active \(NSApp.isActive), hidden \(NSApp.isHidden), policy \(NSApp.activationPolicy().rawValue)")
        parts.append("behavior \(window.collectionBehavior.rawValue), level \(window.level.rawValue), alpha \(window.alphaValue)")
        return parts.joined(separator: ", ")
    }
}
