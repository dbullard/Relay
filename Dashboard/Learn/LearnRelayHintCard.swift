//
//  LearnRelayHintCard.swift
//  Relay
//
//  A small card offering Learn Relay at the point of need: on a person's first dashboard,
//  and the first time they open Automation. It never blocks the canvas (ui-rules U24).
//

import SwiftUI

struct LearnRelayHintCard: View {
    struct Action {
        let title: String
        let perform: () -> Void
    }

    let systemImage: String
    let title: String
    let message: String
    let primary: Action
    var secondary: Action?
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button(primary.title, action: primary.perform)
                        .buttonStyle(.borderedProminent)
                    if let secondary {
                        Button(secondary.title, action: secondary.perform)
                    }
                }
                .controlSize(.regular)
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(.quaternary, in: Circle())
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Not now")
            .accessibilityLabel("Not now")
        }
        .padding(14)
        .frame(maxWidth: 360, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        // S6: elevation from a ring plus soft shadows rather than a solid border.
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
    }
}

/// Entrance and exit for the hint card: rises 12 pt and fades in, leaves with a shorter fade
/// (M15). Reduce Motion keeps only the fade (M13).
struct LearnRelayHintTransition {
    static func transition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 12)),
                removal: .opacity
            )
    }
}

/// Which hint card the dashboard is showing.
enum LearnRelayHint: Hashable {
    /// First dashboard: offers Learn Relay and the Setup Wizard.
    case welcome
    /// First visit to Automation: offers the Automation lesson.
    case automation
}

/// A lesson's Show Me, held until the Learn Relay sheet has finished closing.
struct PendingLearnShowMe: Equatable {
    let lessonID: String
    let showMe: LearnShowMe
}
