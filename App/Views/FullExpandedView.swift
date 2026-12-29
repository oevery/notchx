import SwiftUI

struct FullExpandedView: View {
    let layout: IslandLayout
    private var selectedTab: FullExpandedTab { layout.tab }
    var shelf: ShelfStore? = nil
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            if !layout.hasFullExpandedShoulderBarSpace {
                FullExpandedTopBarView(layout: .inline, selectedTab: selectedTab)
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
    @ObservedObject private var batteryManager = BatteryManager.shared
    @ObservedObject private var notificationManager = NotificationManager.shared

    let layout: FullExpandedTopBarLayout
    let selectedTab: FullExpandedTab
    var contentWidth: CGFloat = 0
    var notchGap: CGFloat = 0

    private let shoulderTabSpacing = FullExpandedLayout.toolbarGap
    private let iconTabWidth = FullExpandedLayout.iconTabWidth
    private let pendingMenuWidth: CGFloat = 24
    private let settingsLeadingInset: CGFloat = 4

    var body: some View {
        Group {
            if layout == .shoulder {
                shoulderBar
            } else {
                inlineBar
                    .frame(height: FullExpandedLayout.inlineToolbarHeight)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("island-module-navigation")
        .disabled(appState.isKeyboardCleaningActive)
    }

    private var inlineBar: some View {
        HStack(spacing: FullExpandedLayout.toolbarGap) {
            PendingIslandEventsMenu()
            ScrollViewReader { proxy in
                StableScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: FullExpandedLayout.toolbarGap) {
                        ForEach(visibleTabs) { tab in
                            FullExpandedTabButton(
                                tab: tab,
                                isSelected: tab == selectedTab
                            ) {
                                appState.selectFullExpandedTab(tab)
                            }
                            .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, FullExpandedLayout.inlineToolbarBottomPadding)
                }
                .onChange(of: selectedTab) { _, newTab in
                    withAnimation(appState.motion.reduced ? nil : appState.motion.content) {
                        proxy.scrollTo(newTab.id, anchor: .leading)
                    }
                }
                .onChange(of: appState.currentState) { _, newState in
                    if newState == .fullExpanded {
                        proxy.scrollTo(selectedTab.id, anchor: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingShoulderControls
                .padding(.bottom, FullExpandedLayout.inlineToolbarBottomPadding)
        }
    }

    private var shoulderBar: some View {
        HStack(spacing: 0) {
            leadingShoulderTabs

            Color.clear.frame(width: notchGap)

            trailingShoulderControls
                .frame(width: shoulderWidth, alignment: .trailing)
        }
        .padding(.horizontal, FullExpandedLayout.shoulderHorizontalPadding)
        .padding(.top, FullExpandedLayout.shoulderTopInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    private var leadingShoulderTabs: some View {
        HStack(spacing: shoulderTabSpacing) {
            if !appState.pendingIslandEvents.isEmpty {
                PendingIslandEventsMenu().frame(width: pendingMenuWidth)
            }
            FullExpandedTabButton(
                tab: .home,
                isSelected: selectedTab == .home,
                showsTitle: false
            ) {
                appState.selectFullExpandedTab(.home)
            }
            .frame(width: iconTabWidth)

            ScrollViewReader { proxy in
                StableScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: shoulderTabSpacing) {
                        ForEach(moduleTabs) { tab in
                            FullExpandedTabButton(
                                tab: tab,
                                isSelected: tab == selectedTab,
                                showsTitle: false
                            ) {
                                appState.selectFullExpandedTab(tab)
                            }
                            .frame(width: iconTabWidth)
                            .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(width: shoulderModuleViewportWidth, alignment: .leading)
                .clipped()
                .onAppear {
                    scrollShoulderTabs(with: proxy, animated: false)
                }
                .onChange(of: selectedTab) { _, _ in
                    scrollShoulderTabs(with: proxy, animated: true)
                }
                .onChange(of: appState.currentState) { _, newState in
                    if newState == .fullExpanded {
                        scrollShoulderTabs(with: proxy, animated: false)
                    }
                }
            }
        }
        .frame(width: shoulderWidth, alignment: .leading)
        .clipped()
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

    private var batteryButton: some View {
        let isSelected = selectedTab == .module(.builtIn(.battery))

        return Button {
            appState.selectFullExpandedTab(.module(.builtIn(.battery)))
        } label: {
            Image(systemName: batteryManager.batteryIconName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(batteryButtonTint(isSelected: isSelected))
                .frame(width: Constants.islandControlHeight, height: Constants.islandControlHeight)
        }
        .buttonStyle(IslandButtonStyle(.icon, selected: isSelected))
        .accessibilityLabel(Text("Battery"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .hoverPointer()
        .help("Battery")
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

    private var trailingShoulderControls: some View {
        HStack(spacing: FullExpandedLayout.toolbarGap) {
            lockButton
            if appState.batteryEnabled {
                batteryButton
            }
            if appState.notificationsEnabled {
                notificationButton
            }
            settingsButton
        }
        .padding(.leading, settingsLeadingInset)
    }

    private var notificationButton: some View {
        let isSelected = selectedTab == .module(.builtIn(.notifications))

        return Button {
            appState.selectFullExpandedTab(.module(.builtIn(.notifications)))
        } label: {
            Image(systemName: "bell.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isSelected ? IslandPalette.primary : IslandPalette.icon)
                .frame(width: Constants.islandControlHeight, height: Constants.islandControlHeight)
                .overlay(alignment: .topTrailing) {
                    if notificationManager.recentNotifications.isEmpty {
                        EmptyView()
                    } else {
                        notificationCountBadge
                    }
                }
        }
        .buttonStyle(IslandButtonStyle(.icon, selected: isSelected))
        .accessibilityLabel(Text("Notifications"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .hoverPointer()
        .help("Notifications")
    }

    private var notificationCountBadge: some View {
        Text(notificationCountText)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(white: 0.24))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(IslandPalette.separator, lineWidth: 1)
            )
            .offset(x: 3, y: -2)
    }

    private var moduleTabs: [FullExpandedTab] {
        visibleTabs.filter { $0 != .home }
    }

    private var visibleTabs: [FullExpandedTab] {
        appState.fullExpandedTabs.filter { tab in
            if case .module(.builtIn(.notifications)) = tab {
                return false
            }
            return true
        }
    }

    private var shoulderModuleViewportWidth: CGFloat {
        let visibleModuleCount: CGFloat = 3
        let contentWidth = (iconTabWidth * visibleModuleCount) + (shoulderTabSpacing * max(0, visibleModuleCount - 1)) + 4
        return min(leadingScrollableWidth, contentWidth)
    }

    private var shoulderWidth: CGFloat {
        FullExpandedLayout.shoulderWidth(contentWidth: contentWidth, notchGap: notchGap)
    }

    private var leadingScrollableWidth: CGFloat {
        let pendingWidth = appState.pendingIslandEvents.isEmpty ? 0 : pendingMenuWidth + shoulderTabSpacing
        return max(0, shoulderWidth - iconTabWidth - shoulderTabSpacing - pendingWidth)
    }

    private var notificationCountText: String {
        let count = notificationManager.recentNotifications.count
        if count > 99 {
            return "99+"
        }
        return "\(count)"
    } 

    private func scrollShoulderTabs(with proxy: ScrollViewProxy, animated: Bool) {
        guard case .module(let module) = selectedTab else { return }
        let targetTab = FullExpandedTab.module(module)
        guard moduleTabs.contains(targetTab) else { return }
        let target = targetTab.id

        withAnimation(animated && !appState.motion.reduced ? appState.motion.content : nil) {
            proxy.scrollTo(target, anchor: .leading)
        }
    }

    private func batteryButtonTint(isSelected: Bool) -> AnyShapeStyle {
        guard batteryManager.hasLoadedInitialSnapshot else { return AnyShapeStyle(IslandPalette.secondary) }
        if batteryManager.isCharging {
            return AnyShapeStyle(Color.green.opacity(isSelected ? 0.96 : 0.84))
        }
        if batteryManager.batteryLevel <= 10 {
            return AnyShapeStyle(Color.red.opacity(isSelected ? 0.96 : 0.82))
        }
        if batteryManager.batteryLevel <= 20 {
            return AnyShapeStyle(Color.yellow.opacity(isSelected ? 0.96 : 0.82))
        }
        return AnyShapeStyle(isSelected ? IslandPalette.primary : IslandPalette.icon)
    }
}

private struct FullExpandedTabButton: View {
    let tab: FullExpandedTab
    let isSelected: Bool
    var showsTitle: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                tabIcon
                    .foregroundStyle(isSelected ? IslandPalette.primary : IslandPalette.icon)

                if showsTitle && isSelected {
                    Text(L10n.text(tab.title))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, showsTitle && isSelected ? 11 : 10)
            .padding(.vertical, 6)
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
