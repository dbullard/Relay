//
//  DashboardWebBrowserSettingsView.swift
//  Relay
//
//  Web Browser settings: a read-only link to this computer's open tab, for any web browser
//  on the network. It shares the network port with linked computers (Linked Computers →
//  Advanced).
//

import SwiftUI

#if os(iOS)
import UIKit
#endif

#if os(macOS)
import AppKit
#endif

struct DashboardWebBrowserSettingsView: View {
    @EnvironmentObject private var lanService: LANSharedTabsService
    @Environment(\.openURL) private var openURL

    @AppStorage("lan_browser_view_only_enabled")
    private var browserViewOnlyEnabled: Bool = false

    @AppStorage("lan_browser_listen_port")
    private var browserListenPort: Int = BrowserPortValidation.defaultPort

    @State private var copiedLink = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Web Browser")
                        .font(.title2.bold())
                    Text("Open the tab showing on this computer in Safari, Chrome or any other web browser on the network. It's view-only.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: $browserViewOnlyEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("View in a web browser")
                                Text("Anyone on this network can open the link and see the tab open here. Relay computers that aren't linked can also view your tabs.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if browserViewOnlyEnabled {
                            Divider()
                            linkRow
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
                }

                Text("Uses network port \(String(browserListenPort)), the same one linked computers use. Change it in Linked Computers → Advanced.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer()
            }
            .padding(24)
            .toggleStyle(.switch)
        }
    }

    @ViewBuilder
    private var linkRow: some View {
        if let baseURL = lanService.browserBaseURL() {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(baseURL.absoluteString)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button(copiedLink ? "Copied" : "Copy Link") {
                        copyToPasteboard(baseURL.absoluteString)
                        copiedLink = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedLink = false }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Open") { openURL(baseURL) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Text("The link always shows the tab currently open on this computer.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("Waiting for a network address…")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func copyToPasteboard(_ value: String) {
        #if os(iOS)
        UIPasteboard.general.string = value
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }
}
