// Live AppKit checks for the panel and our windows. Compiled by ./test-appkit.command.
// These create real windows — Bool flags in panel-logic tests missed Tahoe.
import AppKit
import Foundation

@main
enum AppKitSettingsTests {
    static func main() {
        var checks = 0
        var failures = 0

        func check(_ ok: Bool, _ what: String) {
            checks += 1
            if ok {
                print("  ok   \(what)")
            } else {
                failures += 1
                print(" FAIL  \(what)")
            }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        /// Deliver real events, so activation and key changes land as they do in the app.
        func pump(_ seconds: TimeInterval = 0.2) {
            let end = Date(timeIntervalSinceNow: seconds)
            while Date() < end {
                if let e = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { app.sendEvent(e) }
            }
        }

        func press(_ key: String, code: UInt16, _ mods: NSEvent.ModifierFlags = [], in window: NSWindow) {
            guard let e = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code
            ) else { return }
            app.sendEvent(e)
        }

        // As in the app: the menu bar item is one of our windows, and Edit supplies ⌘V.
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.title = "O"
        let mainMenu = NSMenu()
        let edit = NSMenuItem()
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu?.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        mainMenu.addItem(edit)
        app.mainMenu = mainMenu
        pump()
        print("  info our windows at rest: \(app.windows.map { "\(type(of: $0)) visible=\($0.isVisible)" })")

        // MARK: The panel takes the keyboard and leaves the front app active

        let island = IslandPanel()
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        island.contentView?.addSubview(field)
        island.setFrame(NSRect(x: 100, y: 100, width: 400, height: 120), display: true)
        /// `isActive` also turns true for a non-activating panel with the keyboard; the system's
        /// own record of the front app is what menus, pasting and focus follow.
        func front() -> NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
        let before = front()
        print("  info front app: \(before?.localizedName ?? "none")")
        check(before != nil && before != .current, "another app is in front before the panel opens")
        island.presentWithoutActivating()
        pump()
        check(island.isVisible, "panel is up")
        check(island.isKeyWindow, "panel has the keyboard")
        check(front() == before, "opening the panel leaves that app in front")
        island.makeFirstResponder(field)
        press("a", code: 0, in: island)
        check(island.fieldEditor(false, for: nil)?.string == "a", "typing reaches the field while another app is active")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("bc", forType: .string)
        press("v", code: 9, .command, in: island)
        check(island.fieldEditor(false, for: nil)?.string == "abc", "⌘V pastes into the field while another app is active")
        island.orderOut(nil)
        pump()
        check(!island.isKeyWindow && !app.isActive && front() == before, "closing the panel leaves nothing to hand back")

        // MARK: Every titled window comes up over an open panel, whatever state the app is in

        func window(_ title: String) -> PresentedWindow {
            let w = PresentedWindow(
                contentRect: NSRect(x: 80, y: 80, width: 240, height: 160),
                styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
            )
            w.isReleasedWhenClosed = false
            w.title = title
            return w
        }
        let settings = window("OpenCast Settings Test")
        let notes = window("OpenCast Notes Test")

        // The panel closes itself when it loses the keyboard. Our window has to be up by then.
        var gaps = 0
        let blur = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: island, queue: .main
        ) { _ in if WindowPresenter.frontWindow() == nil { gaps += 1 } }

        island.presentWithoutActivating()
        pump()
        WindowPresenter.open(settings)
        pump()
        check(settings.isVisible, "Settings is visible after opening over the panel")
        check(!island.isVisible, "opening a window orders the panel out so it cannot cover it")
        check(gaps == 0, "Settings is already up when the panel loses the keyboard")
        check(settings.level == .normal, "Settings is a normal window, not above other apps")
        check(WindowPresenter.frontWindow() === settings, "the front window is Settings, not the menu bar item")

        app.hide(nil)
        pump()
        WindowPresenter.open(settings)
        pump()
        check(settings.isVisible && !app.isHidden, "Settings opens when the app was hidden")

        app.hide(nil)
        pump()
        island.presentWithoutActivating()
        pump()
        check(island.isVisible && !app.isHidden, "the panel opens when the app was hidden")

        notes.level = .floating
        notes.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        WindowPresenter.open(notes)
        pump()
        check(notes.isVisible && notes.level == .floating, "pinned Notes opens and stays pinned")

        WindowPresenter.closed(settings)
        settings.close()
        check(app.activationPolicy() == .regular, "closing one window keeps the app regular while another is up")
        WindowPresenter.closed(notes)
        notes.close()
        check(app.activationPolicy() == .accessory, "closing the last window goes back to menu bar only")
        NotificationCenter.default.removeObserver(blur)

        // MARK: Source gate — StatusBar must not assumeIsolated / Task after menu

        let statusBar = (try? String(contentsOfFile: "macos/StatusBar.swift", encoding: .utf8)) ?? ""
        check(!statusBar.contains("MainActor.assumeIsolated {"),
              "StatusBar.swift does not call MainActor.assumeIsolated (traps on Tahoe)")
        check(!statusBar.contains("Task { @MainActor"),
              "StatusBar.swift does not use Task { @MainActor } after menu hops")
        check(statusBar.contains("SettingsWindowController.shared.show()"),
              "menu Settings calls SettingsWindowController.show inline")
        check(!MenuBarSymbol.usesAssumeIsolatedAfterMenu,
              "policy: no assumeIsolated after AppKit menu hops")
        check(!MenuBarSymbol.usesTaskAfterMenu,
              "policy: no Task after AppKit menu hops")

        for file in ["SettingsWindow", "NotesEditor", "CompareModels", "DebugPanel"] {
            let source = (try? String(contentsOfFile: "macos/\(file).swift", encoding: .utf8)) ?? ""
            check(source.contains("WindowPresenter.open(") && source.contains("WindowPresenter.closed("),
                  "\(file).swift opens and closes through WindowPresenter")
        }

        // MARK: One status glyph — outline idle, filled while Stay Awake is on
        func centerAlpha(_ image: NSImage) -> CGFloat {
            guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return -1 }
            return rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.alphaComponent ?? -1
        }
        let idle = MenuBarSymbol.statusImage(awake: false)
        let awake = MenuBarSymbol.statusImage(awake: true)
        check(idle.isTemplate && awake.isTemplate, "status glyph is a template image in both states")
        check(idle.size == awake.size, "idle and awake glyphs share one size so the item never shifts")
        check(centerAlpha(idle) < 0.1 && centerAlpha(awake) > 0.9,
              "idle star is hollow at the centre, awake star is filled")
        check(awake.accessibilityDescription == "OpenCast", "status glyph keeps the OpenCast accessibility name")

        island.close()

        print()
        if failures == 0 {
            print("\(checks)/\(checks) AppKit window checks passed")
            exit(0)
        } else {
            print("\(failures)/\(checks) AppKit window checks failed")
            exit(1)
        }
    }
}
