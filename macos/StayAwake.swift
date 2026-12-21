import AppKit
import CoreLocation
import CoreWLAN
import IOKit.ps
import IOKit.pwr_mgt

/// Stay Awake. The rules live in `opencast-core/src/awake.rs`: this file gathers what
/// the Mac looks like right now, asks the engine what should be on, and holds it
/// (IOKit power assertions, no `caffeinate` child process).
/// Lives in the OpenCast status menu as a submenu (one icon, not two).
///
/// Not `@MainActor`-isolated so AppKit can invoke `@objc` menu actions on Tahoe;
/// everything except `panicRelease` runs on the main thread all the same.
final class StayAwakeController: NSObject {
    static let shared = StayAwakeController()

    /// The engine's answer: what should be held on, and why.
    struct Desired: Equatable {
        var system = false
        var display = false
        var lid = false
        var nudge = false
        var reason = ""
        var endsAt: Date?
        /// A trigger is switched off until its conditions reset.
        var held = false
    }

    private(set) var desired = Desired()
    /// The sudoers rule is installed, so `sudo -n pmset` works. False until the first check returns.
    private(set) var lidSetup = false
    private(set) var setupChecked = false
    /// `pmset disablesleep` is currently 1 because of us.
    private var lidOn = false
    /// Set once the marker has been read, so the first apply can turn a leftover lid back off.
    private var lidKnown = false
    /// Bumped so a pmset that finishes after Quit or a newer request is ignored.
    private var lidGen = 0
    /// `[stay_awake]` as the engine serializes it (snake_case keys).
    private var config: [String: Any] = [:]
    private var system: IOPMAssertionID = 0
    private var display: IOPMAssertionID = 0
    private var tick: Timer?
    private var endTimer: Timer?
    private var watching = false
    private lazy var location = CLLocationManager()

    func bool(_ key: String) -> Bool { config[key] as? Bool ?? false }
    func number(_ key: String) -> Int { config[key] as? Int ?? 0 }
    var triggers: [[String: Any]] { config["triggers"] as? [[String: Any]] ?? [] }
    private var wantsWifi: Bool { triggers.contains { $0["wifi"] is String } }
    private var wantsClock: Bool {
        triggers.contains { $0["from"] != nil || $0["to"] != nil || $0["days"] != nil }
    }

    /// "Until 6:30 PM · 45m left, display on"; "Off" when nothing is held.
    var summary: String {
        guard desired.system else { return desired.held ? "Off (trigger held)" : "Off" }
        var text = desired.reason
        if let end = desired.endsAt {
            let left = max(0, Int(end.timeIntervalSinceNow) + 59) / 60
            let time = DateFormatter.localizedString(from: end, dateStyle: .none, timeStyle: .short)
            text = "Until \(time) · " + (left >= 60 ? "\(left / 60)h \(left % 60)m left" : "\(left)m left")
        }
        if desired.display { text += ", display on" }
        if desired.lid { text += ", lid closed" }
        return text
    }

    /// Title for the OpenCast menu entry: state at a glance.
    var menuTitle: String { desired.system ? "Stay Awake: \(summary)" : "Stay Awake" }

    // MARK: Deciding

    /// New `[stay_awake]` from the engine (boot, Settings, a config edit).
    func configure(_ raw: [String: Any]) {
        config = raw
        watch()
        if setupChecked {
            evaluate()
        } else {
            refreshLidSetup()
        }
    }

    /// Ask the engine what should be on and hold exactly that. `command` is a session
    /// command (`off`, `resume`, `45m`, `until 18:30`, `while Zoom`); the return is its error.
    @discardableResult
    func evaluate(set command: String? = nil) -> String? {
        var call: [String: Any] = ["op": "awake", "facts": facts()]
        if let command { call["set"] = command }
        let r = Engine.call(call)
        var d = Desired()
        d.system = r["system"] as? Bool ?? false
        d.display = r["display"] as? Bool ?? false
        d.lid = r["lid"] as? Bool ?? false
        d.nudge = r["nudge"] as? Bool ?? false
        d.reason = r["reason"] as? String ?? ""
        d.held = r["held"] as? Bool ?? false
        if let end = r["ends_at"] as? Double { d.endsAt = Date(timeIntervalSince1970: end) }
        apply(d)
        if let note = r["note"] as? String {
            Telemetry.event("info", "stay-awake: \(note)")
            // ponytail: a toast, seen only with the panel up. A user notification if these get missed.
            DispatchQueue.main.async { Model.shared.flash(note, error: false, thenHide: false) }
        }
        return r["error"] as? String
    }

