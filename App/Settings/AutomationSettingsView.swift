import SwiftUI
import UniformTypeIdentifiers

extension AutomationRule {
    var conditionSummary: String {
        var parts = [String]()
        if let wifi { parts.append("Wi-Fi · " + wifi) }
        if let hours {
            let from = String(format: "%02d:%02d", hours.start / 60, hours.start % 60)
            let to = String(format: "%02d:%02d", hours.end / 60, hours.end % 60)
            parts.append(from + "–" + (hours.end < hours.start ? L10n.format("Next day %@", to) : to))
        }
        if let usb { parts.append(usb.name ?? usb.title) }
        if let powerSource {
            parts.append(powerSource == .ac ? L10n.text("Power adapter") : L10n.text("Battery"))
        }
        return parts.joined(separator: matchAny ? L10n.text(" or ") : L10n.text(" and "))
    }

    var volumeSummary: String {
        let target = selectOutput ? L10n.format("Switch to %@", outputName) : outputName
        let suffix = restoreOnExit ? " · " + L10n.text("Restore on exit") : ""
        return "\(target) · \(volume)%" + suffix
    }
}

struct AutomationSettingsView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var controller: AutomationController
    @ObservedObject var session: AutomationSession
    @State private var editing: AutomationRule?
    @State private var deleting: AutomationRule?
    @State private var dragged = [AutomationRule]()
    @State private var proposed: [AutomationRule]?
    @State private var saveError = false
    private static let dragType = UTType(exportedAs: "app.notchx.automation-order", conformingTo: .data)
    private var settings: AutomationPreferences { controller.preferences }
    private var rows: [AutomationRule] { proposed ?? settings.rules }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingPageHeader(title: L10n.text("Automation")) {
                SettingSwitch(title: "Enable automation", isOn: Binding(
                    get: { settings.enabled }, set: { value in update { $0.enabled = value } }))
                    .disabled(controller.readFailed)
            }
            if controller.readFailed {
                SettingGroup {
                    SettingRow(title: "Rules could not be loaded", description: "The saved file is preserved.") {
                        Button("Retry") { controller.reload() }
                    }
                }
            } else {
                if settings.enabled {
                    SettingSupportingText("Rules run while NotchX is open, even when the island modules are off.")
                    if !settings.activeRules.isEmpty && session.status == .ready { currentActions }
                    if !settings.rules.isEmpty && settings.activeRules.isEmpty {
                        SettingSupportingText("All rules are paused.")
                    }
                } else {
                    SettingSupportingText("Automation is off. You can still edit and preview rules.")
                }
                ruleList
            }
            SettingGroup {
                SettingRow(title: "Automation engine", description: session.status == .failed ? session.lastFailure?.title : nil) {
                    Text(session.status.title)
                    if session.status == .failed { Button("Retry") { session.retry() } }
                }
                if controller.receiptWriteFailed {
                    SettingNote("Could not save the latest volume result. Check the current output.")
                }
                if controller.writeFailed {
                    SettingNote("Changes could not be saved.")
                }
            }
            .settingsDestination(.engine)
        }
        .sheet(item: $editing, onDismiss: { SettingsNavigation.shared.endRuleEditing() }) { rule in
            AutomationEditor(controller: controller, session: session, rule: rule)
                .onAppear { SettingsNavigation.shared.beginRuleEditing() }
        }
        .alert(L10n.text("Changes could not be saved."), isPresented: $saveError) {
            Button("OK") {}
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

    private var currentActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingSectionLabel(title: "Current actions")
            SettingGroup {
                currentAction(lock: false)
                SettingRowDivider()
                currentAction(lock: true)
            }
        }
    }

    private func currentAction(lock: Bool) -> some View {
        let candidate = controller.policy.firstCandidate(in: settings.activeRules,
                                                         for: lock ? \.locksScreen : \.adjustsVolume)
        return SettingContent {
            HStack {
                Text(lock ? L10n.text("Lock Screen") : L10n.text("Volume")).fontWeight(.medium)
                if let rule = candidate {
                    Button { SettingsNavigation.shared.show(.rule(rule.id)) } label: {
                        Text(verbatim: rule.name).lineLimit(1)
                    }.buttonStyle(.link)
                } else {
                    SettingSupportingText("No matching rule")
                }
            }
            if let rule = candidate {
                actionDetail(rule, lock: lock, summary: true)
            }
        }
    }

    private var ruleList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SettingSectionLabel(title: "Automation rules")
                Spacer()
                Button { editing = AutomationRule() } label: {
                    Label("Add Rule…", systemImage: "plus")
                }
                .disabled(settings.rules.count >= 48)
                .accessibilityIdentifier("automation-add")
            }
            if settings.rules.count >= 48 {
                SettingSupportingText("48 rules saved. Delete a rule to add another.")
            }
            if settings.rules.isEmpty {
                SettingNote("For example, lock after 5 minutes of inactivity on your office Wi-Fi.")
            } else {
                SettingSupportingText("Drag to reorder. Volume and screen lock each use the first eligible rule.")
                SettingGroup {
                    ForEach(rows) { rule in
                        if rule.id != rows.first?.id { SettingRowDivider() }
                        ruleRow(rule)
                            .settingsDestination(.rule(rule.id))
                            .draggableItem(rule)
                    }
                }
                .draggableContainer(items: rows, contentType: Self.dragType, dragPreview: { items in
                    Text(verbatim: items.first?.name ?? "").padding(12).background(.regularMaterial)
                }, draggedItems: $dragged, commitDrop: commitOrder) { source, destination in
                    var order = rows
                    order.move(fromOffsets: source, toOffset: destination)
                    proposed = order
                }
                .onChange(of: dragged) { _, items in
                    if items.isEmpty { proposed = nil }
                }
            }
        }
    }

    private func commitOrder() {
        guard let proposed, !dragged.isEmpty else { return }
        self.proposed = nil
        guard Set(proposed.map(\.id)) == Set(settings.rules.map(\.id)) else { return }
        let saved = Dictionary(uniqueKeysWithValues: settings.rules.map { ($0.id, $0) })
        update { $0.rules = proposed.compactMap { saved[$0.id] } }
    }

    private func update(_ transform: (inout AutomationPreferences) -> Void) {
        var next = settings
        transform(&next)
        saveError = !controller.save(next)
    }

    private func move(_ rule: AutomationRule, by offset: Int) {
        guard dragged.isEmpty, let index = settings.rules.firstIndex(where: { $0.id == rule.id }),
              settings.rules.indices.contains(index + offset) else { return }
        update { $0.rules.swapAt(index, index + offset) }
    }

    @ViewBuilder private func moveActions(_ rule: AutomationRule) -> some View {
        Button("Move Up") { move(rule, by: -1) }.disabled(rule.id == rows.first?.id)
        Button("Move Down") { move(rule, by: 1) }.disabled(rule.id == rows.last?.id)
    }

    private func ruleRow(_ rule: AutomationRule) -> some View {
        SettingContent {
            HStack {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).accessibilityHidden(true)
                Button { editing = rule } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: rule.name).fontWeight(.medium)
                        SettingSupportingText(verbatim: rule.conditionSummary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("rule-edit-" + rule.id.uuidString)
                SettingSwitch(title: rule.name, isOn: Binding(get: { rule.enabled }, set: { value in
                    update { config in
                        guard let i = config.rules.firstIndex(where: { $0.id == rule.id }) else { return }
                        config.rules[i].enabled = value
                    }
                }), localizesTitle: false)
                Menu {
                    Button("Edit…") { editing = rule }
                    moveActions(rule)
                    Divider()
                    Button("Delete…", role: .destructive) { deleting = rule }
                } label: {
                    Label("More options", systemImage: "ellipsis").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            if rule.adjustsVolume { actionDetail(rule, lock: false, summary: false) }
            if rule.locksScreen { actionDetail(rule, lock: true, summary: false) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rule-" + rule.id.uuidString)
        .accessibilityActions { moveActions(rule) }
    }

    @ViewBuilder
    private func actionDetail(_ rule: AutomationRule, lock: Bool, summary: Bool) -> some View {
        let label = lock ? L10n.format("Lock after %d min of inactivity", rule.idleLockMinutes ?? 0) : rule.volumeSummary
        SettingSupportingText(verbatim: label + " · " + status(rule, lock: lock))
        if lock {
            if let request = controller.lastLockRequest, request.ruleID == rule.id {
                SettingSupportingText(verbatim: L10n.format("Lock requested at %@", request.date.formatted()))
            }
        } else {
            if !controller.receiptWriteFailed, let receipt = controller.receipt, receipt.ruleID == rule.id {
                SettingSupportingText(verbatim: L10n.format("Last result: %@ · %@", receipt.result.title, receipt.date.formatted()))
            }
            if summary && controller.canApplyNow(rule) {
                Button("Apply Volume Now") { controller.applyNow(rule.id) }
            }
        }
    }

    private func status(_ rule: AutomationRule, lock: Bool) -> String {
        guard settings.enabled && rule.enabled else { return L10n.text("Paused") }
        guard session.status == .ready else { return session.status.title }
        let policy = controller.policy
        if policy.unknown.contains(rule.id) { return L10n.text("Waiting for device or permission") }
        guard policy.matched.contains(rule.id) else { return L10n.text("Not matched") }
        let priority = policy.priority(of: rule, for: lock ? \.locksScreen : \.adjustsVolume, in: settings.activeRules)
        guard priority == .first else { return priority.title }
        if lock {
            if state.isKeyboardCleaningActive { return L10n.text("Paused during Keyboard Cleaning") }
            if state.isKeepAwakeActive { return L10n.text("Paused during Keep Awake") }
            if controller.lockPaused { return L10n.text("Paused by Tools") }
            if controller.idleUnavailable { return L10n.text("Idle time unavailable") }
        } else {
            if policy.isManual(rule) { return L10n.text("Using manual volume") }
            if policy.waitingForEntry { return L10n.text("Waiting for the next entry") }
        }
        return priority.title
    }
}

struct AutomationUsageNote: View {
    let module: ModuleType
    @ObservedObject var controller: AutomationController

    private var consumers: [AutomationRule] {
        controller.preferences.activeRules.filter { rule in
            (module == .volumeHUD && rule.adjustsVolume) || (module == .connectivity && rule.wifi != nil)
        }
    }

    var body: some View {
        if !consumers.isEmpty {
            SettingSectionLabel(title: "Used by automation")
            SettingGroup {
                ForEach(consumers) { rule in
                    SettingRow(title: rule.name, localizesTitle: false) {
                        Button("View rule") { SettingsNavigation.shared.show(.rule(rule.id)) }
                            .buttonStyle(.link)
                    }
                }
            }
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
