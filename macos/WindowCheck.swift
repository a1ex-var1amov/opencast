import AppKit

/// AppKit's `isVisible` can be true while the window server shows nothing (seen with
/// Settings on macOS 27.2). This asks the window server after each open. When the window
/// is not on screen it tries one change at a time and logs which one brought it up.
enum WindowCheck {
    private static weak var watched: NSWindow?
    private static var run = 0

    private static let fixes: [(name: String, apply: (NSWindow) -> Void)] = [
        ("ordered front again", { w in
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
        }),
        ("on every Space", { w in
            w.orderOut(nil)
            w.collectionBehavior.remove(.moveToActiveSpace)
            w.collectionBehavior.insert(.canJoinAllSpaces)
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
        }),
        ("without a Dock icon", { w in
            w.orderOut(nil)
            NSApp.setActivationPolicy(.accessory)
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
        }),
        ("above other apps", { w in
            w.orderOut(nil)
            w.level = .floating
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
        }),
    ]

    /// Call on the main thread, right after the window was opened.
    static func opened(_ window: NSWindow) {
        watched = window
        run += 1
        check(after: nil, next: 0, run: run)
    }

    /// A window closed in the meantime must not be brought back.
    static func closed(_ window: NSWindow?) {
        if window === watched { watched = nil }
    }

    private static func check(after fix: String?, next: Int, run id: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard id == run, let window = watched, !window.isMiniaturized else { return }
            let up = onScreen(window)
            if up, fix == nil { return }
            let what = fix.map { "after “\($0)”" } ?? "after opening"
            Telemetry.event("warn", "window check: \(window.title) \(up ? "on screen" : "NOT on screen") \(what): \(state(window))")
            guard !up, next < fixes.count else { return }
            fixes[next].apply(window)
            check(after: fixes[next].name, next: next + 1, run: id)
        }
    }

    private static func onScreen(_ window: NSWindow) -> Bool {
        guard window.windowNumber > 0 else { return false }
        let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber)) as? [[String: Any]]
        return rows?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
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
