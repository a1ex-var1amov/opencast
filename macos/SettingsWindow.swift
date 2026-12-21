import AppKit
import AVFoundation
import Carbon.HIToolbox
import EventKit
import Security
import ServiceManagement
import Speech
import SwiftUI

/// A real settings window. Everything still lives in `config.toml` (this
/// window writes it with comments kept), so dotfiles keep working.
///
/// Not `@MainActor`: AppKit menu `@objc` callbacks on Tahoe are on the main
/// *thread* but not the MainActor executor — `MainActor.assumeIsolated` trapped
/// and `Task { @MainActor }` was dropped, so Settings never opened.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    var isOpen: Bool { window?.isVisible == true }

    func show(tab: SettingsTab? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        SettingsPresentation.prepareApp()

        if let tab { SettingsState.shared.tab = tab }
        let w = window ?? makeWindow()
        window = w
        if w.isMiniaturized { w.deminiaturize(nil) }
        place(w)
        // Show the window before SwiftUI is attached. Hosting the settings form
        // during the first order-front stalls the window server on macOS 27, and
        // the window never composites. The form goes in on the next turn.
        // Island panels stay up when the status item is clicked; order them out
        // or Settings opens behind them. A launcher hide can also land at the
        // end of this turn, so present again after the form is attached.
        let islands = NSApp.windows.filter { $0 is IslandPanel }
        SettingsPresentation.present(w, hiding: islands)
        DispatchQueue.main.async {
            WindowSwitcher.shared.dismiss()
            guard let window = self.window else { return }
            self.attachContent(window)
            self.place(window)
            SettingsPresentation.prepareApp()
            let islands = NSApp.windows.filter { $0 is IslandPanel }
            SettingsPresentation.present(window, hiding: islands)
            SettingsState.shared.load()
        }
    }

    private func makeWindow() -> NSWindow {
        let w = SettingsKeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        w.title = "OpenCast Settings"
        w.isReleasedWhenClosed = false
        w.isOpaque = true
        w.backgroundColor = .windowBackgroundColor
        w.alphaValue = 1
        w.delegate = self
        w.contentMinSize = NSSize(width: 680, height: 540)
        // A plain view for the first order-front. attachContent replaces it.
        w.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 680, height: 540))
        return w
    }

    private func attachContent(_ window: NSWindow) {
        if window.contentView is NSHostingView<SettingsView> { return }
        let host = NSHostingView(rootView: SettingsView(state: SettingsState.shared))
        // Default sizing follows the SwiftUI ideal size, which a ScrollView
        // reports as nothing. Keep the frame place() set.
        if #available(macOS 13.0, *) { host.sizingOptions = [] }
        window.contentView = host
    }

    /// Where the pointer is. `center()` uses the menu-bar screen, which may be
    /// the other display, and a collapsed frame stays off-screen forever.
    private func place(_ window: NSWindow) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = NSSize(width: 680, height: 540)
        window.setFrame(NSRect(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2,
            width: size.width,
            height: size.height
        ), display: true)
    }

    /// Coming back from System Settings: a shortcut turned off there should clear its warning here.
    func windowDidBecomeKey(_ notification: Notification) {
        SettingsState.shared.refreshHotkeyProblems()
    }

    func windowWillClose(_ notification: Notification) {
        // Back to menu-bar-only when no other OpenCast window is up.
        // Avoid Model/@MainActor here — same Tahoe isolation trap as the menu.
        let otherVisible = NSApp.windows.contains { $0 !== window && $0.isVisible }
        if !otherVisible {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", ai = "AI", awake = "Stay Awake", extensions = "Extensions"
    case permissions = "Permissions", about = "About"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .ai: "sparkles"
        case .awake: "cup.and.saucer"
        case .extensions: "puzzlepiece.extension"
        case .permissions: "lock.shield"
        case .about: "info.circle"
        }
    }
}

struct ProviderRow: Identifiable, Equatable {
    var id: String
    var kind: String
    var model: String
    var baseUrl: String?
    var hasKey: Bool
    var local: Bool
}

struct SnippetRow: Identifiable, Equatable {
    var id: String { keyword }
    var keyword: String
    var text: String
}

/// Not `@MainActor` — must be reachable from `SettingsWindowController.show`
/// which is called from AppKit `@objc` menu actions outside the MainActor.
@Observable
final class SettingsState {
    static let shared = SettingsState()

    var tab: SettingsTab = .general
    var general: [String: Any] = [:]
    var windowSwitcher: [String: Any] = [:]
    var providers: [ProviderRow] = []
    var snippets: [SnippetRow] = []
    var mcp: [McpServerRow] = []
    var configDir = ""
    var version = ""
    var synced = false
    var status = ""
    var hotkeyDraft = ""
    var hotkeyStatus = ""
    var updateRepoDraft = ""
    var updateRepoStatus = ""
    var permissionTick = 0
    /// Set when Re-check clears grants so this build can be added.
    var permissionNote = ""
    /// What registration reported, plus anything else found on the same keys.
    var hotkeyProblems: [String] = []

