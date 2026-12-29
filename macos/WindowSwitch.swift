import Foundation

/// One window the switcher might show. The panel fills this in; the rules stay here.
struct SwitchWindow: Equatable {
    var id: UInt32
    var pid: Int32
    var title: String
    var space: UInt64?
    var screen: Int?
    var minimized: Bool
    var hidden: Bool
    /// 0 is the normal window layer. Anything else is the menu bar, the desktop, or an overlay.
    var layer: Int
    /// 0 is the front window. Higher is further back.
    var rank: Int
    /// Points. 0 when the size is unknown (a minimized window).
    var width: Double = 800
    var height: Double = 600
    /// Owning app. Empty in tests that do not care.
    var app: String = ""
    /// On the current screen. Other Spaces and ordered-out leftovers are not.
    var onscreen: Bool = true
}

enum SwitchSet: String, Equatable {
    case all, app, space, screen
}

struct SwitchFilter: Equatable {
    var set: SwitchSet
    var frontPid: Int32
    var activeSpace: UInt64
    var pointerScreen: Int
    var ourPid: Int32
}

enum SwitchStep: Equatable {
    case next, previous, left, right, up, down
}

/// What the key thread remembers between events. It decides on its own, so a Tab or a
/// release typed before the overlay is up still counts.
struct SwitchSession {
    /// Which hold this is. The main thread may still be closing an earlier one.
    private(set) var id = 0
    private(set) var showing = false
    private var holdBits: UInt64 = 0
    /// The key that opened this hold. Pressing it again moves on, like Tab.
    private var openKey: UInt16 = 48
    /// Hold mode. Search mode opens the launcher list and leaves the keys alone.
    var hold = true

    mutating func next(
        keyDown: Bool, keyCode: UInt16, modifierBits: UInt64, shift: Bool, chords: [(String, SwitchSet)]
    ) -> SwitcherAction {
        let action = Switcher.action(
            showing: showing, holdBits: holdBits, openKey: openKey, keyDown: keyDown, keyCode: keyCode,
            modifierBits: modifierBits, shift: shift, chords: chords
        )
        switch action {
        case .begin(let set):
            id += 1
            if hold, let spec = chords.first(where: { $0.1 == set })?.0 {
                showing = true
                openKey = keyCode
                holdBits = HotkeyChord.modifierBits(of: spec)
            }
        case .commit, .cancel, .yield: end(id)
        default: break
        }
        return action
    }

    mutating func end(_ session: Int) {
        guard session == id else { return }
        showing = false
        holdBits = 0
    }
}

/// What one key does while the switcher is closed or the overlay is up.
enum SwitcherAction: Equatable {
    case pass
    case swallow
    case begin(SwitchSet)
    case move(SwitchStep)
    case close
    case minimize
    case quit
    case cancel
    case commit
    /// Close the overlay and let this key through. Command chords stay with the system.
    case yield
}

/// Which windows a shortcut keeps, where the highlight starts, and how it moves.
enum Switcher {
    /// Ordinary windows, most recently focused first, reduced by the shortcut.
    /// OpenCast's own windows and anything off the normal layer are dropped.
    /// A minimized or hidden window with no known place stays in `all` and `app`
    /// and is left out of `space` and `screen`.
    static func visible(_ windows: [SwitchWindow], _ filter: SwitchFilter) -> [SwitchWindow] {
        windows
            .filter { $0.pid != filter.ourPid && $0.layer == 0 && worthShowing($0) && matches($0, filter) }
            .sorted { $0.rank < $1.rank }
    }

    /// A window the user can switch to. On this screen, with a title.
    /// Menu-bar strips are about 30pt tall and status dots are under 80pt.
    /// The Finder desktop, password popovers, and off-screen leftovers are not windows.
    static func worthShowing(_ window: SwitchWindow) -> Bool {
        if window.minimized { return true }
        if !window.onscreen { return false }
        if window.app == "AutoFill" { return false }
        if window.app == "Finder", window.title == "Desktop" { return false }
        if window.height <= 40 || window.width < 80 { return false }
        if window.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        return true
    }

    /// The previously focused window, so one step switches back. The first window when
    /// the front app has none at the head of the list (its windows are minimized, or on
    /// another screen): that one is already the previous window.
    static func startIndex(_ windows: [SwitchWindow], frontPid: Int32) -> Int {
        guard windows.count > 1, let first = windows.first else { return 0 }
        return first.pid == frontPid && !first.minimized ? 1 : 0
    }

    /// Columns for a style. Thumbnails wrap at 4, and a shorter list uses only the
    /// columns it fills so a cell stays one size. Icons are one row. Titles are one column.
    static func columns(style: String, count: Int) -> Int {
        switch style {
        case "titles": 1
        case "icons": max(count, 1)
        default: min(4, max(count, 1))
        }
    }

    /// Move, wrapping, so every window can be reached. An empty list stays at 0.
    /// Up and down on a single row land on the same cell.
    static func move(count: Int, columns: Int, from: Int, step: SwitchStep) -> Int {
        guard count > 0 else { return 0 }
        let cols = max(columns, 1)
        let delta: Int
        switch step {
        case .next, .right: delta = 1
        case .previous, .left: delta = -1
        case .down: delta = cols
        case .up: delta = -cols
        }
        return ((from + delta) % count + count) % count
    }

    /// After a window leaves the list, the highlight stays on the one that slid into
    /// its place, or the new last window when the last one left.
    static func clampIndex(count: Int, selected: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(selected, 0), count - 1)
    }

    /// Hold: Tab or the key that opened it, arrows, W, M, Q, Escape, and releasing the modifiers.
    /// Command is never taken: Cmd+Tab stays the app switcher.
    /// Closed: a matching key-down opens that set. Anything else is left alone,
    /// including W, M, and Q, so search mode can type them.
    static func action(
        showing: Bool, holdBits: UInt64, openKey: UInt16 = 48, keyDown: Bool, keyCode: UInt16,
        modifierBits: UInt64, shift: Bool, chords: [(String, SwitchSet)]
    ) -> SwitcherAction {
        // Same bit HotkeyChord uses for Command.
        let command: UInt64 = 1 << 20
        if showing {
            if keyDown, modifierBits & command != 0 { return .yield }
            let held = holdBits == 0 || modifierBits & holdBits == holdBits
            if !keyDown {
                if !held { return .commit }
                return .pass
            }
            // A missed key-up must not keep swallowing the keyboard.
            if !held { return .commit }
            if keyCode == 53 { return .cancel }
            if keyCode == 48 || keyCode == openKey { return .move(shift ? .previous : .next) }
            switch keyCode {
            case 123: return .move(.left)
            case 124: return .move(.right)
            case 125: return .move(.down)
            case 126: return .move(.up)
            case 13: return .close
            case 46: return .minimize
            case 12: return .quit
            default: return .swallow
            }
        }
        guard keyDown, let hit = chords.first(where: {
            HotkeyChord.matches($0.0, keyCode: keyCode, modifierBits: modifierBits)
        }) else { return .pass }
        return .begin(hit.1)
    }

    /// Why a window is not in view. Minimized wins, then hidden. A window on another
    /// display is in view, though its Space is not the active one.
    static func badge(_ window: SwitchWindow) -> String? {
        if window.minimized { return "Minimized" }
        if window.hidden { return "Hidden" }
        return nil
    }

    private static func matches(_ window: SwitchWindow, _ filter: SwitchFilter) -> Bool {
        switch filter.set {
        case .all: true
        case .app: window.pid == filter.frontPid
        case .space: window.space == filter.activeSpace
        case .screen: window.screen == filter.pointerScreen
        }
    }
}
