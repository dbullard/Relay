import SwiftUI

/// Opens from the Automation view's tab pill ("Sunday AM · All tabs ⌄"): sets the current
/// tab's automation scope and switches to another tab.
struct AutomationScopePopover: View {
    struct TabRow: Identifiable {
        let id: UUID
        let name: String
        let mode: DashboardTab.AutomationMode
        let isCurrent: Bool
    }

    let currentTabName: String
    let currentMode: DashboardTab.AutomationMode
    let rows: [TabRow]
    let showPrimer: Bool
    let onSetMode: (DashboardTab.AutomationMode) -> Void
    let onSelectTab: (UUID) -> Void

    @State private var primerVisible: Bool

    init(
        currentTabName: String,
        currentMode: DashboardTab.AutomationMode,
        rows: [TabRow],
        showPrimer: Bool,
        onSetMode: @escaping (DashboardTab.AutomationMode) -> Void,
        onSelectTab: @escaping (UUID) -> Void
    ) {
        self.currentTabName = currentTabName
        self.currentMode = currentMode
        self.rows = rows
        self.showPrimer = showPrimer
        self.onSetMode = onSetMode
        self.onSelectTab = onSelectTab
        _primerVisible = State(initialValue: showPrimer)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if primerVisible {
                Text("Automation can be shared across all tabs, or kept private to one tab.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }

            header
            Divider()
            tabList
        }
        .frame(width: 320)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Automation for \u{201C}\(currentTabName)\u{201D}")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        primerVisible.toggle()
                    }
                } label: {
                    Image(systemName: primerVisible ? "questionmark.circle.fill" : "questionmark.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(primerVisible ? "Hide explanation" : "What does this mean?")
            }

            Picker("Scope", selection: Binding(
                get: { currentMode },
                set: { onSetMode($0) }
            )) {
                Text("All tabs").tag(DashboardTab.AutomationMode.universal)
                Text("This tab").tag(DashboardTab.AutomationMode.perTab)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(currentMode == .universal
                 ? "Every tab runs this same automation. Edits here change it everywhere."
                 : "Only this tab runs this automation. Other tabs are unaffected.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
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
                        Label(
                            row.mode == .universal ? "Shared" : "This tab",
                            systemImage: row.mode == .universal ? "link" : "lock"
                        )
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 11))
                        .foregroundStyle(row.mode == .universal ? Color.accentColor : Color.orange)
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
