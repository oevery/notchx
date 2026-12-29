import SwiftUI

struct AutomationSettingsView: View {
    @ObservedObject var controller: AutomationController
    @ObservedObject var session: AutomationSession
    @State private var editing: AutomationRule?
    @State private var deleting: AutomationRule?

    private var settings: AutomationPreferences { controller.preferences }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingGroup {
                SettingToggleRow(title: "Enable automation",
                    description: "Rules run while NotchX is open, even when the island modules are off.",
                    isOn: Binding(get: { settings.enabled }, set: { value in
                        update { $0.enabled = value }
                    }))
                    .disabled(controller.readFailed)
                SettingRowDivider()
                SettingRow(title: "Automation engine") {
                    Text(session.status.title)
                    if session.status == .failed {
                        Button("Retry") { session.retry() }
                    }
                }
                if controller.readFailed {
                    SettingRowDivider()
                    SettingRow(title: "Rules could not be loaded", description: "The saved file is preserved.") {
                        Button("Retry") { controller.reload() }
                    }
                } else if controller.writeFailed {
                    SettingNote("Changes could not be saved.")
                }
            }
            SettingSectionLabel(title: "Volume rules")
            SettingGroup {
                if settings.rules.isEmpty {
                    SettingNote("Add a rule to adjust a specific output when your conditions change.")
                } else {
                    ForEach(Array(settings.rules.enumerated()), id: \.element.id) { index, rule in
                        ruleRow(rule, index: index)
                        SettingRowDivider()
                    }
                }
                SettingRow(title: "Priority", description: "The first matching rule wins. Manual changes last until you leave the scene.") {
                    Button("Add Rule…") { editing = AutomationRule() }
                        .disabled(controller.readFailed || settings.rules.count >= 48)
                }
            }
        }
        .sheet(item: $editing) { rule in
            AutomationEditor(controller: controller, session: session, rule: rule)
        }
        .alert(L10n.text("Delete rule?"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { rule in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                update { $0.rules.removeAll { $0.id == rule.id } }
            }
        } message: { rule in Text(verbatim: rule.name) }
    }

    private func update(_ transform: (inout AutomationPreferences) -> Void) {
        var next = settings
        transform(&next)
        controller.save(next)
    }

    private func status(_ rule: AutomationRule) -> String {
        if !settings.enabled || !rule.enabled { return L10n.text("Paused") }
        guard session.status == .ready else { return session.status.title }
        if controller.policy.unknown.contains(rule.id) { return L10n.text("Waiting for device or permission") }
        if !controller.policy.matched.contains(rule.id) { return L10n.text("Not matched") }
        if !controller.policy.permits(rule.id, rules: settings.activeRules) { return L10n.text("Lower priority") }
        return L10n.text("Matched")
    }

    private func ruleRow(_ rule: AutomationRule, index: Int) -> some View {
        SettingContent {
            HStack {
                Text(verbatim: rule.name).fontWeight(.medium)
                Spacer()
                SettingSwitch(title: rule.name, isOn: Binding(get: { rule.enabled }, set: { value in
                    update { config in
                        guard let i = config.rules.firstIndex(where: { $0.id == rule.id }) else { return }
                        config.rules[i].enabled = value
                    }
                }), localizesTitle: false)
            }
            SettingSupportingText(verbatim: "\(status(rule)) · \(rule.outputName) · \(rule.volume)%")
            if let receipt = controller.receipt, receipt.ruleID == rule.id {
                SettingSupportingText(verbatim: "\(receipt.result.title) · \(receipt.date.formatted())")
            }
            ViewThatFits(in: .horizontal) {
                HStack { ruleActions(rule, index: index) }
                VStack(alignment: .leading) { ruleActions(rule, index: index) }
            }
        }
    }

    @ViewBuilder
    private func ruleActions(_ rule: AutomationRule, index: Int) -> some View {
        HStack {
            Button("Apply Now") { controller.applyNow(rule.id) }
                .disabled(session.status != .ready || !controller.policy.permits(rule.id, rules: settings.activeRules))
            Button("Edit…") { editing = rule }
            Button("Delete…", role: .destructive) { deleting = rule }
        }
        HStack {
            Button { update { $0.rules.swapAt(index, index - 1) } } label: {
                Label("Move up", systemImage: "arrow.up")
            }.disabled(index == 0)
            Button { update { $0.rules.swapAt(index, index + 1) } } label: {
                Label("Move down", systemImage: "arrow.down")
            }.disabled(index + 1 >= settings.rules.count)
        }.labelStyle(.iconOnly)
    }
}

private struct AutomationEditor: View {
    @ObservedObject var controller: AutomationController
    @ObservedObject var session: AutomationSession
    @State var rule: AutomationRule
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var permissions = PermissionState.shared
    @State private var outputs: [AudioOutputDevice] = []
    @State private var choosingUSB = false

