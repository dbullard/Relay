//
//  AutomationSandboxBanner.swift
//  Relay
//
//  The purple bar that stays on screen while sandbox mode is on, and its log.
//

import SwiftUI

/// Always on screen while sandbox mode is on, in Live Mode too, so nobody runs a service with it
/// on without noticing. Going live with it on asks what to do.
struct AutomationSandboxBanner: View {
    let isLiveMode: Bool
    var buttonHeight: CGFloat = 28

    @ObservedObject private var sandbox = AutomationSandbox.shared
    @State private var showsLiveWarning = false

    var body: some View {
        VStack(spacing: 8) {
            if sandbox.isOn {
                if showsLiveWarning { liveWarning }
                if sandbox.showsLog { AutomationSandboxLog(sandbox: sandbox, buttonHeight: buttonHeight) }
                capsule
            }
        }
        .onChange(of: isLiveMode, initial: false) { _, isLive in
            showsLiveWarning = isLive && sandbox.isOn
        }
        .onChange(of: sandbox.isOn, initial: false) { _, isOn in
            if !isOn { showsLiveWarning = false }
        }
    }

    private var capsule: some View {
        HStack(spacing: 8) {
            Label("Sandbox: Nothing Is Sent", systemImage: "testtube.2")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.white)
                .fixedSize()
                .padding(.trailing, 2)
            capsuleButton(sandbox.showsLog ? "Hide Log" : "Show Log") { sandbox.showsLog.toggle() }
            capsuleButton("Turn Off") { sandbox.setOn(false) }
                .accessibilityLabel("Turn Off Sandbox Mode")
        }
        .padding(.leading, 14)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .background(Capsule(style: .continuous).fill(Color.purple))
        .compositingGroup()
        .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
        .help("Automations and Button tiles log what they would send. Other tiles still control your gear.")
        .accessibilityElement(children: .contain)
    }

    private func capsuleButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .frame(height: buttonHeight)
                .background(Capsule(style: .continuous).fill(Color.black.opacity(0.45)))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var liveWarning: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("You\u{2019}re Live in Sandbox Mode", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("Automations won\u{2019}t send anything to your gear. If this is a service, turn sandbox mode off. Automations that run when you go live were only logged.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button { showsLiveWarning = false } label: {
                    Text("Stay in Sandbox").frame(minHeight: buttonHeight - 8)
                }
                .buttonStyle(.bordered)
                Button { sandbox.setOn(false) } label: {
                    Text("Turn Off Sandbox").frame(minHeight: buttonHeight - 8)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 380)
        .sandboxPanel()
    }
}

/// What automations did since sandbox mode was turned on, newest at the bottom.
private struct AutomationSandboxLog: View {
    @ObservedObject var sandbox: AutomationSandbox
    let buttonHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Sandbox Log")
                    .font(.headline)
                Spacer()
                Button("Copy") { copy() }
                Button("Clear") { sandbox.clearLog() }
            }
            .disabled(sandbox.entries.isEmpty)
            .controlSize(buttonHeight > 28 ? .large : .small)
            Divider()
            if sandbox.entries.isEmpty {
                Text("Fire a trigger or press a Button tile. What it would send shows here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(sandbox.entries) { entry in
                            AutomationSandboxLogRow(entry: entry)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .padding(14)
        .frame(width: 480, height: 280)
        .sandboxPanel()
    }

    private func copy() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sandbox.logText, forType: .string)
        #else
        UIPasteboard.general.string = sandbox.logText
        #endif
    }
}

private struct AutomationSandboxLogRow: View {
    let entry: AutomationSandboxEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.at, format: .dateTime.hour().minute().second())
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(entry.kind == .notSent ? Color.purple : Color.secondary)
                .frame(width: 14)
                .accessibilityLabel(entry.kind.label ?? "Done")
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .font(.callout.weight(.medium))
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.leading, entry.kind == .trigger ? 0 : 12)
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch entry.kind {
        case .trigger: return "bolt.fill"
        case .notSent: return "paperplane"
        case .done: return "checkmark"
        }
    }
}

private extension View {
    func sandboxPanel() -> some View {
        background(.ultraThickMaterial, in: .rect(cornerRadius: 12, style: .continuous))
            .compositingGroup()
            .shadow(radius: 8)
            .accessibilityElement(children: .contain)
    }
}
