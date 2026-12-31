import SwiftUI

struct AutomationEditor: View {

    @ObservedObject var controller: AutomationController
    @ObservedObject var session: AutomationSession
    @State private var rule: AutomationRule
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var permissions = PermissionState.shared
    @State private var outputs: [AudioOutputDevice] = []
    @State private var choosingUSB = false
    @State private var volumeEnabled: Bool
    @State private var lockEnabled: Bool
    @State private var lockMinutes: String
    @State private var saveFailed = false
    @State private var stale = false
    @State private var networkStatus: String?
    @State private var showIssues = false
    @State private var linkedRule: UUID?

    init(controller: AutomationController, session: AutomationSession, rule: AutomationRule) {
        self.controller = controller
        self.session = session
        _rule = State(initialValue: rule)
        _volumeEnabled = State(initialValue: rule.adjustsVolume || !rule.locksScreen)
        _lockEnabled = State(initialValue: rule.locksScreen)
        _lockMinutes = State(initialValue: String(rule.idleLockMinutes ?? 5))
        _choosingUSB = State(initialValue: rule.usb != nil)
    }

    private var editedRule: AutomationRule {
        var draft = rule
        draft.idleLockMinutes = lockEnabled ? (Int(lockMinutes) ?? 0) : nil
        if !volumeEnabled {
            draft.outputUID = ""
            draft.outputName = ""
            draft.selectOutput = false
            draft.restoreOnExit = false
        }
        return draft
    }

    private var issues: [AutomationRule.Issue] {
        editedRule.issues(choosingUSB: choosingUSB, volumeEnabled: volumeEnabled)
    }

    private var canPreview: Bool {
        rule.conditionIssues(choosingUSB: choosingUSB).isEmpty
    }

