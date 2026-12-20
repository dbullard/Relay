//
//  ShowOnScreenMenu.swift
//  Relay
//
//  The tab menu's "Show on Screen" submenu: the other connected displays, a tick on the one
//  showing this tab, and Stop Showing. Changes the same choice as Settings › Screens.
//

#if os(macOS)
import SwiftUI

struct ShowOnScreenMenu: View {
    let tabID: UUID
    @ObservedObject var screens: ScreensController = .shared

    private var displays: [ScreenDisplayIdentity] {
        screens.connectedDisplays.filter { $0 != screens.mainWindowDisplay }
    }

    private func isShowing(on display: ScreenDisplayIdentity) -> Bool {
        screens.store.assignment(for: display)?.tabID == tabID
    }

    var body: some View {
        Menu {
            if displays.isEmpty {
                Text("No other displays")
            }
            ForEach(displays, id: \.uuid) { display in
                Button {
                    screens.assign(tabID: tabID, to: display)
                } label: {
                    if isShowing(on: display) {
                        Label(display.name, systemImage: "checkmark")
                    } else {
                        Text(display.name)
                    }
                }
            }
            let showing = displays.filter(isShowing(on:))
            if !showing.isEmpty {
                Divider()
                Button("Stop Showing") {
                    for display in showing { screens.assign(tabID: nil, to: display) }
                }
            }
        } label: {
            Label("Show on Screen", systemImage: "display.2")
        }
    }
}
#endif
