//
//  DashboardAIAccessSettingsView.swift
//  Relay
//
//  Settings › AI Access: lets AI apps on this Mac read the dashboard, says what they may see,
//  and shows what they asked. Mac only.
//

import AppKit
import SwiftUI

struct DashboardAIAccessSettingsView: View {
    @ObservedObject private var access: AIAccessController
    private let setup: AIAccessSetup
    private let history: AutomationHistory?

    @State private var copied: Copied?
    @State private var showsAllRequests = false

    private enum Copied { case claudeCode, claudeDesktop }
    private static let fewRequests = 8

    init(access: AIAccessController = .shared, setup: AIAccessSetup = AIAccessSetup(), history: AutomationHistory? = .shared) {
        self.access = access
        self.setup = setup
        self.history = history
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("AI Access")
                        .font(.title2.bold())
                    Text("Preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("Ask an AI app such as Claude why a tile is blank, what's wrong with an automation, or why an alert didn't fire on Sunday.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                switches
                connect
                requests
                if let history { AutomationHistorySettingsSection(history: history) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }

    // MARK: Switches

    private var switches: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                row("Let AI apps on this Mac read Relay", isOn: $access.isOn)
                    .font(.headline)
                caption("AI apps can look at your dashboards, devices and automation history. They can't change or control anything. What they read is sent to the AI company they use. Any app you run on this Mac could ask.")
                if let problem = access.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                Text("Also share")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                row("People's names", isOn: $access.policy.showsPeople)
                row("Device addresses", isOn: $access.policy.showsAddresses)
                row("Messages, rundowns and transcripts", isOn: $access.policy.showsText)
                caption("Passwords and sign-ins are never shared. Names you typed into tiles, tabs and devices are always visible.")
            }
            .padding(4)
        }
    }

    private func row(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Connect an app

    private var connect: some View {
        GroupBox("Connect an app") {
            VStack(alignment: .leading, spacing: 10) {
                if setup.hasToMove {
                    Text("Move Relay to your Applications folder first, then open it from there.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    app("Claude Code", "Paste this into Terminal.", text: setup.claudeCodeCommand, .claudeCode)
                    Divider()
                    app("Claude desktop app", "In Claude, open Settings › Developer › Edit Config and add this to the file. Then quit and reopen Claude.",
                        text: setup.claudeDesktopJSON, .claudeDesktop)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private func app(_ name: String, _ steps: String, text: String, _ which: Copied) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                caption(steps)
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = which
            } label: {
                Label(copied == which ? "Copied" : "Copy", systemImage: copied == which ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(copied == which ? "Copied for \(name)" : "Copy for \(name)")
        }
        .task(id: copied) {
            guard copied == which else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = nil }
        }
    }

    // MARK: Recent requests

    private var requests: some View {
        GroupBox("Recent requests") {
            VStack(alignment: .leading, spacing: 6) {
                if access.activity.isEmpty {
                    caption("No requests yet.")
                }
                ForEach(access.activity.prefix(showsAllRequests ? AIAccessController.mostActivity : Self.fewRequests)) { request($0) }
                if access.activity.count > Self.fewRequests {
                    Button(showsAllRequests ? "Show Fewer" : "Show All \(access.activity.count)") { showsAllRequests.toggle() }
                        .monospacedDigit()
                }
                if !access.activity.isEmpty {
                    caption("This list is cleared when you quit Relay.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private func request(_ request: AIAccessActivity) -> some View {
        let title = AIToolCatalog.tools.first { $0.name == request.tool }?.title ?? request.tool
        let isAnswered = request.outcome == "answered"
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(request.at, format: .dateTime.hour().minute().second())
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: request.subject.map { "\(title): \($0)" } ?? title)
                    .lineLimit(1)
                Text(verbatim: isAnswered ? request.client : "\(request.client) · \(request.outcome)")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if isAnswered {
                Text(request.bytes.formatted(.byteCount(style: .file)))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}
