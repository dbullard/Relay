import Foundation

/// Pure scope logic for the resolved editor binding and the runtime.
/// No SwiftUI, no side effects — directly unit-testable.
enum AutomationScopeResolver {

    /// The graph the editor should display/edit for a tab.
    static func effectiveGraph(tab: DashboardTab, universalGraph: DashboardGraph?) -> DashboardGraph? {
        switch tab.automationMode {
        case .universal: return universalGraph
        case .perTab:    return tab.graph
        }
    }

    /// Whether a source filter (e.g. WordTriggerRule.sourceIds) accepts an event from a given source.
    /// Empty filter means "any source".
    static func sourceMatches(filter: [UUID], eventSourceID: UUID) -> Bool {
        filter.isEmpty || filter.contains(eventSourceID)
    }
}
