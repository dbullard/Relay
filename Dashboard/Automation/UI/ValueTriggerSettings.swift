import SwiftUI

/// Settings for the Value trigger: which live value to watch, what it has to do, and how long for.
struct ValueTriggerSettings: View {
    typealias Config = DashboardGraph.ValueTriggerConfig

    @Binding var config: Config
    /// Relay's values for autocomplete, read only while typing.
    var variableValues: () -> [String: String] = { [:] }

    private var reading: ValueTriggerReading? {
        config.valueName == nil ? nil : SharedValueResolver().reading(token: config.token)
    }

    var body: some View {
        let reading = reading
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                AutomationVariableTokenField(
                    title: "Choose a value",
                    text: Binding(
                        get: { config.token },
                        set: { config.token = Config.keepingOneToken(in: $0, replacing: config.token) }
                    ),
                    variableValues: variableValues()
                )
                currentValue(reading)
            }

            GraphPicker("When it", selection: $config.rule) {
                ForEach(Config.Rule.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .graphPickerStyle(.menu)

            comparison(reading)

            secondsRow(config.rule == .changes ? "Settles for (s)" : "Stays that way for (s)", value: $config.holdSeconds)
            secondsRow("Cooldown (s)", value: $config.cooldownSeconds)

            if config.cooldownSeconds <= 0 {
                note("Without a cooldown, an automation that changes this value can keep setting itself off.", isProblem: true)
            }
            note("Relay checks about once a second. It doesn\u{2019}t fire for what the value already was when Live Mode started.")
        }
    }

    @ViewBuilder
    private func currentValue(_ reading: ValueTriggerReading?) -> some View {
        if config.valueName == nil {
            note("Pick one with the # button, or type its name.")
        } else if let reading {
            switch reading.freshness {
            case .current, .quiet:
                note("Now: \(reading.payload.displayValue.isEmpty ? "empty" : reading.payload.displayValue)")
            case .outOfDate:
                note("Was: \(reading.payload.displayValue). Relay isn\u{2019}t getting this right now, so it won\u{2019}t fire.", isProblem: true)
            }
        } else {
            note("Relay has no value by this name right now.", isProblem: true)
        }
    }

    @ViewBuilder
    private func comparison(_ reading: ValueTriggerReading?) -> some View {
        switch config.rule {
        case .changes:
            EmptyView()
        case .equals, .notEquals:
            if reading?.payload.booleanReading != nil {
                GraphPicker("Value", selection: trueOrFalse) {
                    if trueOrFalse.wrappedValue.isEmpty { Text("Choose\u{2026}").tag("") }
                    Text("True").tag("true")
                    Text("False").tag("false")
                }
                .graphPickerStyle(.menu)
            } else {
                comparisonField("Text or number")
            }
        case .above, .below:
            comparisonField("Number")
            if !config.comparison.isEmpty, SharedValuePayload.text(config.comparison).numberReading == nil {
                note("Enter a number, like 120.", isProblem: true)
            } else if let reading, reading.payload.numberReading == nil {
                note("This value isn\u{2019}t a number right now.", isProblem: true)
            }
        }
    }

    /// The comparison as one of the menu's choices, since it may have been typed as "yes" or "off".
    private var trueOrFalse: Binding<String> {
        Binding(
            get: { Config.boolean(config.comparison).map { $0 ? "true" : "false" } ?? "" },
            set: { config.comparison = $0 }
        )
    }

    private func comparisonField(_ placeholder: String) -> some View {
        HStack {
            Text("Value")
            Spacer()
            GraphTextField(placeholder, text: $config.comparison)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .frame(width: 150)
        }
    }

    private func secondsRow(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            GraphTextField("", value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = max(0, $0) }), format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 60)
        }
    }

    private func note(_ text: String, isProblem: Bool = false) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(isProblem ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
