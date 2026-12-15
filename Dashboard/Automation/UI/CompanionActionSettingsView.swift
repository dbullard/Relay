import SwiftUI

/// Settings for one Companion action (the automation node and Button tile commands): which
/// Companion, what to do, and the button or variable.
struct CompanionActionSettingsView: View {
    @Binding var config: CompanionActionConfig
    /// Relay's values for autocomplete, read only while typing.
    var variableValues: () -> [String: String] = { [:] }
    /// Off in an automation node, which already shows the problem at the top.
    var showsProblem = true

    @ObservedObject private var store = CompanionProfilesStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // With one connection there's nothing to choose, unless the saved choice is gone.
            if store.profiles.count > 1 || (config.profileId != nil && store.profile(for: config.profileId) == nil) {
                row("Companion") {
                    GraphPicker("Companion", selection: $config.profileId) {
                        Text(store.profiles.count == 1 ? "The only one" : "Choose\u{2026}").tag(UUID?.none)
                        ForEach(store.profiles) { profile in
                            Text(profile.isEnabled ? profile.displayName : "\(profile.displayName) (off)")
                                .tag(Optional(profile.id))
                        }
                    }
                    .labelsHidden()
                }
            }

            row("Action") {
                GraphPicker("Action", selection: $config.kind) {
                    ForEach(CompanionActionConfig.Kind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
            }

            if config.kind == .setVariable {
                row("Variable") {
                    GraphTextField("Custom variable name", text: $config.variableName)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                }
                row("Value") {
                    AutomationVariableTokenField(title: "Value", text: $config.variableValue, variableValues: variableValues())
                }
            } else {
                row("Button") {
                    GraphTextField("Page/row/column", text: $config.button)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                }
            }

            if showsProblem, let problem = store.problem(for: config.profileId) ?? config.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footnote: String {
        switch config.kind {
        case .holdDown:
            return "Add a Release action too, or the button stays held."
        case .setVariable:
            return "The custom variable must already exist in Companion."
        default:
            return "Type the position as Companion shows it, for example 1/0/3."
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .opacity(0.8)
                .lineLimit(1)
                .frame(width: 70, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