    /// macOS does not say when another app has registered the same hotkey: both registrations
    /// succeed. What can be known is checked here: macOS's own shortcuts on the same keys, and
    /// a second running copy of OpenCast.
    @discardableResult
    func refreshHotkeyProblems() -> [String] {
        let snap = Engine.call(["op": "debugSnapshot", "limit": 0])
        var lines = snap["hotkeyProblems"] as? [String] ?? []
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").count
        if copies > 1 {
            lines.append("\(copies) copies of OpenCast are running and compete for the same hotkeys; quit all but one")
        }
        var out: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&out) == noErr, let system = out?.takeRetainedValue() as? [[String: Any]] {
            let taken = Set(system.compactMap { entry -> String? in
                guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                      let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                      let mods = entry[kHISymbolicHotKeyModifiers as String] as? Int
                else { return nil }
                return HotkeyChord.canonical(keyCode: code, carbonModifiers: mods)
            })
            // The engine lists each key as "Cmd+Space → toggle".
            for spec in (snap["hotkeys"] as? [String] ?? []).compactMap({ $0.components(separatedBy: " → ").first })
            where taken.contains(HotkeyChord.canonical(spec)) {
                lines.append("\(spec) is also a macOS shortcut, so presses may not reach OpenCast; turn it off in System Settings → Keyboard → Keyboard Shortcuts")
            }
        }
        hotkeyProblems = lines
        return lines
    }

    var hotkeyTesting = false
    /// Why the last hotkey test failed; empty after a pass.
    var hotkeyTestNote = ""
    private var hotkeyTestRun = 0

    /// Wait for one press of the launcher hotkey and say whether it got here. Another app on the
    /// same key cannot be found by asking macOS, only by the press not arriving.
    func testHotkey() {
        hotkeyTestRun += 1
        let run = hotkeyTestRun
        hotkeyTesting = true
        hotkeyTestNote = ""
        hotkeyStatus = "Press \(hotkeyDraft) now…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            guard self.hotkeyTesting, run == self.hotkeyTestRun else { return }
            self.hotkeyTesting = false
            self.hotkeyStatus = "Not received"
            self.hotkeyTestNote = "\(self.hotkeyDraft) did not reach OpenCast within 6 seconds. If you pressed it, another app or a keyboard tool is taking that key: free it there, or record a different hotkey."
        }
    }

    /// Called on every launcher hotkey press. True when a test was waiting for it.
    func hotkeyArrived() -> Bool {
        guard hotkeyTesting else { return false }
        hotkeyTesting = false
        hotkeyStatus = "Received: \(hotkeyDraft) reaches OpenCast"
        return true
    }
    /// In-flight "Test connection" stream id (routed from Model.accept).
    var providerTestId: String?
    var providerTestStarted: Date?
    var providerTestStatus = ""

    func load() {
        // Synchronous: already on MainActor from show()/callers. A nested
        // Task { @MainActor } was dropped on Tahoe, leaving About version empty
        // and Settings toggles stuck on defaults.
        let r = Engine.call(["op": "configGet"])
        general = r["general"] as? [String: Any] ?? [:]
        windowSwitcher = r["windowSwitcher"] as? [String: Any] ?? [:]
        providers = (r["providers"] as? [[String: Any]] ?? []).map {
            ProviderRow(
                id: $0["id"] as? String ?? "",
                kind: $0["kind"] as? String ?? "",
                model: $0["model"] as? String ?? "",
                baseUrl: $0["baseUrl"] as? String,
                hasKey: $0["hasKey"] as? Bool ?? false,
                local: $0["local"] as? Bool ?? false
            )
        }
        snippets = (r["snippets"] as? [[String: Any]] ?? []).compactMap { row in
            guard let k = row["keyword"] as? String, let t = row["text"] as? String else { return nil }
            return SnippetRow(keyword: k, text: t)
        }
        mcp = (r["mcp"] as? [[String: Any]] ?? []).compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return McpServerRow(
                id: id,
                oauth: row["oauth"] as? Bool ?? false,
                signedIn: row["signedIn"] as? Bool ?? false
            )
        }
        configDir = r["configDir"] as? String ?? ""
        version = r["version"] as? String ?? ""
        synced = r["synced"] as? Bool ?? false
        hotkeyDraft = general["hotkey"] as? String ?? ""
        updateRepoDraft = general["update_repo"] as? String ?? ""
    }

    func bool(_ key: String) -> Bool { general[key] as? Bool ?? false }
    func string(_ key: String) -> String { general[key] as? String ?? "" }

    func set(_ key: String, _ value: Any) {
        general[key] = value
        // Sync write — nested Task { @MainActor } was dropped on Tahoe, so
        // toggles flipped in the UI but never reached config.toml.
        let r = Engine.call(["op": "configSet", "key": key, "value": value])
        status = (r["error"] as? String) ?? (r["text"] as? String ?? "Saved")
        if key == "hotkey" {
            hotkeyTestNote = ""
            refreshHotkeyProblems()
        }
        Task { @MainActor in
            Model.shared.refreshSettings()
            SnippetExpander.shared.reload()
        }
    }

    func switcher(_ key: String, fallback: String) -> String {
        let value = (windowSwitcher[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? fallback : value
    }

    /// Writes `[window_switcher]`. The shortcuts stay in the config file.
    func setSwitcher(_ key: String, _ value: String) {
        windowSwitcher[key] = value
        let r = Engine.call(["op": "configSet", "table": "window_switcher", "key": key, "value": value])
        status = (r["error"] as? String) ?? (r["text"] as? String ?? "Saved")
        Task { @MainActor in Model.shared.refreshSettings() }
    }

    /// Open config.toml; `--goto` only when Cursor/VS Code is the default .toml handler (P8-5).
    func openConfigSection(_ section: String? = nil) {
        let file = URL(fileURLWithPath: configDir).appendingPathComponent("config.toml")
        guard let section else {
            NSWorkspace.shared.open(file)
            return
        }
        var lineN: Int?
        if let text = try? String(contentsOf: file, encoding: .utf8) {
            for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let t = raw.trimmingCharacters(in: .whitespaces)
                let bare = t.hasPrefix("#")
                    ? String(t.dropFirst()).trimmingCharacters(in: .whitespaces) : t
                if bare == section || bare.hasPrefix(section + " ") {
                    lineN = i + 1
                    break
                }
            }
        }
        if let lineN {
            status = "\(section) is at line \(lineN)"
            if let app = NSWorkspace.shared.urlForApplication(toOpen: file) {
                let name = app.lastPathComponent
                let bins: [String]
                if name == "Cursor.app" {
                    bins = ["/usr/local/bin/cursor", "/opt/homebrew/bin/cursor"]
                } else if name == "Visual Studio Code.app" {
                    bins = ["/usr/local/bin/code", "/opt/homebrew/bin/code"]
                } else {
                    bins = []
                }
                if let bin = bins.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: bin)
                    p.arguments = ["--goto", "\(file.path):\(lineN)"]
                    try? p.run()
                    return
                }
            }
        } else {
            status = "\(section) — not found in config.toml"
        }
        NSWorkspace.shared.open(file)
    }

    func addSnippet(keyword: String, text: String) {
        Task.detached {
            let r = Engine.call(["op": "snippetAdd", "keyword": keyword, "text": text])
            await MainActor.run {
                SettingsState.shared.status = (r["error"] as? String) ?? (r["text"] as? String ?? "Saved")
                SettingsState.shared.load()
                SnippetExpander.shared.reload()
            }
        }
    }

    func removeSnippet(_ keyword: String) {
        Task.detached {
            let r = Engine.call(["op": "snippetRemove", "keyword": keyword])
            await MainActor.run {
                SettingsState.shared.status = (r["error"] as? String) ?? (r["text"] as? String ?? "Removed")
                SettingsState.shared.load()
                SnippetExpander.shared.reload()
            }
        }
    }

    func removeProvider(_ id: String) {
        Task.detached {
            let r = Engine.call(["op": "providerRemove", "id": id])
            await MainActor.run {
                SettingsState.shared.status = (r["error"] as? String) ?? "Removed \(id)"
                SettingsState.shared.load()
            }
        }
    }

    func addProvider(id: String, kind: String, baseUrl: String, model: String, key: String, makeDefault: Bool) {
        var provider: [String: Any] = ["id": id, "kind": kind, "model": model]
        if !baseUrl.trimmingCharacters(in: .whitespaces).isEmpty { provider["base_url"] = baseUrl }
        if !key.isEmpty {
            let service = "opencast-\(id)"
            guard Keychain.store(service: service, secret: key) else {
                status = "Could not save the key to the Keychain"
                return
            }
            provider["api_key_cmd"] = "security find-generic-password -s \(service) -w"
        }
        let preferDefault = makeDefault || providers.isEmpty
        Task.detached {
            let r = Engine.call(["op": "providerAdd", "provider": provider])
            if r["error"] == nil, preferDefault {
                _ = Engine.call(["op": "configSet", "key": "default_provider", "value": id])
            }
            await MainActor.run {
                let s = SettingsState.shared
                s.status = (r["error"] as? String) ?? "Added \(id)"
                if preferDefault { s.general["default_provider"] = id }
                s.load()
                Model.shared.refreshSettings()
            }
        }
    }

    /// Tiny stream ping; timing matches CompareModels (started → done).
    func testProvider(_ p: ProviderRow) {
        let id = UUID().uuidString
        providerTestId = id
        providerTestStarted = Date()
        providerTestStatus = "Testing…"
        Task.detached {
            var body: [String: Any] = [
                "op": "stream",
                "requestId": id,
                "messages": [["role": "user", "content": "Reply with exactly: ok"]],
                "provider": p.id,
                "tools": false,
                "profile": false,
            ]
            if !p.model.isEmpty { body["model"] = p.model }
            let r = Engine.call(body)
            if let e = r["error"] as? String {
                await MainActor.run {
                    let s = SettingsState.shared
                    s.providerTestId = nil
                    s.providerTestStatus = e
                    s.status = e
                }
            }
        }
    }

    func handleProviderTest(_ obj: [String: Any]?) -> Bool {
        guard let id = providerTestId, id == obj?["requestId"] as? String,
              let event = obj?["event"] as? [String: Any], let kind = event["type"] as? String
        else { return false }
        let elapsed = providerTestStarted.map { Date().timeIntervalSince($0) } ?? 0
        switch kind {
        case "done":
            providerTestId = nil
            let msg = String(format: "OK · %.1fs", elapsed)
            providerTestStatus = msg
            status = msg
        case "error":
            providerTestId = nil
            let msg = (event["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Failed"
            providerTestStatus = msg
            status = msg
        default:
            break
        }
        return true
    }
}

/// Keys are stored as generic passwords that both OpenCast and
/// `/usr/bin/security` (the `api_key_cmd` in config) may read without a prompt.
enum Keychain {
    static func store(service: String, secret: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecAttrAccount as String] = NSUserName()
        item[kSecValueData as String] = Data(secret.utf8)
        item[kSecAttrLabel as String] = "OpenCast · \(service)"
        if let access = access(label: service) {
            item[kSecAttrAccess as String] = access
        }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// Lets `/usr/bin/security` read the item without a prompt, which is how
    /// `api_key_cmd = "security find-generic-password …"` works from the engine.
    /// Apple marked these ACL APIs deprecated in 10.10 but never replaced them
    /// for this case; `kSecAttrAccess` on `SecItemAdd` is still the only way to
    /// name a second reader. The alternative would be keys in plain files.
    private static func access(label: String) -> SecAccess? {
        var apps: [SecTrustedApplication] = []
        var me: SecTrustedApplication?
        if SecTrustedApplicationCreateFromPath(nil, &me) == errSecSuccess, let me { apps.append(me) }
        var cli: SecTrustedApplication?
        if SecTrustedApplicationCreateFromPath("/usr/bin/security", &cli) == errSecSuccess, let cli { apps.append(cli) }
        var access: SecAccess?
        guard SecAccessCreate("OpenCast \(label)" as CFString, apps as CFArray, &access) == errSecSuccess else { return nil }
        return access
    }
}

struct SettingsView: View {
    @Bindable var state: SettingsState

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsTab.allCases, selection: Binding(get: { state.tab }, set: { if let t = $0 { state.tab = t } })) { tab in
                Label(tab.rawValue, systemImage: tab.symbol).tag(tab)
            }
            .listStyle(.sidebar)
            .frame(width: 170)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !state.status.isEmpty {
                        Text(state.status)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    switch state.tab {
                    case .general: GeneralPane(state: state)
                    case .ai: AIPane(state: state)
                    case .awake: StayAwakePane(state: state)
                    case .extensions: ExtensionsPane(state: state)
                    case .permissions: PermissionsPane(state: state)
                    case .about: AboutPane(state: state)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 680, minHeight: 540)
        .onChange(of: state.tab) { _, _ in state.status = "" }
    }
}

