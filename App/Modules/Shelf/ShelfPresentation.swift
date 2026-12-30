import AppKit
import Quartz

/// Keeps native panels and their host handoffs alive for the same lifetime.
@MainActor
final class ShelfPresentation {
    private let appState: AppState
    let quickLook: ShelfQuickLookController
    private(set) var activeOpenPanel: NSOpenPanel?
    private var panelHandoff: IslandPresentationHandoff?
    private var sharingSessions: [UUID: ShelfSharingSession] = [:]
    var activeSharingPicker: NSSharingServicePicker? { sharingSessions.values.compactMap(\.picker).first }

    init(appState: AppState) {
        self.appState = appState
        quickLook = ShelfQuickLookController(appState: appState)
    }

    func close() {
        cancelFileSelection()
        Array(sharingSessions.values).forEach { $0.cancel() }
        quickLook.close()
    }

    func locate(_ item: ShelfItem, selected: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = item.kind == .folder
        panel.canChooseFiles = item.kind != .folder
        presentFileSelection(panel) { response in
            if response == .OK, let url = panel.url { selected(url) }
        }
    }

    func chooseAirDropItems(selected: @escaping ([ShelfItem]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        presentFileSelection(panel) { response in
            if response == .OK { selected(panel.urls.map { ShelfItem.file(from: $0) }) }
        }
    }

    private func presentFileSelection(_ panel: NSOpenPanel, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        let context = IslandWindowContext(sourceWindow: NSApp.currentEvent?.window, appState: appState)
        guard activeOpenPanel == nil,
              let session = appState.beginPresentationHandoff(.fileSelection, for: .shelf, returnsToSource: true) else { return }
        activeOpenPanel = panel
        panelHandoff = session
        panel.begin { [weak self] response in
            guard let self, self.activeOpenPanel === panel else { return }
            self.activeOpenPanel = nil
            self.panelHandoff = nil
            let outcome: IslandHandoffOutcome = response == .OK ? .completed : .cancelled
            if self.appState.finishPresentationHandoff(session, outcome: outcome) {
                completion(response)
            }
        }
        if let context {
            let minimum = IslandWindowPlacement.minimumFrameSize(for: panel)
            let frame = IslandWindowPlacement.frame(size: panel.frame.size, savedFrame: panel.frame,
                visibleFrame: context.screen.visibleFrame, islandFrame: context.islandFrame, minimumSize: minimum)
            panel.setFrame(frame, display: false)
        }
    }

    private func cancelFileSelection() {
        let panel = activeOpenPanel
        activeOpenPanel = nil
        if let panelHandoff { appState.finishPresentationHandoff(panelHandoff, outcome: .failed) }
        panelHandoff = nil
        panel?.cancel(nil)
    }

    func showPicker(_ payload: [Any], export: ShelfExportSession, from view: NSView?, interaction: IslandInteractionToken) {
        guard let view, view.window?.isVisible == true else {
            appState.endControlInteraction(interaction)
            export.finish()
            return
        }
        let picker = NSSharingServicePicker(items: payload)
        let session = sharingSession(export: export, interaction: interaction)
        session.picker = picker
        picker.delegate = session
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    private func sharingSession(export: ShelfExportSession, interaction: IslandInteractionToken? = nil, opensWindow: Bool = false) -> ShelfSharingSession {
        let id = UUID()
        let state = appState
        var handoff = opensWindow ? state.beginPresentationHandoff(.window, for: .shelf) : nil
        let session = ShelfSharingSession(export: export, onServiceChosen: {
            if let interaction { state.endControlInteraction(interaction) }
            if handoff == nil { handoff = state.beginPresentationHandoff(.window, for: .shelf) }
        }) { [weak self] in
            if let interaction { state.endControlInteraction(interaction) }
            if let handoff { state.finishPresentationHandoff(handoff, outcome: .cancelled) }
            self?.sharingSessions.removeValue(forKey: id)
        }
        sharingSessions[id] = session
        return session
    }

    func shareViaAirDrop(rawItems: [Any], export: ShelfExportSession) -> Bool {
        guard !rawItems.isEmpty,
              let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: rawItems) else {
            export.finish()
            return false
        }

        let session = sharingSession(export: export, opensWindow: true)
        session.service = service
        service.delegate = session
        service.perform(withItems: rawItems)
        return true
    }
}

@MainActor
final class ShelfQuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private let appState: AppState
    private var handoff: IslandPresentationHandoff?

    init(appState: AppState) { self.appState = appState }

    private(set) var previewIDs: Set<UUID> = []
    private var previewURLs: [URL] = []
    private var scopedURLs: [URL] = []

    func close() {
        if QLPreviewPanel.sharedPreviewPanelExists() {
            if let panel = QLPreviewPanel.shared(), panel.delegate === self {
                panel.orderOut(nil)
                panel.dataSource = nil
                panel.delegate = nil
            }
        }
        if let handoff { appState.finishPresentationHandoff(handoff, outcome: .cancelled) }
        handoff = nil
        previewIDs.removeAll()
        previewURLs.removeAll()
        closeScopedURLs()
    }

    func preview(_ url: URL) {
        preview(ShelfPreview(items: [.file(from: url)], focusedID: nil))
    }

    func preview(_ selection: ShelfPreview) {
        guard !selection.urls.isEmpty, let panel = QLPreviewPanel.shared(),
              let session = appState.beginPresentationHandoff(.window, for: .shelf, replacing: handoff) else { return }
        let context = IslandWindowContext(sourceWindow: NSApp.currentEvent?.window, appState: appState)
        handoff = session
        closeScopedURLs()
        previewIDs = selection.itemIDs
        previewURLs = selection.urls
        scopedURLs = previewURLs.filter { $0.startAccessingSecurityScopedResource() }
        if let context {
            let frame = IslandWindowPlacement.frame(size: panel.frame.size, savedFrame: panel.frame,
                visibleFrame: context.screen.visibleFrame, islandFrame: context.islandFrame,
                minimumSize: IslandWindowPlacement.minimumFrameSize(for: panel, contentMinimum: NSSize(width: 200, height: 200)))
            panel.setFrame(frame, display: false)
        }

        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = selection.startIndex
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            previewURLs.count
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated {
            previewURLs.indices.contains(index) ? previewURLs[index] as NSURL : nil
        }
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { close() }
    }

    private func closeScopedURLs() {
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
    }
}