    private var valid: Bool { rule.valid && (!choosingUSB || rule.usb != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingPageHeader(title: L10n.text("Volume rule"))
            Form {
                Section {
                    TextField("Rule name", text: $rule.name)
                    Picker("Match", selection: $rule.matchAny) {
                        Text("All conditions").tag(false)
                        Text("Any condition").tag(true)
                    }
                }
                Section("Conditions") {
                    network
                    time
                    accessories
                    Picker("Power source", selection: $rule.powerSource) {
                        Text("Any power source").tag(AutomationRule.PowerSource?.none)
                        Text("Power adapter").tag(AutomationRule.PowerSource?.some(.ac))
                        Text("Battery").tag(AutomationRule.PowerSource?.some(.battery))
                    }
                    HStack {
                        Button("Preview Match") { controller.preview(rule) }
                            .disabled(!rule.hasValidConditions || (choosingUSB && rule.usb == nil))
                        if session.status == .failed {
                            Text(session.status.title)
                            Button("Retry") { session.retry() }
                        } else if let preview = controller.previewResult {
                            Text(verbatim: preview.title)
                        } else if session.inputs.preview != nil {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                Section("Action") {
                    output
                    Toggle("Restore volume on exit if unchanged", isOn: $rule.restoreOnExit)
                }
                Section {
                    Text("Saving establishes the current state. Use Apply Now to run a matching rule immediately.")
                    if controller.writeFailed { Text("Changes could not be saved.") }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 500, idealHeight: 620)
        .onAppear {
            reloadOutputs()
            choosingUSB = rule.usb != nil
        }
        .onChange(of: choosingUSB) { _, enabled in
            controller.setListingDevices(enabled)
            if !enabled { rule.usb = nil; rule.selectOutput = false }
        }
        .onChange(of: rule.matchAny) { _, any in if any { rule.selectOutput = false } }
        .onChange(of: rule) { _, _ in controller.preview(nil) }
        .onDisappear {
            controller.preview(nil)
            controller.setListingDevices(false)
        }
    }

    @ViewBuilder private var network: some View {
        Toggle("Wi-Fi network", isOn: Binding(
            get: { rule.wifi != nil }, set: { rule.wifi = $0 ? "" : nil }
        ))
        if let network = Binding($rule.wifi) {
            TextField("Network name (SSID)", text: network)
            if permissions.snapshot?.granted.contains(.location) != true {
                Button("Grant Location Access…") {
                    SettingsWindowController.shared.beginPermissionRequest()
                    Task { await permissions.request(.location) }
                }
                Text("Location access lets macOS report the Wi-Fi name. Unknown networks never trigger a change.")
            }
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
            if !hours.wrappedValue.valid { Text("Choose different start and end times.") }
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
                    Text(verbatim: saved.title).tag(saved.id)
                }
                ForEach(session.devices) { device in Text(verbatim: device.title).tag(device.id) }
            }
            Text("USB matching includes the port when available.")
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
                Text(verbatim: rule.outputName).tag(rule.outputUID)
            }
            ForEach(outputs) { output in Text(verbatim: output.name).tag(output.uid) }
        }
        Button("Refresh outputs") { reloadOutputs() }
        if choosingUSB && !rule.matchAny {
            Toggle("Switch to this output when USB connects", isOn: $rule.selectOutput)
        }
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
        guard valid else { return }
        var settings = controller.preferences
        if let index = settings.rules.firstIndex(where: { $0.id == rule.id }) {
            settings.rules[index] = rule
        } else {
            settings.rules.append(rule)
        }
        if controller.save(settings) { dismiss() }
    }
}

struct AutomationUsageNote: View {
    let module: ModuleType
    @ObservedObject var controller: AutomationController

    private var consumers: [String] {
        controller.preferences.activeRules.filter { rule in
            module == .volumeHUD || (module == .connectivity && rule.wifi != nil)
        }.map(\.name)
    }

    var body: some View {
        if !consumers.isEmpty {
            SettingSupportingText(verbatim: L10n.format("Also used by automation: %@", consumers.joined(separator: ", ")))
        }
    }
}

struct AutomationDiagnostics: View {
    @ObservedObject var session: AutomationSession

    var body: some View {
        SettingContent {
            LabeledContent("Automation engine", value: session.status.title)
            if let version = session.engineVersion {
                LabeledContent("Hammerspoon 2", value: version)
                LabeledContent("Protocol version", value: String(AutomationRequest.protocolVersion))
            }
            if let pid = session.processIdentifier { LabeledContent("PID", value: String(pid)) }
            LabeledContent("Active rules", value: String(session.inputs.rules.count))
            LabeledContent("Engine restarts", value: String(session.restartCount))
            if let granted = session.bluetoothAllowed {
                LabeledContent("Bluetooth battery access", value: granted ? L10n.text("Granted") : L10n.text("Unavailable"))
            }
            if let response = session.lastResponse {
                LabeledContent("Last response", value: response.formatted())
            }
            if let milliseconds = session.responseMilliseconds {
                LabeledContent("Last sync time", value: L10n.format("%d ms", milliseconds))
            }
            if let failure = session.lastFailure {
                LabeledContent("Last engine error", value: failure.title)
            }
        }
    }
}