struct PaneSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
    }
}

private let hotkeyBeforeSpotlightKey = "opencast.hotkeyBeforeSpotlight"

private func openSpotlightShortcuts() {
    let urls = [
        "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Keyboard_Shortcuts_Spotlight",
        "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
    ]
    for s in urls {
        if let url = URL(string: s), NSWorkspace.shared.open(url) { return }
    }
}

@MainActor
private func claimCmdSpace(_ state: SettingsState) {
    let prev = state.hotkeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    if !prev.isEmpty, !HotkeyChord.isCmdSpace(prev) {
        UserDefaults.standard.set(prev, forKey: hotkeyBeforeSpotlightKey)
    }
    state.hotkeyDraft = "Cmd+Space"
    state.set("hotkey", "Cmd+Space")
    state.hotkeyStatus = "Saved Cmd+Space"
    openSpotlightShortcuts()
}

@MainActor
private func restoreSpotlightHotkey(_ state: SettingsState) {
    let saved = UserDefaults.standard.string(forKey: hotkeyBeforeSpotlightKey)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let next = (!saved.isEmpty && !HotkeyChord.isCmdSpace(saved)) ? saved : "Alt+Space"
    state.hotkeyDraft = next
    state.set("hotkey", next)
    state.hotkeyStatus = "Saved \(next)"
    openSpotlightShortcuts()
}