    var body: some View {
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 12) {
                SettingPageHeader(title: L10n.text("Automation rule"))
                Form {
                    Section {
                        TextField("Rule name", text: $rule.name)
                            .accessibilityIdentifier("rule-name")
                        hint(.name)
                        hint(.length)
                    }
                    conditions
                    actions
                    if let result = controller.previewResult {
                        Section("Preview results") {
                            Label(result.match.title, systemImage: result.match.symbol).fontWeight(.medium)
                                .accessibilityIdentifier("rule-preview-result")
                            ForEach(["wifi", "time", "usb", "power"], id: \.self) { key in
                                if let finding = result.details[key] {
                                    Label(finding.explanation(for: key), systemImage: finding.symbol)
                                        .font(.callout)
                                }
                            }
                            if !controller.preferences.enabled || !rule.enabled {
                                Text("Simulation with this rule and other enabled rules.")
                            }
                            priority("Volume", result.volume)
                            priority("Lock Screen", result.lock)
                            Text("Preview checks conditions only. No draft actions were run.")
                        }
                        .id("preview")
                    }
                }
                .formStyle(.grouped)
                if session.status == .failed && (controller.draft != nil || choosingUSB) {
                    HStack {
                        Text(session.lastFailure?.title ?? session.status.title)
                        Button("Retry") { session.retry() }
                    }
                } else if controller.draft != nil {
                    ProgressView("Checking conditions…").controlSize(.small)
                } else if stale {
                    SettingSupportingText("Draft changed. Preview again to check the new conditions.")
                }
                if let linkedRule, let destination = controller.preferences.rules.first(where: { $0.id == linkedRule }) {
                    SettingSupportingText(verbatim: L10n.format("After closing, show %@", destination.name))
                }
                if saveFailed {
                    Text("Could not save this rule. Your edits are still here. Try saving again.")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("rule-save-error")
                }
                HStack {
                    Button("Preview Match") { stale = false; controller.preview(editedRule) }
                        .disabled(!canPreview || controller.draft != nil)
                        .accessibilityIdentifier("rule-preview")
                    if let first = issues.first {
                        Button(issues.count == 1 ? L10n.text("Review one field") : L10n.format("Review %d fields", issues.count)) {
                            showIssues = true
                            scroll.scrollTo(first, anchor: .center)
                        }
                        .buttonStyle(.link)
                        .help(first.message)
                    }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save") { save() }.keyboardShortcut(.defaultAction)
                        .disabled(!issues.isEmpty)
                        .accessibilityIdentifier("rule-save")
                }
            }
            .onChange(of: controller.previewResult != nil) { _, ready in
                if ready { scroll.scrollTo("preview", anchor: .bottom) }
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 500, idealHeight: 620)
        .onAppear {
            if volumeEnabled { reloadOutputs() }
            if choosingUSB { controller.setListingDevices(true) }
        }
        .onChange(of: volumeEnabled) { _, enabled in
            if enabled && outputs.isEmpty { reloadOutputs() }
            invalidate()
        }
        .onChange(of: choosingUSB) { _, enabled in
            invalidate()
            controller.setListingDevices(enabled)
            if !enabled { rule.usb = nil; rule.selectOutput = false }
        }
        .onChange(of: rule.matchAny) { _, any in if any { rule.selectOutput = false } }
        .onChange(of: editedRule) { _, _ in invalidate() }
        .onChange(of: rule.wifi.map { Array($0.utf8) }) { _, _ in
            networkStatus = nil
            invalidate()
        }
        .onChange(of: lockMinutes) { _, _ in invalidate() }
        .onChange(of: permissions.snapshot?.granted.contains(.location)) { _, _ in
            if rule.wifi != nil { invalidate() }
        }
        .onDisappear {
            controller.preview(nil)
            controller.setListingDevices(false)
        }
    }

    private func invalidate() {
        saveFailed = false
        if controller.previewResult != nil || controller.draft != nil {
            controller.preview(nil)
            stale = true
        }
    }

    @ViewBuilder private func hint(_ issue: AutomationRule.Issue) -> some View {
        if issues.contains(issue) {
            Text(issue.message)
                .font(.callout)
                .foregroundStyle(showIssues ? Color.red : .secondary)
                .id(issue)
        }
    }

    @ViewBuilder private func priority(_ title: String, _ value: AutomationPolicy.Priority?) -> some View {
        if let value {
            LabeledContent(L10n.text(title)) {
                if let related = value.related {
                    Button(value.title) {
                        linkedRule = related.id
                        SettingsNavigation.shared.show(.rule(related.id))
                    }
                    .buttonStyle(.link)
                    .help("Locate this rule after closing the editor")
                } else {
                    Text(value.title)
                }
            }
        }
    }

    private var conditions: some View {
        Section("Conditions") {
            Picker("Match", selection: $rule.matchAny) {
                Text("All conditions").tag(false)
                Text("Any condition").tag(true)
            }
            hint(.conditions)
            network
            time
            accessories
            Picker("Power source", selection: $rule.powerSource) {
                Text("Any power source").tag(AutomationRule.PowerSource?.none)
                Text("Power adapter").tag(AutomationRule.PowerSource?.some(.ac))
                Text("Battery").tag(AutomationRule.PowerSource?.some(.battery))
            }
            outcome("power")
        }
    }

    @ViewBuilder private var actions: some View {
        Section("Action") {
            Toggle("Adjust volume", isOn: $volumeEnabled)
                .accessibilityIdentifier("rule-volume")
            if volumeEnabled {
                output
                Toggle("Restore volume on exit if unchanged", isOn: $rule.restoreOnExit)
                Text("Volume changes on entry. Use Apply Volume Now to apply it immediately.")
            }
            Toggle("Lock Screen", isOn: $lockEnabled)
                .accessibilityIdentifier("rule-lock")
            if lockEnabled {
                LabeledContent("Lock after inactivity") {
                    TextField("Minutes", text: $lockMinutes)
                        .frame(width: 72)
                        .accessibilityIdentifier("rule-minutes")
                    Text("minutes")
                    Stepper("Minutes", value: Binding(get: { Int(lockMinutes) ?? 1 },
                                                      set: { lockMinutes = String($0) }),
                            in: AutomationRule.lockMinuteRange).labelsHidden()
                }
                hint(.minutes)
                Text("Keep Awake and Keyboard Cleaning pause automatic locking. The timer restarts when they end.")
            }
            hint(.action)
        }
    }

    @ViewBuilder private func outcome(_ key: String) -> some View {
        if let outcome = controller.previewResult?.details[key] {
            Label(outcome.title, systemImage: outcome.symbol)
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var network: some View {
        Toggle("Wi-Fi network", isOn: Binding(
            get: { rule.wifi != nil }, set: { rule.wifi = $0 ? "" : nil; networkStatus = nil }
        ))
        if let network = Binding($rule.wifi) {
            TextField("Network name (SSID)", text: network)
            hint(.ssid)
            Button("Use current network") {
                networkStatus = nil
                switch WiFiManager.shared.readIdentity() {
                case .network(let name): network.wrappedValue = name
                case .hidden: networkStatus = L10n.text("Connected · Network name unavailable")
                case .disconnected: networkStatus = L10n.text("Not connected")
                case .unavailable: networkStatus = L10n.text("Wi-Fi unavailable")
                }
            }
            if let networkStatus { SettingSupportingText(verbatim: networkStatus) }
            if permissions.snapshot?.granted.contains(.location) != true {
                SharedPermissionRow(permission: .location, title: "Location",
                                    description: "Location access is needed for Wi-Fi names.")
            }
            outcome("wifi")
        }
    }

    @ViewBuilder private var time: some View {
        Toggle("Time window", isOn: Binding(
            get: { rule.hours != nil },
            set: { rule.hours = $0 ? AutomationRule.Hours(start: 540, end: 1080) : nil }
        ))
        if let hours = Binding($rule.hours) {
            DatePicker("From", selection: date(hours.start), displayedComponents: .hourAndMinute)
            DatePicker("Until", selection: date(hours.end), displayedComponents: .hourAndMinute)
            if hours.wrappedValue.start > hours.wrappedValue.end { Text("Ends the next day") }
            hint(.hours)
            outcome("time")
        }
    }

    private func date(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: {
            let value = minutes.wrappedValue
            return Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 15,
                                                               hour: value / 60, minute: value % 60)) ?? Date()
        }, set: { value in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: value)
            minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        })
    }

    @ViewBuilder private var accessories: some View {
        Toggle("USB device", isOn: $choosingUSB)
        if choosingUSB {
            Picker("Attached device", selection: Binding(get: { rule.usb?.id ?? "" }, set: { id in
                rule.usb = session.devices.first { $0.id == id }
            })) {
                Text("Choose a device").tag("")
                if let saved = rule.usb, !session.devices.contains(where: { $0.id == saved.id }) {
                    Text(verbatim: L10n.format("%@ (unavailable)", saved.name ?? saved.title)).tag(saved.id)
                }
                ForEach(session.devices) { device in
                    let duplicate = session.devices.contains { $0.id != device.id && $0.name == device.name }
                    Text(verbatim: duplicate ? device.title : (device.name ?? device.title)).tag(device.id)
                }
            }
            if let device = rule.usb {
                DisclosureGroup("Device identity") {
                    Text(verbatim: device.id)
                    Text("USB matching includes the port when available.")
                }
            }
            hint(.usb)
            outcome("usb")
            if session.ambiguousDevices {
                Text("Devices without a unique USB identity are hidden.")
            }
        }
    }

    @ViewBuilder private var output: some View {
        Picker("Output device", selection: Binding(get: { rule.outputUID }, set: { uid in
            rule.outputUID = uid
            rule.outputName = outputs.first(where: { $0.uid == uid })?.name ?? ""
        })) {
            Text("Choose an output").tag("")
            if !rule.outputUID.isEmpty && !outputs.contains(where: { $0.uid == rule.outputUID }) {
                Text(verbatim: L10n.format("%@ (unavailable)", rule.outputName)).tag(rule.outputUID)
            }
            ForEach(outputs) { output in Text(verbatim: output.name).tag(output.uid) }
        }
        hint(.output)
        Button("Refresh outputs") { reloadOutputs() }
        if choosingUSB && !rule.matchAny {
            Toggle("Switch to this output when USB connects", isOn: $rule.selectOutput)
        } else if choosingUSB {
            Text("Switching outputs requires USB and all conditions.")
        }
        hint(.selection)
        hint(.volume)
        LabeledContent("Volume") {
            Slider(value: Binding(get: { Double(rule.volume) }, set: { rule.volume = Int($0.rounded()) }),
                   in: 0...100, step: 1).accessibilityLabel(Text("Volume"))
            Text(verbatim: "\(rule.volume)%").monospacedDigit()
        }
    }

    private func reloadOutputs() {
        outputs = VolumeManager.availableOutputs().filter { !$0.uid.isEmpty }
    }

    private func save() {
        guard issues.isEmpty else { return }
        var settings = controller.preferences
        if let index = settings.rules.firstIndex(where: { $0.id == rule.id }) {
            settings.rules[index] = editedRule
        } else {
            settings.rules.append(editedRule)
        }
        if controller.save(settings) { dismiss() }
        else { saveFailed = true }
    }
}

private extension AutomationSnapshot.Match {
    var title: String {
        switch self {
        case .matched: L10n.text("Matched")
        case .unmatched: L10n.text("Not matched")
        case .unknown: L10n.text("Cannot determine yet")
        }
    }

    func explanation(for key: String) -> String {
        switch (key, self) {
        case ("wifi", .matched): L10n.text("Connected to the specified Wi-Fi network")
        case ("wifi", .unmatched): L10n.text("Not connected to the specified Wi-Fi network")
        case ("wifi", .unknown): L10n.text("Wi-Fi name unavailable. Check Location access and Wi-Fi.")
        case ("time", .matched): L10n.text("Inside the time window")
        case ("time", _): L10n.text("Outside the time window")
        case ("usb", .matched): L10n.text("USB device connected")
        case ("usb", .unmatched): L10n.text("USB device or port not found")
        case ("usb", .unknown): L10n.text("More than one USB device matches")
        case ("power", .matched): L10n.text("Power source matches")
        case ("power", .unmatched): L10n.text("Power source differs")
        case ("power", .unknown): L10n.text("Power source unavailable")
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .matched: "checkmark.circle"
        case .unmatched: "xmark.circle"
        case .unknown: "questionmark.circle"
        }
    }
}
