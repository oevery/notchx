import SwiftUI

struct FullExpandedView: View {
    let layout: IslandLayout
    private var selectedTab: FullExpandedTab { layout.tab }
    var shelf: ShelfStore? = nil
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            if !layout.hasFullExpandedShoulderBarSpace {
                FullExpandedTopBarView(layout: .inline, selectedTab: selectedTab, contentWidth: layout.pageWidth)
                    .environmentObject(appState)
                    .padding(.bottom, FullExpandedLayout.toolbarSpacing)
                    .zIndex(1)
            }

            IslandPageTransition(key: selectedTab) {
                let tab = selectedTab
                IslandContentScope(state: .fullExpanded, tab: tab) {
                    currentTabContent(for: tab)
                        .modifier(IslandPageLayout(layout: layout))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func currentTabContent(for tab: FullExpandedTab) -> some View {
        switch tab {
        case .home:
            IslandReadingArea {
                HomeScreenView(panels: appState.homePanels, weatherPreferences: appState.weatherPreferences,
                               availableWidth: layout.pageWidth)
            }
        case .module(let module):
            ModuleContent(module: module, full: true, shelf: shelf)
        }
    }
}

enum FullExpandedTopBarLayout {
    case inline
    case shoulder
}

struct FullExpandedTopBarView: View {
    @EnvironmentObject private var appState: AppState
    let layout: FullExpandedTopBarLayout
    let selectedTab: FullExpandedTab
    var contentWidth: CGFloat = 0
    var notchGap: CGFloat = 0

    private let spacing = FullExpandedLayout.toolbarGap
    private let tabWidth = FullExpandedLayout.iconTabWidth

    var body: some View {
        Group {
            if layout == .shoulder {
                let width = FullExpandedLayout.shoulderWidth(contentWidth: contentWidth, notchGap: notchGap)
                HStack(spacing: 0) {
                    navigation(width: width)
                    Color.clear.frame(width: notchGap)
                    actions.frame(width: width, alignment: .trailing)
                }
                .padding(.horizontal, FullExpandedLayout.shoulderHorizontalPadding)
                .padding(.top, FullExpandedLayout.shoulderTopInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                HStack(spacing: spacing) {
                    // Reserve the reminder slot even when empty so alerts never move the tabs.
                    navigation(width: max(0, contentWidth - 3 * (tabWidth + spacing)))
                    actions.frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.bottom, FullExpandedLayout.inlineToolbarBottomPadding)
                .frame(height: FullExpandedLayout.inlineToolbarHeight)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("island-module-navigation")
        .islandLocalGestures()
        .disabled(appState.isKeyboardCleaningActive)
    }

    private func navigation(width: CGFloat) -> some View {
        let modules = appState.enabledModulesInOrder
        let capacity = max(0, Int((width + spacing) / (tabWidth + spacing)) - 2)
        let common = modules.prefix(capacity)
        let overflow = selectedTab != .home && !common.contains { selectedTab == .module(.builtIn($0)) }
        let label = L10n.text("All modules")
        return HStack(spacing: spacing) {
            tabButton(.home)
            ForEach(common) { module in
                tabButton(.module(.builtIn(module)))
            }
            IslandMenuButton(label: overflow ? label + ", " + L10n.text(selectedTab.title) : label,
                             symbol: overflow ? selectedTab.iconName : "square.grid.2x2",
                             identifier: "island-all-modules", module: nil,
                             items: modules.map { module in
                let tab = FullExpandedTab.module(.builtIn(module))
                return IslandMenuItem(title: L10n.text(module.displayName), symbol: module.icon,
                                      isSelected: tab == selectedTab,
                                      activitySummary: { appState.activitySummary(for: module) }) {
                    appState.selectFullExpandedTab(tab)
                }
            }, usesSharedBezel: false)
            .basicControlSize(.small)
            .frame(width: tabWidth, height: Constants.islandControlHeight)
            .background(overflow ? Color.white.opacity(0.14) : .clear, in: Capsule())
            .help(label)
        }
        .frame(width: width, alignment: .leading)
    }

    private func tabButton(_ tab: FullExpandedTab) -> some View {
        FullExpandedTabButton(tab: tab, isSelected: tab == selectedTab) {
            appState.selectFullExpandedTab(tab)
        }
        .frame(width: tabWidth)
    }

    private var actions: some View {
        HStack(spacing: spacing) {
            if !appState.pendingIslandEvents.isEmpty {
                PendingIslandEventsMenu().frame(width: tabWidth)
            }
            lockButton
            settingsButton
        }
    }

    private var settingsButton: some View {
        Button {
            AppDelegate.showSettingsWindow(fromIsland: appState)
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IslandPalette.icon)
                .frame(width: Constants.islandControlHeight, height: Constants.islandControlHeight)
        }
        .buttonStyle(IslandButtonStyle(.icon))
        .accessibilityLabel(Text("Settings"))
        .accessibilityIdentifier("island-settings")
        .hoverPointer()
        .help("Settings")
    }

    private var lockButton: some View {
        let isLocked = appState.lockFullExpandedInPlace

        return Button {
            appState.toggleFullExpandedLock()
        } label: {
            Image(systemName: isLocked ? "lock.fill" : "lock.open")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isLocked ? IslandPalette.primary : IslandPalette.icon)
                .frame(width: Constants.islandControlHeight, height: Constants.islandControlHeight)
        }
        .buttonStyle(IslandButtonStyle(.icon, selected: isLocked))
        .accessibilityLabel(isLocked ? L10n.text("Unlock island") : L10n.text("Lock island open"))
        .hoverPointer()
        .help(isLocked ? L10n.text("Unlock island") : L10n.text("Lock island open"))
    }

}

private struct FullExpandedTabButton: View {
    let tab: FullExpandedTab
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            tabIcon
                .foregroundStyle(isSelected ? IslandPalette.primary : IslandPalette.icon)
                .frame(width: FullExpandedLayout.iconTabWidth, height: Constants.islandControlHeight)
        }
        .buttonStyle(IslandButtonStyle(.navigation, selected: isSelected))
        .accessibilityLabel(L10n.text(tab.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .hoverPointer()
        .help(L10n.text(tab.title))
    }

    @ViewBuilder
    private var tabIcon: some View {
        if let iconImage = tab.iconImage {
            Image(nsImage: iconImage)
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: 11, height: 11)
        } else {
            Image(systemName: tab.iconName)
                .font(.system(size: 11, weight: .semibold))
        }
    }
}
