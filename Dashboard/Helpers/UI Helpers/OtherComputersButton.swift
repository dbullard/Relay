//
//  OtherComputersButton.swift
//  Relay
//
//  The tab bar's way to the tabs of other computers: edit one together, view one, or copy one.
//  It stays where it is with nothing to open, and says why.
//

import SwiftUI

struct OtherComputersButton: View {
    let menu: OtherComputersMenu
    /// The tab being viewed now.
    let viewedShareID: String?
    let height: CGFloat
    let horizontalPadding: CGFloat
    /// The words beside the icon when there are tabs to open. The color says it without them.
    var showsText = true
    let onEditTogether: (SyncedTabManifest) -> Void
    let onView: (LANSharedTabManifest) -> Void
    let onCopy: (LANSharedTabManifest) -> Void
    let onStopViewing: () -> Void

    #if os(macOS)
    @State private var isPresented = false
    #endif

    private var hasTabs: Bool {
        menu.computers.contains { !$0.toEdit.isEmpty || !$0.toView.isEmpty }
    }

    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: "desktopcomputer")
                .imageScale(.small)
            // With nothing to open the icon is enough.
            if showsText, hasTabs || viewedShareID != nil {
                Text("Other Computers")
                    .font(.caption.weight(.semibold))
                    .fixedSize()
            }
        }
        .foregroundStyle(viewedShareID != nil ? AnyShapeStyle(SyncMirrorPresentation.mirrorColor)
                         : hasTabs ? AnyShapeStyle(SyncMirrorPresentation.syncColor) : AnyShapeStyle(.secondary))
        .padding(.horizontal, horizontalPadding)
        .frame(height: height)
        .contentShape(Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }

    private func title(_ name: String) -> String { name.isEmpty ? "Untitled Tab" : name }

    #if os(iOS)
    var body: some View {
        Menu { menuItems } label: { label }
            .buttonStyle(.plain)
            .accessibilityLabel("Other Computers")
            .animation(nil, value: viewedShareID)
    }

    /// Also the submenu in the More menu, when the toolbar has no room for the button.
    @ViewBuilder
    var menuItems: some View {
        if viewedShareID != nil {
            Button { onStopViewing() } label: { Label("Stop Viewing", systemImage: "xmark.circle") }
        }
        if let note = menu.note { Text(note) }
        ForEach(menu.computers) { computer in
            Section(computer.name) {
                if let note = computer.note { Text(note) }
                ForEach(computer.toEdit) { tab in
                    Button { onEditTogether(tab) } label: {
                        Label("Edit “\(title(tab.tabName))” Together", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                ForEach(computer.toView) { tab in
                    Button { onView(tab) } label: {
                        Label("View “\(title(tab.tabName))”", systemImage: viewedShareID == tab.shareId ? "checkmark" : "eye")
                    }
                }
                if !computer.toView.isEmpty {
                    Menu("Copy to This Dashboard") {
                        ForEach(computer.toView) { tab in Button(title(tab.tabName)) { onCopy(tab) } }
                    }
                }
            }
        }
    }
    #else
    var body: some View {
        Button { isPresented.toggle() } label: { label }
            .buttonStyle(.plain)
            .accessibilityLabel("Other Computers")
            .help("Open, view or copy tabs from your other computers")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) { list }
            .animation(nil, value: viewedShareID)
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if viewedShareID != nil {
                    ToolbarPopoverMenuRow(title: "Stop Viewing", systemImage: "xmark.circle") { run(onStopViewing) }
                    Divider().padding(.vertical, 4)
                }
                if let note = menu.note { noteText(note).padding(.vertical, 4) }
                ForEach(menu.computers) { computer in
                    Text(computer.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                    if let note = computer.note { noteText(note) }
                    ForEach(computer.toEdit) { tab in
                        ToolbarPopoverMenuRow(
                            title: "Edit “\(title(tab.tabName))” Together", systemImage: "arrow.triangle.2.circlepath"
                        ) { run { onEditTogether(tab) } }
                    }
                    ForEach(computer.toView) { tab in
                        HStack(spacing: 2) {
                            ToolbarPopoverMenuRow(
                                title: "View “\(title(tab.tabName))”", systemImage: viewedShareID == tab.shareId ? "checkmark" : "eye"
                            ) { run { onView(tab) } }
                            Button { run { onCopy(tab) } } label: {
                                Image(systemName: "square.and.arrow.down")
                                    .frame(width: 28, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Copy to This Dashboard")
                            .accessibilityLabel("Copy “\(title(tab.tabName))” to This Dashboard")
                        }
                    }
                }
            }
            .padding(8)
        }
        .frame(width: 320)
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func noteText(_ note: String) -> some View {
        Text(note)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
    }

    private func run(_ action: () -> Void) {
        isPresented = false
        action()
    }
    #endif
}
