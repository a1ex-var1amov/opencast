import AppKit
import SwiftUI

/// One `[[stay_awake.triggers]]` entry as the pane edits it.
struct AwakeTrigger: Identifiable, Equatable {
    static let dayNames = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    let id = UUID()
    var name = ""
    var app = ""
    var power = false
    var externalDisplay = false
    var wifi = ""
    var scheduled = false
    var days: Set<String> = []
    var from = "09:00"
    var to = "18:00"
    /// 0 is off.
    var batteryAbove = 0

    init() {}

    init(_ raw: [String: Any]) {
        name = raw["name"] as? String ?? ""
        app = raw["app"] as? String ?? ""
        power = raw["power"] as? Bool ?? false
        externalDisplay = raw["external_display"] as? Bool ?? false
        wifi = raw["wifi"] as? String ?? ""
        days = Set((raw["days"] as? [String] ?? []).map { String($0.lowercased().prefix(3)) })
        scheduled = !days.isEmpty || raw["from"] != nil || raw["to"] != nil
        // The same start and end means the whole day (days only).
        from = raw["from"] as? String ?? "00:00"
        to = raw["to"] as? String ?? "00:00"
        batteryAbove = raw["battery_above"] as? Int ?? 0
    }

    /// Only what is set, so `config.toml` stays as short as the trigger.
    var json: [String: Any] {
        var out: [String: Any] = ["name": name.trimmingCharacters(in: .whitespaces)]
        let app = app.trimmingCharacters(in: .whitespaces), wifi = wifi.trimmingCharacters(in: .whitespaces)
        if !app.isEmpty { out["app"] = app }
        if power { out["power"] = true }
        if externalDisplay { out["external_display"] = true }
        if !wifi.isEmpty { out["wifi"] = wifi }
        if scheduled {
            if !days.isEmpty { out["days"] = Self.dayNames.filter(days.contains) }
            out["from"] = from
            out["to"] = to
        }
        if batteryAbove > 0 { out["battery_above"] = batteryAbove }
        return out
    }

    /// "Zoom running, on power, Mon–Fri 09:00–18:00".
    var conditions: String {
        var parts: [String] = []
        if !app.isEmpty { parts.append("\(app) running") }
        if power { parts.append("on power") }
        if externalDisplay { parts.append("external display") }
        if !wifi.isEmpty { parts.append("Wi-Fi \(wifi)") }
        if scheduled {
            let on = Self.dayNames.filter(days.contains).map(\.capitalized).joined(separator: " ")
            parts.append((on.isEmpty ? "every day" : on) + (from == to ? ", all day" : " \(from)–\(to)"))
        }
        if batteryAbove > 0 { parts.append("battery above \(batteryAbove)%") }
        return parts.isEmpty ? "No condition yet" : parts.joined(separator: ", ")
    }

    var hasCondition: Bool { json.count > 1 }
}

struct StayAwakePane: View {
    @Bindable var state: SettingsState
    @State private var keepDisplay = false
    @State private var appearActive = false
    @State private var lid = false
    @State private var lidOnBattery = false
    @State private var lidReady = false
    @State private var batteryFloor = 0
    @State private var triggers: [AwakeTrigger] = []
    /// The trigger being edited; a new one is not in the list yet.
    @State private var draft: AwakeTrigger?

    private var awake: StayAwakeController { StayAwakeController.shared }

