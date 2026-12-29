import AppKit
import ScreenCaptureKit
import SwiftUI

/// One window the overlay or the launcher list can focus.
struct LiveWindow: Identifiable {
    var id: UInt32 { info.id }
    var info: SwitchWindow
    var app: String
    var bundlePath: String?
    var element: AXUIElement?
    var icon: NSImage?
    var badge: String?

    var title: String {
        let t = info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? app : t
    }

    var subtitle: String? {
        if title == app { return badge }
        if let badge { return "\(app) · \(badge)" }
        return app
    }
}

/// The switcher's event tap. macOS holds every key press on this Mac until the tap answers,
/// so it answers on its own thread and never waits for the panel's main thread.
private final class SwitcherKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var chords: [(String, SwitchSet)] = []
    private var state = SwitchSession()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    private static let loop: CFRunLoop = {
        let ready = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var loop: CFRunLoop!
        let thread = Thread {
            loop = CFRunLoopGetCurrent()
            // A run loop with nothing in it returns at once; this keeps it waiting between taps.
            RunLoop.current.add(NSMachPort(), forMode: .common)
            ready.signal()
            while true { CFRunLoopRunInMode(.defaultMode, 1e10, false) }
        }
        thread.name = "opencast.switcher-keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return loop
    }()

    var installed: Bool { lock.withLock { tap != nil } }

    func configure(chords: [(String, SwitchSet)], hold: Bool) {
        lock.withLock {
            self.chords = chords
            state.hold = hold
        }
    }

    /// False when macOS refuses the tap (no Accessibility).
    func install(chords: [(String, SwitchSet)], hold: Bool) -> Bool {
        remove()
        configure(chords: chords, hold: hold)
        let mask = [CGEventType.keyDown, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, user in
                guard let user else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<SwitcherKeys>.fromOpaque(user).takeUnretainedValue()
                return me.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
            },
            // The switcher is a singleton, so this outlives the tap.
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        lock.withLock {
            tap = port
            self.source = source
        }
        CFRunLoopAddSource(Self.loop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    func remove() {
        let (port, old) = lock.withLock { () -> (CFMachPort?, CFRunLoopSource?) in
            defer { tap = nil; source = nil }
            return (tap, source)
        }
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let old { CFRunLoopRemoveSource(Self.loop, old, .commonModes) }
    }

    /// The overlay for this hold is gone. A newer hold is left alone.
    func end(_ session: Int) { lock.withLock { state.end(session) } }

    /// True when the event should not reach the front app.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = lock.withLock({ tap }) { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let (action, session) = lock.withLock {
            let action = state.next(
                keyDown: type == .keyDown, keyCode: code, modifierBits: flags.rawValue,
                shift: flags.contains(.maskShift), chords: chords
            )
            return (action, state.id)
        }
        switch action {
        case .pass: return false
        case .swallow: return true
        default: break
        }
        DispatchQueue.main.async { WindowSwitcher.shared.perform(action, session: session) }
        // The key-up that commits, and a Command shortcut, still belong to the front app.
        return action != .commit && action != .yield
    }
}

/// Alt-Tab. The rules live in `WindowSwitch.swift`. This gathers windows, watches
/// the four shortcuts, and either holds an overlay or opens the launcher list.
@MainActor
@Observable
final class WindowSwitcher {
    static let shared = WindowSwitcher()

    private(set) var windows: [LiveWindow] = []
    private(set) var selected = 0
    private(set) var showing = false
    private(set) var style = "thumbnails"
    private(set) var images: [UInt32: NSImage] = [:]

    private var openMode = "hold"
    private var chords: [(spec: String, set: SwitchSet)] = []
    private var byId: [UInt32: LiveWindow] = [:]
    /// The hold on screen, as `keys` numbered it.
    private var session = 0
    @ObservationIgnored private let keys = SwitcherKeys()
    private var installedSpecs: [String] = []
    private var toldTrust = false
    private var askedCapture = false
    private var toldCapture = false
    private var pictureGen = 0

    /// `[window_switcher]` as the engine sends it. Empty chords are skipped.
    func configure(_ raw: [String: Any]) {
        openMode = raw["open"] as? String ?? "hold"
        style = raw["style"] as? String ?? "thumbnails"
        let sets: [(String, SwitchSet)] = [("all", .all), ("app", .app), ("space", .space), ("screen", .screen)]
        chords = sets.compactMap { key, set in
            guard let spec = raw[key] as? String, !spec.isEmpty else { return nil }
            return (spec, set)
        }
        installTap()
    }

