//
//  AutomationHistorySettingsSection.swift
//  Relay
//
//  Settings › AI Access: what the automation history is, how much is saved, and
//  Clear History. Mac only, like the history itself.
//

import SwiftUI

struct AutomationHistorySettingsSection: View {
    let history: AutomationHistory

    /// Nil until it has been read.
    @State private var savedBytes: Int?
    @State private var isConfirming = false
    @State private var isClearing = false
    @State private var couldNotClear = false

    var body: some View {
        GroupBox("Automation History") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Relay notes when your automations ran, whether each action was sent, and why not if it wasn't. It does this even when AI Access is off. The history stays on this Mac for \(AutomationHistoryFile.keepDays) days. Device names, addresses and message text are left out.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    Button("Clear History…", role: .destructive) { isConfirming = true }
                        .disabled(isClearing || (savedBytes ?? 0) == 0)
                    if let savedBytes {
                        Text(savedBytes == 0 ? "Nothing saved" : "\(savedBytes.formatted(.byteCount(style: .file))) saved")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                if couldNotClear {
                    Text("Some of the history couldn't be deleted. Try again.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
        .task { savedBytes = await history.savedBytes() }
        .confirmationDialog("Clear automation history?", isPresented: $isConfirming) {
            Button("Clear History", role: .destructive) { clear() }
        } message: {
            Text("This deletes everything saved so far and can't be undone. Your automations aren't changed, and Relay keeps recording new runs.")
        }
    }

    private func clear() {
        isClearing = true
        Task {
            couldNotClear = await !history.clear()
            savedBytes = await history.savedBytes()
            isClearing = false
        }
    }
}
