import SwiftUI

/// Opens from the Automation view's tab pill ("Sunday AM ⌄"): switches to another tab. The
/// automation board is shared by every tab; tabs synced from another computer keep that
/// computer's automation and are marked "Synced".
struct AutomationScopePopover: View {
    struct TabRow: Identifiable {
        let id: UUID
        let name: String
        let mode: DashboardTab.AutomationMode
        let isCurrent: Bool
    }

    let currentTabName: String
    let currentTabHasOwnAutomation: Bool
    let rows: [TabRow]
    let onSelectTab: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(currentTabHasOwnAutomation
                 ? "\u{201C}\(currentTabName)\u{201D} is synced from another computer and runs that computer\u{2019}s automation."
                 : "One automation board runs on every tab. Nodes from tiles show which tab they\u{2019}re on.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            tabList
        }
        .frame(width: 320)
    }

    private var tabList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Switch tab")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
            ForEach(rows) { row in
                Button {
                    onSelectTab(row.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .opacity(row.isCurrent ? 1 : 0)
                            .frame(width: 14)
                        Text(row.name)
                            .font(.system(size: 13, weight: row.isCurrent ? .medium : .regular))
                            .lineLimit(1)
                        Spacer()
                        if row.mode == .perTab {
                            Label("Synced", systemImage: "lock")
                                .labelStyle(.titleAndIcon)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.orange)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 28)
                    .background(row.isCurrent ? Color.primary.opacity(0.06) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
            }
        }
        .padding(.bottom, 8)
    }
}