    func shutdown() { removeTap() }

    // MARK: Keys

    private func installTap(toast: Bool = true) {
        let specs = chords.map(\.spec)
        if specs == installedSpecs, keys.installed {
            // Only the open mode or style changed.
            keys.configure(chords: chords.map { ($0.spec, $0.set) }, hold: openMode != "search")
            return
        }
        removeTap()
        installedSpecs = []
        guard !specs.isEmpty else { return }
        guard WindowManager.accessibilityTrusted else {
            if toast, !toldTrust {
                toldTrust = true
                Model.shared.permissionToast("Window switcher", needs: "Accessibility")
            }
            return
        }
        guard keys.install(chords: chords.map { ($0.spec, $0.set) }, hold: openMode != "search") else {
            if !toldTrust {
                toldTrust = true
                Model.shared.permissionToast("Window switcher", needs: "Accessibility")
            }
            return
        }
        installedSpecs = specs
    }

    private func removeTap() { keys.remove() }

    /// Accessibility was granted or revoked, including after Re-check replaces this build's grant.
    /// Quiet: the Settings note already explains a reset, and a revocation has its own toast.
    func noteTrust() {
        installedSpecs = []
        if WindowManager.accessibilityTrusted { installTap(toast: false) } else { removeTap() }
    }

    /// Screen Recording came back. The next open takes pictures again.
    func noteCapture() {
        guard PermissionAccess.screenRecordingWorks() else { return }
        askedCapture = false
        toldCapture = false
    }

    /// What `keys` decided, on the main thread and in the order typed.
    fileprivate func perform(_ action: SwitcherAction, session: Int) {
        if case .begin(let set) = action {
            begin(set: set, session: session)
            return
        }
        // Left over from a hold that is already gone (Settings opened, a window was clicked).
        guard showing, session == self.session else { return }
        switch action {
        case .move(let step): move(step)
        case .close: act(.close)
        case .minimize: act(.minimize)
        case .quit: act(.quit)
        case .commit: commit()
        case .cancel, .yield: cancel()
        case .begin, .pass, .swallow: break
        }
    }

    /// Settings (and anything else) must not open under a stuck overlay.
    func dismiss() { hideOverlay() }

    // MARK: Opening