    var body: some View {
        PaneSection(title: "Stay Awake") {
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                Text("Now: \(awake.summary)").foregroundStyle(.secondary)
            }
            Text("Start a session from the menu bar or type awake 45m, awake until 18:30 or awake while Zoom in the launcher.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Keep the display on", isOn: Binding(get: { keepDisplay }, set: { _ in flip("keep_display") }))
            Toggle("Lid closed", isOn: Binding(get: { lid }, set: { _ in flip("lid") }))
                .disabled(!lidReady)
            if lidReady {
                Toggle("Also on battery", isOn: Binding(get: { lidOnBattery }, set: { _ in flip("lid_on_battery") }))
                    .disabled(!lid)
                Text("While a session is on, closing the lid does not sleep the Mac, and Sleep in the Apple menu does nothing. A force-quit leaves that on until OpenCast next launches.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Remove Lid Setup") {
                    awake.removeLidSetup {
                        state.status = $0 ?? "Removed"
                        load()
                    }
                }
            } else {
                Text("Lid closed needs a one-time administrator setup. It lets your user run only pmset disablesleep, with no password.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Set Up Lid Closed…") {
                    awake.installLidSetup {
                        state.status = $0 ?? "Lid closed is ready"
                        load()
                    }
                }
            }
            Toggle("Appear active", isOn: Binding(get: { appearActive }, set: { _ in flip("appear_active") }))
            Text("Nudges the pointer one pixel after two minutes without input, so chat apps do not show you as away. Needs Accessibility.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // The label sits outside the picker: inside, AppKit right-aligns it away from the toggles.
            HStack {
                Text("On battery, stop below")
                Picker("On battery, stop below", selection: Binding(get: { batteryFloor }, set: { setFloor($0) })) {
                    Text("Never").tag(0)
                    ForEach([5, 10, 15, 20, 30, 50], id: \.self) { Text("\($0)%").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        }
        .onAppear(perform: load)
        .task {
            while !Task.isCancelled, !awake.setupChecked {
                try? await Task.sleep(for: .milliseconds(200))
            }
            load()
        }
        PaneSection(title: "Triggers") {
            Text("A trigger keeps the Mac awake while all of its conditions hold. Off in the menu holds a trigger until its conditions reset.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(triggers) { trigger in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trigger.name).font(.system(size: 13, weight: .semibold))
                        Text(trigger.conditions).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") { draft = trigger }
                    Button("Delete") { save(triggers.filter { $0.id != trigger.id }) }
                }
            }
            if triggers.contains(where: { !$0.wifi.isEmpty }), !awake.locationGranted {
                HStack {
                    Text("macOS gives the Wi-Fi name only to apps allowed to use Location, so Wi-Fi triggers cannot start yet.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Button("Allow Location") { awake.requestLocation() }
                }
            }
            if let editing = Binding($draft) {
                TriggerEditor(trigger: editing, taken: taken, cancel: { draft = nil }) {
                    var next = triggers
                    if let i = next.firstIndex(where: { $0.id == editing.wrappedValue.id }) {
                        next[i] = editing.wrappedValue
                    } else {
                        next.append(editing.wrappedValue)
                    }
                    save(next)
                }
            } else {
                Button("Add Trigger…") { draft = AwakeTrigger() }
            }
        }
    }

    /// Names other triggers already use (a trigger is held and released by name).
    private var taken: Set<String> {
        Set(triggers.filter { $0.id != draft?.id }.map { $0.name.trimmingCharacters(in: .whitespaces) })
    }

    private func load() {
        keepDisplay = awake.bool("keep_display")
        appearActive = awake.bool("appear_active")
        lid = awake.bool("lid")
        lidOnBattery = awake.bool("lid_on_battery")
        lidReady = awake.lidSetup
        batteryFloor = awake.number("battery_floor")
        triggers = awake.triggers.map(AwakeTrigger.init)
    }

    private func flip(_ key: String) {
        awake.toggle(key)
        load()
    }

    private func setFloor(_ percent: Int) {
        let r = Engine.call(["op": "configSet", "table": "stay_awake", "key": "battery_floor", "value": percent])
        state.status = (r["error"] as? String) ?? "Saved"
        if r["error"] == nil { batteryFloor = percent }
        Model.shared.refreshSettings()
    }

    private func save(_ next: [AwakeTrigger]) {
        let r = Engine.call(["op": "awakeTriggers", "triggers": next.map(\.json)])
        if let error = r["error"] as? String {
            state.status = error
            return
        }
        state.status = "Saved"
        triggers = next
        draft = nil
        if next.contains(where: { !$0.wifi.isEmpty }), !awake.locationGranted { awake.requestLocation() }
        Model.shared.refreshSettings()
    }
}

private struct TriggerEditor: View {
    @Binding var trigger: AwakeTrigger
    var taken: Set<String>
    var cancel: () -> Void
    var save: () -> Void

    private var problem: String? {
        let name = trigger.name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "Give the trigger a name." }
        if taken.contains(name) { return "Another trigger is already called \(name)." }
        if !trigger.hasCondition { return "Pick at least one condition." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name, such as Docked", text: $trigger.name).frame(maxWidth: 280)
            HStack {
                TextField("App name or bundle id", text: $trigger.app).frame(maxWidth: 280)
                Menu("Running") {
                    ForEach(Self.runningApps, id: \.self) { name in Button(name) { trigger.app = name } }
                }
                .fixedSize()
            }
            Toggle("Power adapter is connected", isOn: $trigger.power)
            Toggle("An external display is connected", isOn: $trigger.externalDisplay)
            HStack {
                TextField("Wi-Fi network name", text: $trigger.wifi).frame(maxWidth: 280)
                Button("Use Current") {
                    if let name = StayAwakeController.wifiName {
                        trigger.wifi = name
                    } else {
                        StayAwakeController.shared.requestLocation()
                    }
                }
            }
            Toggle("On a schedule", isOn: $trigger.scheduled)
            if trigger.scheduled {
                HStack(spacing: 4) {
                    ForEach(AwakeTrigger.dayNames, id: \.self) { day in
                        Toggle(day.capitalized, isOn: Binding(
                            get: { trigger.days.contains(day) },
                            set: { on in if on { trigger.days.insert(day) } else { trigger.days.remove(day) } }
                        ))
                        .toggleStyle(.button)
                    }
                    Text(trigger.days.isEmpty ? "every day" : "").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    DatePicker("From", selection: time($trigger.from), displayedComponents: .hourAndMinute).fixedSize()
                    DatePicker("to", selection: time($trigger.to), displayedComponents: .hourAndMinute).fixedSize()
                    Text("An end before the start runs past midnight; the same time means all day.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("Battery above")
                Picker("Battery above", selection: $trigger.batteryAbove) {
                    Text("Any level").tag(0)
                    ForEach([10, 20, 30, 50, 80], id: \.self) { Text("\($0)%").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            HStack {
                Button("Cancel", action: cancel)
                Button("Save", action: save).disabled(problem != nil).keyboardShortcut(.defaultAction)
                if let problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    }

    private static var runningApps: [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
            .sorted()
    }

    /// `HH:mm` in the config, a native time picker on screen.
    private func time(_ text: Binding<String>) -> Binding<Date> {
        let format = DateFormatter()
        format.dateFormat = "HH:mm"
        format.locale = Locale(identifier: "en_US_POSIX")
        return Binding(
            get: { format.date(from: text.wrappedValue) ?? Date() },
            set: { text.wrappedValue = format.string(from: $0) }
        )
    }
}
