import Foundation

/// A temporary HUD covers the current selection. Replacing it never makes the
/// outgoing HUD a return target, and disabling the selection removes it underneath.
struct IslandNavigation: Equatable {
    struct HUD: Equatable {
        let module: ActiveModule
        let duration: TimeInterval
    }

    private(set) var selection: ActiveModule?
    private(set) var tab: FullExpandedTab = .home
    private var explicitlySelected = false
    var hud: HUD?

    var active: ActiveModule? { hud?.module ?? selection }
    var explicitSelection: ActiveModule? { explicitlySelected && hud == nil ? selection : nil }

    mutating func select(_ module: ActiveModule?, explicit: Bool) {
        if explicit { hud = nil }
        selection = module
        explicitlySelected = explicit
    }

    mutating func selectTab(_ target: FullExpandedTab) {
        tab = target
        hud = nil
        switch target {
        case .home: explicitlySelected = false
        case .module(let module): select(module, explicit: true)
        }
    }

    mutating func collapse() {
        hud = nil
        select(nil, explicit: false)
    }

    mutating func retainEnabled(_ enabled: Set<ModuleType>) {
        if case .builtIn(let module) = hud?.module, !enabled.contains(module) { hud = nil }
        if case .builtIn(let module) = selection, !enabled.contains(module) { select(nil, explicit: false) }
        if case .module(.builtIn(let module)) = tab, !enabled.contains(module) { tab = .home }
    }
}