    private func begin(set: SwitchSet, session: Int) {
        guard WindowManager.accessibilityTrusted else {
            keys.end(session)
            Model.shared.permissionToast("Window switcher", needs: "Accessibility")
            return
        }
        let filter = SwitchFilter(
            set: set,
            frontPid: frontPid(),
            activeSpace: Spaces.activeMid() ?? 0,
            pointerScreen: pointerScreen(),
            ourPid: ProcessInfo.processInfo.processIdentifier
        )
        let list = gather(filter)
        windows = list
        byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        selected = Switcher.startIndex(list.map(\.info), frontPid: filter.frontPid)
        images = [:]
        if openMode == "search" {
            showSearch()
            return
        }
        self.session = session
        showing = true
        // A quick tap switches back without the overlay flashing up.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.overlayDelay) { [weak self] in
            guard let self, self.showing, self.session == session else { return }
            self.showOverlay()
            if self.style == "thumbnails" { self.loadPictures() }
        }
    }

    private static let overlayDelay = 0.1

    private func frontPid() -> Int32 {
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? me
        if front != me { return front }
        return Model.shared.previousApp?.processIdentifier ?? front
    }

    private func pointerScreen() -> Int {
        let point = NSEvent.mouseLocation
        return WindowManager.orderedScreens().firstIndex { $0.frame.contains(point) } ?? 0
    }

    private func showSearch() {
        let items = windows.map { w in
            ListItem(title: w.title, subtitle: w.subtitle, icon: w.bundlePath.map { "fileicon:\($0)" }, arg: String(w.id))
        }
        var options = ListOptions()
        if style == "icons" {
            options.view = "grid"
            options.columns = 6
        } else if style == "thumbnails" {
            options.view = "grid"
            options.columns = 4
        }
        let model = Model.shared
        model.showLocalList(
            id: "windows", title: "Windows", icon: "macwindow", items: items,
            action: { [weak self] id in
                guard let self, let wid = UInt32(exactly: id) else { return }
                model.hide()
                self.focus(id: wid)
            },
            options: options
        )
        model.selected = selected
        if style == "thumbnails" { loadPictures() }
    }

    func focus(id: UInt32) {
        guard let w = byId[id] else { return }
        focus(w)
    }

    func pick(_ index: Int) {
        guard windows.indices.contains(index) else { return }
        selected = index
        commit()
    }

    private func commit() {
        let w = windows.indices.contains(selected) ? windows[selected] : nil
        hideOverlay()
        guard let w else { return }
        // Raising inside the key-up arms WindowManager's click shield. Let the
        // modifier release finish, then focus on the next turn.
        DispatchQueue.main.async { self.focus(w) }
    }

    private func cancel() { hideOverlay() }

    private func focus(_ w: LiveWindow) {
        // Every window listed is in view on some display, or minimized and opens by itself,
        // so there is no Space to switch to first. Main before activating: the app then
        // comes forward with this window, not with the one it used last.
        if let element = w.element { WindowManager.makeMain(element) }
        NSRunningApplication(processIdentifier: w.info.pid)?.activate()
        if let element = w.element { WindowManager.focusWindow(element) }
    }

    private enum Act { case close, minimize, quit }

    private func act(_ kind: Act) {
        guard windows.indices.contains(selected) else { return }
        let w = windows[selected]
        switch kind {
        case .close:
            if let element = w.element { WindowManager.closeWindow(element) }
            dropSelected()
        case .minimize:
            if let element = w.element { WindowManager.minimizeWindow(element) }
            dropSelected()
        case .quit:
            let pid = w.info.pid
            NSRunningApplication(processIdentifier: pid)?.terminate()
            windows.removeAll { $0.info.pid == pid }
            byId = byId.filter { $0.value.info.pid != pid }
            selected = Switcher.clampIndex(count: windows.count, selected: selected)
        }
    }

    /// The next window slides into the highlight. The last one leaves the previous.
    private func dropSelected() {
        guard windows.indices.contains(selected) else { return }
        byId[windows[selected].id] = nil
        windows.remove(at: selected)
        selected = Switcher.clampIndex(count: windows.count, selected: selected)
    }

    private func move(_ step: SwitchStep) {
        selected = Switcher.move(
            count: windows.count,
            columns: Switcher.columns(style: style, count: windows.count),
            from: selected, step: step
        )
    }

    // MARK: Windows

    private func gather(_ filter: SwitchFilter) -> [LiveWindow] {
        // Only the on-screen list is promised front to back, so it sets the order.
        func list(_ option: CGWindowListOption) -> [[String: Any]] {
            (CGWindowListCopyWindowInfo(option, kCGNullWindowID) as? [[String: Any]]) ?? []
        }
        func number(_ row: [String: Any]) -> UInt32 { (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0 }
        let onscreenRows = list(.optionOnScreenOnly)
        let inView = Set(onscreenRows.map(number))
        let rows = onscreenRows + list(.optionAll).filter { !inView.contains(number($0)) }
        var pids = Set<Int32>()
        for row in rows {
            let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            // The front app's list needs no answer from the other apps.
            if filter.set == .app, pid != filter.frontPid { continue }
            if layer == 0, pid != 0, pid != filter.ourPid { pids.insert(pid) }
        }
        let axPids = Set(NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular || $0.activationPolicy == .accessory
        }.map(\.processIdentifier))
        var ax: [UInt32: (pid: Int32, element: AXUIElement, minimized: Bool, title: String)] = [:]
        for pid in pids where axPids.contains(pid) {
            for w in WindowManager.switcherWindows(pid: pid) {
                guard let id = Spaces.windowNumber(w.element) else { continue }
                ax[id] = (pid, w.element, w.minimized, w.title)
            }
        }
        let spaces = Spaces.spaceByWindow()
        var apps: [Int32: (name: String, path: String?, hidden: Bool, icon: NSImage?)] = [:]
        func app(_ pid: Int32) -> (name: String, path: String?, hidden: Bool, icon: NSImage?) {
            if let cached = apps[pid] { return cached }
            let running = NSRunningApplication(processIdentifier: pid)
            let name = running?.localizedName ?? "Window"
            let path = running?.bundleURL?.path
            let icon = path.map { NSWorkspace.shared.icon(forFile: $0) }
            let value = (name, path, running?.isHidden ?? false, icon)
            apps[pid] = value
            return value
        }
        var raw: [SwitchWindow] = []
        var extra: [UInt32: (app: String, path: String?, element: AXUIElement?, icon: NSImage?, hidden: Bool)] = [:]
        var seen = Set<UInt32>()
        var rank = 0
        for row in rows {
            let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let id = number(row)
            let alpha = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard layer == 0, pid != 0, id != 0, alpha > 0 else { continue }
            let axInfo = ax[id]
            let bounds = (row[kCGWindowBounds as String] as? NSDictionary).flatMap {
                CGRect(dictionaryRepresentation: $0 as CFDictionary)
            } ?? .zero
            let minimized = axInfo?.minimized ?? false
            if bounds.width < 1, bounds.height < 1, !minimized { continue }
            let owner = app(pid)
            let cgTitle = (row[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = cgTitle.isEmpty ? (axInfo?.title ?? "") : cgTitle
            let onscreen = (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            raw.append(SwitchWindow(
                id: id, pid: pid, title: title, space: spaces[id], screen: screenIndex(bounds),
                minimized: minimized, hidden: owner.hidden, layer: layer, rank: rank,
                width: bounds.width, height: bounds.height, app: owner.name, onscreen: onscreen
            ))
            extra[id] = (owner.name, owner.path, axInfo?.element, owner.icon, owner.hidden)
            seen.insert(id)
            rank += 1
        }
        // Minimized windows are often missing from the CG list. They still count.
        for (id, info) in ax where !seen.contains(id) {
            let owner = app(info.pid)
            raw.append(SwitchWindow(
                id: id, pid: info.pid, title: info.title, space: spaces[id], screen: nil,
                minimized: info.minimized, hidden: owner.hidden, layer: 0, rank: rank,
                app: owner.name, onscreen: false
            ))
            extra[id] = (owner.name, owner.path, info.element, owner.icon, owner.hidden)
            rank += 1
        }
        return Switcher.visible(raw, filter).map { info in
            let more = extra[info.id]
            return LiveWindow(
                info: info, app: more?.app ?? "Window", bundlePath: more?.path ?? nil,
                element: more?.element ?? nil, icon: more?.icon ?? nil,
                badge: Switcher.badge(info)
            )
        }
    }

    /// CGWindow bounds are top-left of the main display. Screens are bottom-left.
    private func screenIndex(_ bounds: CGRect) -> Int? {
        let primary = NSScreen.screens.first?.frame.maxY ?? 0
        let flipped = CGRect(x: bounds.minX, y: primary - bounds.maxY, width: bounds.width, height: bounds.height)
        let center = CGPoint(x: flipped.midX, y: flipped.midY)
        return WindowManager.orderedScreens().firstIndex { $0.frame.contains(center) }
    }

    // MARK: Pictures

    private func loadPictures() {
        pictureGen += 1
        let generation = pictureGen
        let ids = windows.map(\.id)
        if !askedCapture {
            askedCapture = true
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        }
        Task {
            let shots = await Self.capture(ids)
            guard generation == pictureGen else { return }
            if shots.isEmpty, !ids.isEmpty, !CGPreflightScreenCaptureAccess() { noteNoCapture() }
            images = shots
            var paths: [String: String] = [:]
            for (id, image) in shots {
                if let path = Self.png(image, id: id) { paths[String(id)] = path }
            }
            if !paths.isEmpty { Model.shared.updateWindowIcons(paths) }
        }
    }

    private func noteNoCapture() {
        guard !toldCapture else { return }
        toldCapture = true
        Model.shared.permissionToast("Window pictures", needs: "Screen Recording")
    }

    private static func capture(_ ids: [UInt32]) async -> [UInt32: NSImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        else { return [:] }
        var out: [UInt32: NSImage] = [:]
        for id in ids {
            guard let window = content.windows.first(where: { $0.windowID == id }) else { continue }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.width = 360
            config.height = 220
            config.showsCursor = false
            config.scalesToFit = true
            guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { continue }
            out[id] = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width), height: CGFloat(cg.height)))
        }
        return out
    }

    private static func png(_ image: NSImage, id: UInt32) -> String? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opencast-window-\(id).png")
        try? data.write(to: url)
        return url.path
    }

    // MARK: Overlay

    private func showOverlay() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = overlaySize(limit: frame.size)
        let rect = NSRect(
            x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
            width: size.width, height: size.height
        )
        let panel = panel ?? makePanel()
        panel.setFrame(rect, display: true)
        if OverlayPanelPolicy.orderFrontRegardless { panel.orderFrontRegardless() } else { panel.orderFront(nil) }
        self.panel = panel
    }

    private func hideOverlay() {
        showing = false
        keys.end(session)
        panel?.orderOut(nil)
    }

    private var panel: NSPanel?

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = NSColor.black.withAlphaComponent(OverlayPanelPolicy.backingAlpha)
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = NSHostingView(rootView: WindowSwitcherOverlay(switcher: self))
        return panel
    }

    private func overlaySize(limit: NSSize) -> NSSize {
        if windows.isEmpty { return NSSize(width: 280, height: 72) }
        switch style {
        case "titles":
            let height = min(limit.height * 0.7, CGFloat(windows.count) * 44 + 28)
            return NSSize(width: min(420, limit.width * 0.5), height: max(72, height))
        case "icons":
            return NSSize(width: min(limit.width * 0.8, 720), height: 156)
        default:
            let cols = CGFloat(Switcher.columns(style: style, count: windows.count))
            let rows = ceil(CGFloat(windows.count) / max(cols, 1))
            return NSSize(
                width: min(limit.width * 0.86, cols * 176 + 28),
                height: min(limit.height * 0.76, max(180, rows * 176 + 28))
            )
        }
    }
}