private struct GeneralPane: View {
    @Bindable var state: SettingsState
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var newKeyword = ""
    @State private var newText = ""

    private var hotkeyIsCmdSpace: Bool { HotkeyChord.isCmdSpace(state.hotkeyDraft) }

    var body: some View {
        PaneSection(title: "Launcher") {
            HStack {
                Text("Hotkey")
                Text(state.hotkeyDraft.isEmpty ? "Not set" : state.hotkeyDraft)
                    .font(.system(.body, design: .monospaced))
                    .frame(minWidth: 120, alignment: .leading)
                Button(Model.shared.recordingLauncherHotkey ? "Listening…" : "Record…") {
                    Model.shared.beginRecordLauncherHotkey()
                }
                .disabled(Model.shared.recordingLauncherHotkey)
                if hotkeyIsCmdSpace {
                    Button("Restore Spotlight") { restoreSpotlightHotkey(state) }
                } else {
                    Button("Use ⌘Space") { claimCmdSpace(state) }
                }
            }
            // A row of its own: beside the buttons above, the status squeezed their titles.
            HStack {
                Button(state.hotkeyTesting ? "Waiting…" : "Test") { state.testHotkey() }
                    .disabled(state.hotkeyTesting || state.hotkeyDraft.isEmpty || Model.shared.recordingLauncherHotkey)
                Text(state.hotkeyStatus.isEmpty ? "Press the hotkey after Test to see if it reaches OpenCast." : state.hotkeyStatus)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !state.hotkeyTestNote.isEmpty {
                Text(state.hotkeyTestNote).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Examples: Alt+Space, Cmd+Space, Ctrl+Alt+K, F18. With the hyper key on, Hyper+Space works too.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Also turn Spotlight’s ⌘Space off/on in the Shortcuts pane.")
                .font(.caption).foregroundStyle(.secondary)
            if !state.hotkeyProblems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Hotkey problems").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                    ForEach(state.hotkeyProblems, id: \.self) { line in
                        Text(line).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            Picker("Position", selection: Binding(get: { state.string("presentation") }, set: { state.set("presentation", $0) })) {
                Text("Island (top of screen)").tag("island")
                Text("Spotlight (centered)").tag("spotlight")
            }
            .pickerStyle(.radioGroup)
            Toggle("Launch at login", isOn: Binding(get: { loginItem }, set: { on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    loginItem = on
                } catch {
                    state.status = "Login item: \(error.localizedDescription)"
                }
            }))
        }
        PaneSection(title: "Keyboard") {
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Hyper key", isOn: Binding(get: { state.bool("hyperkey") }, set: { state.set("hyperkey", $0) }))
                Text("Caps Lock becomes ⌃⌥⌘⇧ when held; tap opens the launcher. Restart to apply.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        PaneSection(title: "Windows") {
            Picker("Open", selection: Binding(
                get: { state.switcher("open", fallback: "hold") },
                set: { state.setSwitcher("open", $0) }
            )) {
                Text("Hold").tag("hold")
                Text("Search").tag("search")
            }
            .pickerStyle(.radioGroup)
            Picker("Style", selection: Binding(
                get: { state.switcher("style", fallback: "thumbnails") },
                set: { state.setSwitcher("style", $0) }
            )) {
                Text("Thumbnails").tag("thumbnails")
                Text("Icons").tag("icons")
                Text("Titles").tag("titles")
            }
            .pickerStyle(.radioGroup)
            ChordField(title: "Every window", keyName: "all", fallback: "Alt+Tab", state: state)
            ChordField(title: "Front app", keyName: "app", fallback: "Alt+`", state: state)
            ChordField(title: "Active Space", keyName: "space", fallback: "Ctrl+Alt+Tab", state: state)
            ChordField(title: "Screen under the pointer", keyName: "screen", fallback: "Ctrl+Alt+`", state: state)
            Text("Hold the shortcut, Tab to move, release to focus. Command+Tab still switches apps. W closes, M minimizes, Q quits, Escape cancels. Return in a field saves it. A chord that matches the launcher hotkey is skipped.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        PaneSection(title: "Snippets") {
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Expand while typing", isOn: Binding(get: { state.bool("snippet_expansion") }, set: { state.set("snippet_expansion", $0) }))
                Text("Keywords that start with a symbol (like ;sig) expand in any app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if state.snippets.isEmpty {
                Text("None yet.").foregroundStyle(.secondary)
            }
            ForEach(state.snippets) { s in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.keyword).font(.system(size: 13, weight: .semibold))
                        Text(s.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Button(role: .destructive) { state.removeSnippet(s.keyword) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove snippet")
                }
                .padding(.vertical, 2)
            }
            HStack {
                TextField(";sig", text: $newKeyword).textFieldStyle(.roundedBorder).frame(width: 100)
                TextField("expansion text", text: $newText).textFieldStyle(.roundedBorder)
                Button("Add") {
                    let k = newKeyword.trimmingCharacters(in: .whitespaces)
                    let t = newText
                    guard !k.isEmpty, !t.isEmpty else { return }
                    state.addSnippet(keyword: k, text: t)
                    newKeyword = ""
                    newText = ""
                }
                .disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty || newText.isEmpty)
            }
        }
        PaneSection(title: "Config") {
            Text("Everything else is in config.toml. These open the file at the right section when Cursor or VS Code is your editor for .toml.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Open config.toml") { state.openConfigSection() }
                Button("Global hotkeys…") { state.openConfigSection("[[hotkeys]]") }
                Button("Snippets…") { state.openConfigSection("[[snippets]]") }
                Button("MCP servers…") { state.openConfigSection("[[mcp_servers]]") }
            }
            .controlSize(.small)
        }
        PaneSection(title: "Search") {
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Shortcuts.app", isOn: Binding(get: { state.bool("shortcuts") }, set: { state.set("shortcuts", $0) }))
                Text("Include Shortcuts.app shortcuts in search.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Next meeting", isOn: Binding(get: { state.bool("calendar") }, set: { state.set("calendar", $0) }))
                Text("Show the next meeting at the top of the launcher.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Login shell for scripts", isOn: Binding(get: { state.bool("script_login_shell") }, set: { state.set("script_login_shell", $0) }))
                Text("Run scripts through your login shell (Homebrew, nvm… on PATH).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        PaneSection(title: "iCloud Sync") {
            if state.synced {
                Label("config.toml, scripts, notes, layouts and pins sync through your synced folder", systemImage: "checkmark.icloud")
            } else {
                Text("Keep config.toml, scripts, notes, layouts and pins in iCloud Drive so every Mac shares them. Clipboard history, chats and usage stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Sync with iCloud Drive") {
                    Task.detached {
                        let r = Engine.call(["op": "execute", "id": "builtin:sync-icloud", "args": [String](), "quiet": true])
                        await MainActor.run {
                            SettingsState.shared.status = (r["text"] as? String) ?? (r["message"] as? String) ?? "Done"
                            SettingsState.shared.load()
                        }
                    }
                }
            }
        }
    }
}

private struct Preset: Identifiable {
    var id: String
    var kind: String
    var baseUrl: String
    var model: String
    var needsKey: Bool

    static let all: [Preset] = [
        Preset(id: "openai", kind: "openai", baseUrl: "", model: "gpt-5-mini", needsKey: true),
        Preset(id: "claude", kind: "anthropic", baseUrl: "", model: "claude-sonnet-5-5", needsKey: true),
        Preset(id: "gemini", kind: "gemini", baseUrl: "", model: "gemini-2.5-flash", needsKey: true),
        Preset(id: "openrouter", kind: "openai", baseUrl: "https://openrouter.ai/api/v1", model: "meta-llama/llama-3.3-70b-instruct", needsKey: true),
        Preset(id: "groq", kind: "openai", baseUrl: "https://api.groq.com/openai/v1", model: "llama-3.3-70b-versatile", needsKey: true),
        Preset(id: "ollama", kind: "openai", baseUrl: "http://localhost:11434/v1", model: "llama3.2", needsKey: false),
        Preset(id: "lmstudio", kind: "openai", baseUrl: "http://localhost:1234/v1", model: "local-model", needsKey: false),
        Preset(id: "custom", kind: "openai", baseUrl: "", model: "", needsKey: true),
    ]
}

private struct AIPane: View {
    @Bindable var state: SettingsState
    @State private var preset = Preset.all[1]
    @State private var newId = "claude"
    @State private var kind = "anthropic"
    @State private var baseUrl = ""
    @State private var model = "claude-sonnet-5-5"
    @State private var key = ""
    @State private var makeDefault = true

    private var addBlockedReason: String? {
        if newId.trimmingCharacters(in: .whitespaces).isEmpty { return "Id is required." }
        if model.trimmingCharacters(in: .whitespaces).isEmpty { return "Model is required." }
        return nil
    }

    var body: some View {
        PaneSection(title: "Providers") {
            if state.providers.isEmpty {
                Text("No providers yet. Add one below.").foregroundStyle(.secondary)
            }
            ForEach(state.providers) { p in
                HStack {
                    Button {
                        state.set("default_provider", p.id)
                    } label: {
                        Image(systemName: p.id == state.string("default_provider") ? "star.fill" : "star")
                            .foregroundStyle(p.id == state.string("default_provider") ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Make default")
                    .help("Make default")
                    VStack(alignment: .leading) {
                        Text(p.id).font(.system(size: 13, weight: .semibold))
                        Text("\(p.kind) · \(p.model)\(p.baseUrl.map { " · \($0)" } ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !p.hasKey && !p.local {
                        Text("no key").font(.caption).foregroundStyle(.orange)
                    }
                    Button("Test connection") { state.testProvider(p) }
                        .controlSize(.small)
                        .disabled(state.providerTestId != nil)
                    Button(role: .destructive) { state.removeProvider(p.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove provider")
                }
                .padding(.vertical, 2)
            }
            if !state.providerTestStatus.isEmpty {
                Text(state.providerTestStatus).font(.caption).foregroundStyle(.secondary)
            }
        }
        PaneSection(title: "Add a provider") {
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("Preset")
                    Picker("", selection: Binding(get: { preset.id }, set: { id in
                        if let p = Preset.all.first(where: { $0.id == id }) {
                            preset = p
                            newId = p.id == "custom" ? "" : p.id
                            kind = p.kind
                            baseUrl = p.baseUrl
                            model = p.model
                        }
                    })) {
                        ForEach(Preset.all) { Text($0.id).tag($0.id) }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Id")
                    TextField("claude", text: $newId).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Wire format")
                    Picker("", selection: $kind) {
                        Text("OpenAI-compatible").tag("openai")
                        Text("Anthropic").tag("anthropic")
                        Text("Gemini").tag("gemini")
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Base URL")
                    TextField("default for the wire format", text: $baseUrl).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Model")
                    TextField("model id your account serves", text: $model).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("API key")
                    SecureField(preset.needsKey ? "stored in your Keychain, never in config.toml" : "not needed for local servers", text: $key)
                        .textFieldStyle(.roundedBorder)
                }
            }
            Toggle("Make default", isOn: $makeDefault)
            Button("Add Provider") {
                state.addProvider(
                    id: newId.trimmingCharacters(in: .whitespaces),
                    kind: kind,
                    baseUrl: baseUrl,
                    model: model,
                    key: key,
                    makeDefault: makeDefault
                )
                key = ""
                makeDefault = false
            }
            .disabled(addBlockedReason != nil)
            if let reason = addBlockedReason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { makeDefault = state.providers.isEmpty }
    }
}

private struct ExtensionsPane: View {
    @Bindable var state: SettingsState

    var body: some View {
        McpServersPaneSection(state: state)
        PaneSection(title: "Script commands") {
            Text("Executable files in the scripts folder, with Raycast-style headers. `@opencast.mode list` makes a Script Filter.")
                .foregroundStyle(.secondary)
            Button("Open Scripts Folder") {
                NSWorkspace.shared.open(URL(fileURLWithPath: state.configDir).appendingPathComponent("scripts"))
            }
        }
    }
}

/// The preflight flags stay true for an older build of this bundle id. The
/// checks below ask the current process to do the thing the permission allows.
enum PermissionAccess {
    private static let bundleID = Bundle.main.bundleIdentifier ?? "dev.opencast.launcher"

    static func accessibilityWorks() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(
            AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &value)
        return err != .apiDisabled
    }

    /// Other apps' window titles are omitted when this process cannot record the screen.
    /// With no other app on screen, the preflight flag is the only signal left.
    static func screenRecordingWorks() -> Bool {
        guard CGPreflightScreenCaptureAccess() else { return false }
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        var others = 0
        for window in windows {
            let pid = window[kCGWindowOwnerPID as String] as? pid_t ?? 0
            guard pid != 0, pid != me else { continue }
            others += 1
            if let name = window[kCGWindowName as String] as? String, !name.isEmpty { return true }
        }
        return others == 0
    }

    /// Drops this bundle's grant so the prompt can add the running binary.
    static func reset(_ service: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, bundleID]
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

private struct PermissionsPane: View {
    @Bindable var state: SettingsState

    var body: some View {
        let _ = state.permissionTick
        PaneSection(title: "Permissions") {
            Text("OpenCast only asks for what a feature needs. Everything here works on-device.")
                .foregroundStyle(.secondary)
            PermissionRow(
                title: "Accessibility",
                detail: "Window management, the window switcher, Click Text, AI on selected text, paste, snippets, menu search, hyper key",
                granted: PermissionAccess.accessibilityWorks(),
                pane: "Privacy_Accessibility",
                request: { allow("Accessibility", title: "Accessibility", prompt: promptAccessibility) }
            )
            PermissionRow(
                title: "Screen Recording",
                detail: "Window pictures in the switcher, and attaching the screen to a chat.",
                granted: PermissionAccess.screenRecordingWorks(),
                pane: "Privacy_ScreenCapture",
                request: { allow("ScreenCapture", title: "Screen Recording") { _ = CGRequestScreenCaptureAccess() } }
            )
            PermissionRow(
                title: "Calendars",
                detail: "My Schedule and the next-meeting row",
                granted: EKEventStore.authorizationStatus(for: .event) == .fullAccess,
                pane: "Privacy_Calendars",
                request: {
                    allow("Calendar", title: "Calendars") {
                        Schedule.shared.requestAccess { _ in SettingsState.shared.permissionTick += 1 }
                    }
                }
            )
            PermissionRow(
                title: "Microphone",
                detail: "Dictation",
                granted: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                pane: "Privacy_Microphone",
                request: {
                    allow("Microphone", title: "Microphone") {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in
                            Task { @MainActor in SettingsState.shared.permissionTick += 1 }
                        }
                    }
                }
            )
            PermissionRow(
                title: "Speech Recognition",
                detail: "Dictation (on-device when your language supports it)",
                granted: SFSpeechRecognizer.authorizationStatus() == .authorized,
                pane: "Privacy_SpeechRecognition",
                request: {
                    allow("SpeechRecognition", title: "Speech Recognition") {
                        SFSpeechRecognizer.requestAuthorization { _ in
                            Task { @MainActor in SettingsState.shared.permissionTick += 1 }
                        }
                    }
                }
            )
            PermissionRow(
                title: "Location",
                detail: "Stay Awake triggers on a Wi-Fi network: macOS hides the network name without it",
                granted: StayAwakeController.shared.locationGranted,
                pane: "Privacy_LocationServices",
                request: { StayAwakeController.shared.requestLocation() }
            )
            PermissionRow(
                title: "Automation",
                detail: "macOS asks per browser the first time Ask About Page runs.",
                granted: nil,
                pane: "Privacy_Automation",
                request: {}
            )
            Button("Re-check") { recheck() }
            if !state.permissionNote.isEmpty {
                Text(state.permissionNote).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The button is only shown when the probe failed, so clear the stale grant first.
    private func allow(_ service: String, title: String, prompt: () -> Void) {
        if PermissionAccess.reset(service) {
            state.permissionNote = "Cleared \(title). Allow this version in the prompt."
        } else {
            state.permissionNote = "\(title) still belongs to an older OpenCast. Switch that row off and back on."
        }
        prompt()
        WindowSwitcher.shared.noteTrust()
        WindowSwitcher.shared.noteCapture()
        state.permissionTick += 1
    }

    private func recheck() {
        let rows: [(service: String, title: String, pane: String, works: () -> Bool, prompt: (() -> Void)?)] = [
            ("Accessibility", "Accessibility", "Privacy_Accessibility", PermissionAccess.accessibilityWorks, promptAccessibility),
            ("ScreenCapture", "Screen Recording", "Privacy_ScreenCapture", PermissionAccess.screenRecordingWorks, { _ = CGRequestScreenCaptureAccess() }),
            ("Calendar", "Calendars", "Privacy_Calendars", { EKEventStore.authorizationStatus(for: .event) == .fullAccess }, nil),
            ("Microphone", "Microphone", "Privacy_Microphone", { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }, nil),
            ("SpeechRecognition", "Speech Recognition", "Privacy_SpeechRecognition", { SFSpeechRecognizer.authorizationStatus() == .authorized }, nil),
        ]
        var cleared: [String] = []
        var stuck: [String] = []
        var stuckPane: String?
        for row in rows {
            guard !row.works() else { continue }
            if PermissionAccess.reset(row.service) {
                row.prompt?()
                cleared.append(row.title)
            } else {
                stuck.append(row.title)
                if stuckPane == nil { stuckPane = row.pane }
            }
        }
        if let stuckPane, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(stuckPane)") {
            NSWorkspace.shared.open(url)
        }
        if !stuck.isEmpty {
            state.permissionNote = "\(stuck.joined(separator: ", ")) still belongs to an older OpenCast. Switch that row off and back on."
        } else if !cleared.isEmpty {
            state.permissionNote = "Cleared \(cleared.joined(separator: ", ")). Allow this version, then Re-check."
        } else {
            state.permissionNote = "Checked this build."
        }
        WindowSwitcher.shared.noteTrust()
        WindowSwitcher.shared.noteCapture()
        state.permissionTick += 1
    }

    private func promptAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }
}

private struct PermissionRow: View {
    var title: String
    var detail: String
    /// `nil` has no granted state (Automation: macOS prompts per target app).
    var granted: Bool?
    var pane: String
    var request: () -> Void

    private var accessLabel: String {
        switch granted {
        case true: "\(title), granted. \(detail)"
        case false: "\(title), not granted. \(detail)"
        case nil: "\(title). \(detail)"
        }
    }

    var body: some View {
        let ok = granted == true
        HStack(alignment: .top) {
            HStack(alignment: .top) {
                Image(systemName: granted == nil ? "info.circle" : (ok ? "checkmark.circle.fill" : "circle.dashed"))
                    .foregroundStyle(ok ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessLabel)
            Spacer()
            if granted != true {
                Button(granted == nil ? "Open System Settings…" : "Allow…") {
                    request()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }
}

private struct AboutPane: View {
    @Bindable var state: SettingsState

    var body: some View {
        PaneSection(title: "OpenCast \(state.version)") {
            Text("Open-source launcher. MIT licensed. No account, no telemetry; the only network traffic is to the AI and MCP endpoints you configure.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Open Config Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: state.configDir)) }
                Button("OpenCast Keys") { Model.shared.perform("builtin:shortcuts") }
                Button("Welcome") { Model.shared.perform("builtin:welcome") }
                Button("Check for Updates") {
                    Task.detached {
                        let r = Engine.call(["op": "execute", "id": "builtin:check-updates", "args": [String](), "quiet": true])
                        await MainActor.run {
                            SettingsState.shared.status = (r["text"] as? String) ?? (r["message"] as? String) ?? ""
                        }
                    }
                }
            }
            .controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Releases from GitHub repo")
                    TextField("owner/repo", text: $state.updateRepoDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                        .onSubmit {
                            state.set("update_repo", state.updateRepoDraft)
                            state.updateRepoStatus = "Saved"
                        }
                }
                Text(state.updateRepoStatus.isEmpty ? "Press Return to save." : state.updateRepoStatus)
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Weekly update check", isOn: Binding(get: { state.bool("check_updates") }, set: { state.set("check_updates", $0) }))
                Text("Check for updates once a week.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Diagnostic logging", isOn: $diagnostics)
                    .onChange(of: diagnostics) { _, on in
                        Telemetry.setLevel(on ? "debug" : "info")
                    }
                Text("Debug logs stay on this Mac, in ~/Library/Logs/OpenCast. Run the Debug command for timings. Click Text also writes to the system log:")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(Diagnostics.command).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Diagnostics.command, forType: .string)
                    }
                    .controlSize(.mini)
                }
            }
        }
    }

    @AppStorage(Diagnostics.key) private var diagnostics = false
}

/// One window-switcher chord. Return writes `[window_switcher]`.
private struct ChordField: View {
    var title: String
    var keyName: String
    var fallback: String
    @Bindable var state: SettingsState
    @State private var text = ""

    var body: some View {
        HStack {
            Text(title).frame(width: 180, alignment: .leading)
            TextField(fallback, text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 180)
                .onSubmit { state.setSwitcher(keyName, text.trimmingCharacters(in: .whitespaces)) }
        }
        .onAppear { text = state.switcher(keyName, fallback: fallback) }
    }
}