    /// Flip one of the `[stay_awake]` switches and apply it to the running session.
    func toggle(_ key: String) {
        let on = !bool(key)
        if key == "appear_active", on, !AXIsProcessTrusted() {
            DispatchQueue.main.async { Model.shared.permissionToast("Appear Active", needs: "Accessibility") }
        }
        let r = Engine.call(["op": "configSet", "table": "stay_awake", "key": key, "value": on])
        if let error = r["error"] as? String {
            Telemetry.event("error", "stay-awake \(key): \(error)")
            return
        }
        config[key] = on
        evaluate()
    }

    private func apply(_ d: Desired) {
        hold(&system, kIOPMAssertionTypePreventUserIdleSystemSleep, d.system)
        hold(&display, kIOPMAssertionTypePreventUserIdleDisplaySleep, d.display)
        if d != desired { Telemetry.event("info", "stay-awake \(d.system ? "on" : "off") \(d.reason) display \(d.display)") }
        desired = d
        endTimer?.invalidate()
        endTimer = nil
        if let end = d.endsAt {
            endTimer = Timer.scheduledTimer(withTimeInterval: max(1, end.timeIntervalSinceNow + 0.5), repeats: false) {
                [weak self] _ in self?.evaluate()
            }
        }
        // The clock and the Wi-Fi name send no notification; everything else does.
        let needsTick = d.system || wantsWifi || wantsClock
        if needsTick, tick == nil {
            tick = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.ticked() }
        } else if !needsTick {
            tick?.invalidate()
            tick = nil
        }
        OpenCastStatusBar.shared.setAwake(d.system)
        guard setupChecked else { return }
        if !lidKnown {
            lidOn = Self.markerExists()
            lidKnown = true
        }
        if d.lid != lidOn { setLid(d.lid) }
    }

    /// `sudo -n -l` on a background queue, then decide again with the real `lid_setup`.
    private func refreshLidSetup() {
        DispatchQueue.global(qos: .utility).async {
            let ok = Self.sudoAllowsPmset()
            DispatchQueue.main.async {
                self.lidSetup = ok
                self.setupChecked = true
                self.evaluate()
            }
        }
    }

    /// Install or delete `/etc/sudoers.d/opencast-stay-awake`. `done` is the error, on the main thread.
    func installLidSetup(done: @escaping (String?) -> Void) {
        let r = Engine.call(["op": "lidRule", "user": NSUserName()])
        if let error = r["error"] as? String {
            done(error)
            return
        }
        guard let rule = r["rule"] as? String, !rule.isEmpty else {
            done("no sudoers rule")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let failed = Self.installRule(rule)
            let ok = failed == nil && Self.sudoAllowsPmset()
            if failed == nil, !ok { _ = Self.removeRuleFile() }
            DispatchQueue.main.async {
                self.lidGen += 1
                self.lidSetup = ok
                self.setupChecked = true
                self.evaluate()
                done(ok ? nil : (failed ?? "The sudo rule did not take effect, so it was removed."))
            }
        }
    }

    func removeLidSetup(done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Self.pmset(false)
            Self.mark(false)
            let failed = Self.removeRuleFile()
            let still = Self.sudoAllowsPmset()
            DispatchQueue.main.async {
                self.lidGen += 1
                self.lidOn = false
                self.lidSetup = still
                self.setupChecked = true
                self.evaluate()
                done(still ? (failed ?? "The sudo rule is still installed.") : failed)
            }
        }
    }

    private func setLid(_ on: Bool) {
        lidGen += 1
        let gen = lidGen
        DispatchQueue.global(qos: .utility).async {
            let ok = Self.pmset(on)
            DispatchQueue.main.async {
                guard gen == self.lidGen else { return }
                if ok {
                    self.lidOn = on
                    Self.mark(on)
                } else {
                    Telemetry.event("error", "stay-awake lid: pmset disablesleep \(on ? 1 : 0) failed")
                }
            }
        }
    }

    private func ticked() {
        evaluate()
        if desired.nudge { nudge() }
    }

    /// `PreventUserIdleSystemSleep` is what `caffeinate -i` takes; the display type is `caffeinate -d`.
    private func hold(_ id: inout IOPMAssertionID, _ type: String, _ on: Bool) {
        if on, id == 0 {
            let status = IOPMAssertionCreateWithName(
                type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "OpenCast Stay Awake" as CFString, &id
            )
            if status != kIOReturnSuccess {
                id = 0
                Telemetry.event("error", "stay-awake \(type) failed \(status)")
            }
        } else if !on, id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }

    // MARK: Appear Active

    /// Chat apps read the session's idle clock. After two minutes without input, move the
    /// pointer one pixel and back; while the user is typing or pointing this never fires.
    private func nudge() {
        let any = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
        guard idle >= 120, AXIsProcessTrusted(), let here = CGEvent(source: nil)?.location else { return }
        for dx in [1.0, 0.0] {
            CGEvent(
                mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: here.x + dx, y: here.y), mouseButton: .left
            )?.post(tap: .cghidEventTap)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let after = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
            Diagnostics.log("appear active: idle \(Int(idle)) s before the nudge, \(String(format: "%.1f", after)) s after")
        }
    }

    // MARK: Facts

    private func facts() -> [String: Any] {
        let now = Date()
        let parts = Calendar.current.dateComponents([.hour, .minute, .weekday], from: now)
        let (onPower, battery) = power()
        var f: [String: Any] = [
            "now": Int(now.timeIntervalSince1970),
            "local_minutes": (parts.hour ?? 0) * 60 + (parts.minute ?? 0),
            // Calendar counts from Sunday = 1; the engine from Monday = 0.
            "weekday": ((parts.weekday ?? 2) + 5) % 7,
            "on_power": onPower,
            "external_display": NSScreen.screens.contains { screen in
                let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                return id.map { CGDisplayIsBuiltin($0.uint32Value) == 0 } ?? false
            },
            "apps": NSWorkspace.shared.runningApplications.flatMap {
                [$0.localizedName, $0.bundleIdentifier].compactMap { $0?.lowercased() }
            },
            "lid_setup": lidSetup,
        ]
        if let battery { f["battery"] = battery }
        // Only read when a trigger asks: the name is behind Location permission.
        if wantsWifi, let name = Self.wifiName { f["wifi"] = name }
        return f
    }

    private func power() -> (onPower: Bool, battery: Int?) {
        let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let onPower = IOPSGetProvidingPowerSourceType(blob).takeUnretainedValue() as String == kIOPMACPowerKey
        var battery: Int?
        for source in IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef] {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let charge = d[kIOPSCurrentCapacityKey] as? Int,
                  let full = d[kIOPSMaxCapacityKey] as? Int, full > 0
            else { continue }
            battery = charge * 100 / full
        }
        return (onPower, battery)
    }

    /// The joined network, or nil without one (or without Location permission).
    static var wifiName: String? { CWWiFiClient.shared().interface()?.ssid() }

    var locationGranted: Bool {
        ![.notDetermined, .denied, .restricted].contains(location.authorizationStatus)
    }

    /// macOS gives the Wi-Fi name only to apps allowed to use Location.
    func requestLocation() { location.requestWhenInUseAuthorization() }

    /// Everything that can change the answer and says so: power, displays, apps coming and going.
    private func watch() {
        guard !watching else { return }
        watching = true
        if let source = IOPSNotificationCreateRunLoopSource({ _ in StayAwakeController.shared.soon() }, nil) {
            CFRunLoopAddSource(CFRunLoopGetMain(), source.takeRetainedValue(), .defaultMode)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(soon), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(soon), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    /// Notifications arrive in bursts (a dock connects power and a display at once), and an
    /// app that just quit is still listed for a moment: decide once, slightly later.
    @objc private func soon() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(evaluateNow), object: nil)
        perform(#selector(evaluateNow), with: nil, afterDelay: 0.5)
    }

    @objc private func evaluateNow() { evaluate() }

    // MARK: Lifecycle

    /// Quit: let go of the assertions. The session itself stays saved and resumes at next launch.
    func shutdown() {
        tick?.invalidate()
        endTimer?.invalidate()
        if lidOn || Self.markerExists() {
            lidGen += 1
            _ = Self.pmset(false)
            Self.mark(false)
            lidOn = false
        }
        panicRelease()
    }

    /// Panic hook and signal exit. No AppKit.
    func panicRelease() {
        for id in [system, display] where id != 0 { IOPMAssertionRelease(id) }
        system = 0
        display = 0
    }

    /// Sleep can drop an assertion while the menu still says the Mac should stay awake.
    func reassertIfNeeded() {
        guard desired.system else { return }
        panicRelease()
        evaluate()
    }

    func debugLine() -> String {
        "stay-awake \(desired.system ? summary : "off") assertions \(system)/\(display) lid \(lidOn)"
    }

    // MARK: Lid closed

    /// Empty file while `disablesleep` is 1, so the next launch turns it off after a force-quit.
    private static var markerURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/opencast/lid-on")
    }

    static func markerExists() -> Bool { FileManager.default.fileExists(atPath: markerURL.path) }

    static func mark(_ on: Bool) {
        if on {
            try? FileManager.default.createDirectory(
                at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: markerURL.path, contents: Data())
        } else {
            try? FileManager.default.removeItem(at: markerURL)
        }
    }

    /// `sudo -n` so a missing rule fails instead of prompting. Off the main thread, except on Quit.
    @discardableResult
    static func pmset(_ on: Bool) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    static func sudoAllowsPmset() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "-l"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            return false
        }
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.contains("/usr/bin/pmset") && text.contains("disablesleep")
    }

    private static func installRule(_ rule: String) -> String? {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("opencast-stay-awake.sudoers")
        do {
            try rule.write(to: tmp, atomically: true, encoding: .utf8)
        } catch {
            return error.localizedDescription
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let src = tmp.path
        guard !src.contains("'"), !src.contains("\"") else { return "temp path cannot be quoted" }
        return admin(
            "/usr/sbin/visudo -cf '\(src)' && /bin/cp '\(src)' /etc/sudoers.d/opencast-stay-awake && /usr/sbin/chown root:wheel /etc/sudoers.d/opencast-stay-awake && /bin/chmod 0440 /etc/sudoers.d/opencast-stay-awake"
        )
    }

    private static func removeRuleFile() -> String? {
        admin("/bin/rm -f /etc/sudoers.d/opencast-stay-awake")
    }

    /// One administrator prompt. Nil when the shell exited 0.
    private static func admin(_ shell: String) -> String? {
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus == 0 { return nil }
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "cancelled"
            return msg.isEmpty ? "cancelled" : msg
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Menu

    /// Session choices shared by the status submenu and the launcher list.
    static let presets: [(title: String, command: String)] = [
        ("Off", "off"), ("Indefinite", "indefinite"), ("30 minutes", "30m"), ("1 hour", "1h"), ("3 hours", "3h"),
    ]
    static let switches: [(title: String, key: String)] = [
        ("Keep Display On", "keep_display"), ("Lid Closed", "lid"), ("Appear Active", "appear_active"),
    ]

    /// Submenu for the OpenCast status menu. Built fresh on every open
    /// (`menuNeedsUpdate`), so the checkmarks and the countdown are always current.
    func submenu() -> NSMenu {
        let menu = NSMenu()
        if desired.system || desired.held {
            let state = NSMenuItem(title: summary, action: nil, keyEquivalent: "")
            state.isEnabled = false
            menu.addItem(state)
            menu.addItem(.separator())
        }
        for preset in Self.presets {
            let item = add(menu, preset.title, #selector(pick(_:)), preset.command)
            let current = desired.system ? (desired.reason == "Indefinite" ? "indefinite" : "") : "off"
            item.state = preset.command == current ? .on : .off
        }
        add(menu, "Custom…", #selector(custom), nil)
        menu.addItem(.separator())
        for option in Self.switches {
            if option.key == "lid", !lidSetup {
                add(menu, "Lid Closed…", #selector(openTriggers), nil)
                continue
            }
            add(menu, option.title, #selector(flip(_:)), option.key).state = bool(option.key) ? .on : .off
        }
        menu.addItem(.separator())
        if desired.held { add(menu, "Resume Triggers", #selector(pick(_:)), "resume") }
        add(menu, "Triggers…", #selector(openTriggers), nil)
        return menu
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ value: String?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        menu.addItem(item)
        return item
    }

    // Inline on main: async can be lost during menu teardown on Tahoe.
    @objc private func pick(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        evaluate(set: command)
    }

    @objc private func flip(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        toggle(key)
    }

    // `afterDelay: 0` is the hop that survives menu teardown (see OpenCastStatusBar.afterMenu).
    @objc private func custom() { perform(#selector(customNow), with: nil, afterDelay: 0) }
    @objc private func openTriggers() { perform(#selector(openTriggersNow), with: nil, afterDelay: 0) }

    @objc private func customNow() {
        DispatchQueue.main.async { Model.shared.apply(.query("awake ")) }
    }

    @objc private func openTriggersNow() {
        SettingsWindowController.shared.show(tab: .awake)
    }
}