private struct WindowSwitcherOverlay: View {
    @Bindable var switcher: WindowSwitcher

    var body: some View {
        Group {
            if switcher.windows.isEmpty {
                Text("No windows")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
            } else if switcher.style == "titles" {
                titles
            } else if switcher.style == "icons" {
                icons
            } else {
                thumbnails
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var thumbnails: some View {
        let cols = Switcher.columns(style: "thumbnails", count: switcher.windows.count)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                    ForEach(Array(switcher.windows.enumerated()), id: \.element.id) { index, window in
                        cell(window, index: index).id(index)
                    }
                }
            }
            .onChange(of: switcher.selected) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
    }

    private var icons: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(switcher.windows.enumerated()), id: \.element.id) { index, window in
                        VStack(spacing: 6) {
                            icon(window, size: 48)
                            name(window)
                            if let badge = window.badge { badgeLabel(badge) }
                        }
                        .frame(width: 112)
                        .padding(.vertical, 8)
                        .background { plate(on: index == switcher.selected) }
                        .contentShape(Rectangle())
                        .onTapGesture { switcher.pick(index) }
                        .id(index)
                    }
                }
            }
            .onChange(of: switcher.selected) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
    }

    private var titles: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(switcher.windows.enumerated()), id: \.element.id) { index, window in
                        HStack(spacing: 8) {
                            icon(window, size: 20)
                            name(window, list: true)
                            Spacer(minLength: 8)
                            if let badge = window.badge { badgeLabel(badge) }
                        }
                        .padding(.horizontal, 8)
                        .frame(minHeight: 36)
                        .background { plate(on: index == switcher.selected) }
                        .contentShape(Rectangle())
                        .onTapGesture { switcher.pick(index) }
                        .id(index)
                    }
                }
            }
            .onChange(of: switcher.selected) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
    }

    private func cell(_ window: LiveWindow, index: Int) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                if let picture = switcher.images[window.id] {
                    Image(nsImage: picture)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                    icon(window, size: 16).padding(4)
                } else {
                    icon(window, size: 36)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 78)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            name(window)
            if let badge = window.badge { badgeLabel(badge) }
        }
        .padding(6)
        .background { plate(on: index == switcher.selected) }
        .contentShape(Rectangle())
        .onTapGesture { switcher.pick(index) }
        .accessibilityLabel([window.title, window.title == window.app ? nil : window.app, window.badge].compactMap { $0 }.joined(separator: ", "))
    }

    /// Window title, with the app name under it when the two differ.
    private func name(_ window: LiveWindow, list: Bool = false) -> some View {
        VStack(alignment: list ? .leading : .center, spacing: 0) {
            Text(window.title)
                .font(.system(size: list ? 13 : 12, weight: .medium))
                .lineLimit(list ? 1 : 2)
                .multilineTextAlignment(list ? .leading : .center)
            if window.title != window.app {
                Text(window.app)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func icon(_ window: LiveWindow, size: CGFloat) -> some View {
        Group {
            if let icon = window.icon {
                Image(nsImage: icon).resizable().frame(width: size, height: size)
            } else {
                Image(systemName: "macwindow").font(.system(size: size * 0.7))
            }
        }
    }

    private func badgeLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }

    private func plate(on: Bool) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(on ? Color.accentColor.opacity(0.18) : Color.clear)
            .overlay {
                if on {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.7), lineWidth: 1)
                }
            }
    }
}
