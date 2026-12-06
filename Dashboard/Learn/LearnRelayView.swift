//
//  LearnRelayView.swift
//  Relay
//
//  The Learn Relay window: chapters and lessons on the left, the selected lesson on the right
//  with a clip of the real app, a few steps, its shortcuts and a way to see it in place.
//  Opened from Help › Learn Relay, the command palette, the first-run card and Home.
//

import SwiftUI

struct LearnRelayView: View {
    @Bindable var progress: LearnRelayProgress
    /// The lesson to open on. Defaults to the first one not yet watched.
    let initialLessonID: String?
    let onShowMe: (LearnLesson, LearnShowMe) -> Void
    let onClose: () -> Void

    @State private var selectedLessonID: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        progress: LearnRelayProgress,
        initialLessonID: String? = nil,
        onShowMe: @escaping (LearnLesson, LearnShowMe) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.progress = progress
        self.initialLessonID = initialLessonID
        self.onShowMe = onShowMe
        self.onClose = onClose
        let start = initialLessonID.flatMap { LearnRelayCatalog.lesson(id: $0) }
            ?? progress.nextUnwatchedLesson
            ?? LearnRelayCatalog.allLessons[0]
        _selectedLessonID = State(initialValue: start.id)
    }

    private var lesson: LearnLesson {
        LearnRelayCatalog.lesson(id: selectedLessonID) ?? LearnRelayCatalog.allLessons[0]
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
#if os(macOS)
        .frame(width: 940, height: 640)
#else
        .frame(minWidth: 700, idealWidth: 860, maxWidth: .infinity,
               minHeight: 560, idealHeight: 680, maxHeight: .infinity)
        .presentationSizing(.fitted)
#endif
        .overlay(alignment: .topTrailing) { closeButton }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Learn Relay")
                    .font(.title3.weight(.semibold))
                let total = LearnRelayCatalog.allLessons.count
                Text("\(progress.watchedCount) of \(total) lessons watched")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                ProgressView(value: Double(progress.watchedCount), total: Double(total))
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .tint(Color.accentColor)
                    .accessibilityLabel("Lessons watched")
                    .accessibilityValue("\(progress.watchedCount) of \(total)")
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(LearnRelayCatalog.chapters) { chapter in
                        chapterSection(chapter)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.never)
        }
        .frame(width: 230)
        .background(.regularMaterial)
    }

    private func chapterSection(_ chapter: LearnChapter) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(chapter.title, systemImage: chapter.systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(chapter.lessons) { item in
                LearnLessonRow(
                    lesson: item,
                    number: (chapter.lessons.firstIndex(of: item) ?? 0) + 1,
                    isSelected: item.id == selectedLessonID,
                    isWatched: progress.isWatched(item.id)
                ) {
                    select(item.id)
                }
            }
        }
    }

    // MARK: - Detail

    private var detail: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    LessonClipPlayer(lesson: lesson) {
                        progress.markWatched(lesson.id)
                    }
                    lessonText
                }
                .padding(.horizontal, 28)
                .padding(.top, 48)
                .padding(.bottom, 20)
                .id(lesson.id)
                .transition(.opacity)
            }
            .scrollIndicators(.automatic)

            Divider()
            footer
        }
    }

    private var lessonText: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                if let chapter = LearnRelayCatalog.chapter(containing: lesson.id),
                   let index = chapter.lessons.firstIndex(of: lesson) {
                    Text("\(chapter.title) · \(index + 1) of \(chapter.lessons.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(lesson.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(lesson.summary)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lesson.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(0.08), in: Circle())
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        Text(step)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if LearnCopy.showsShortcuts, !lesson.shortcuts.isEmpty {
                shortcutList
            }
        }
    }

    private var shortcutList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Shortcuts")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(lesson.shortcuts, id: \.self) { shortcut in
                    HStack(spacing: 8) {
                        Text(shortcut.keys)
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                        Text(shortcut.action)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let showMe = lesson.showMe {
                Button {
                    progress.markWatched(lesson.id)
                    onShowMe(lesson, showMe)
                } label: {
                    Label(showMe.buttonTitle, systemImage: showMeIcon(showMe))
                }
                .controlSize(.large)
                .help(showMeHelp(showMe))
            }
            Spacer()
            Button("Previous") {
                if let previous = LearnRelayCatalog.lesson(before: lesson.id) { select(previous.id) }
            }
            .controlSize(.large)
            .disabled(LearnRelayCatalog.lesson(before: lesson.id) == nil)

            if let next = LearnRelayCatalog.lesson(after: lesson.id) {
                Button("Next") {
                    progress.markWatched(lesson.id)
                    select(next.id)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .help("Next: \(next.title)")
            } else {
                Button("Done") {
                    progress.markWatched(lesson.id)
                    onClose()
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(.quaternary, in: Circle())
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .padding(9)
        .help("Close Learn Relay")
        .accessibilityLabel("Close Learn Relay")
    }

    private func select(_ id: String) {
        guard id != selectedLessonID else { return }
        // M3/M5: a quick cross-fade between lessons; none with Reduce Motion.
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
            selectedLessonID = id
        }
    }

    private func showMeIcon(_ showMe: LearnShowMe) -> String {
        switch showMe {
        case .spotlight: return "scope"
        case .settings: return "gearshape"
        case .variables: return "x.squareroot"
        }
    }

    private func showMeHelp(_ showMe: LearnShowMe) -> String {
        switch showMe {
        case .spotlight: return "Close Learn Relay and point out this control"
        case .settings(let page): return "Close Learn Relay and open \(page.title)"
        case .variables: return "Close Learn Relay and open the Variables window"
        }
    }
}

// MARK: - Sidebar row

private struct LearnLessonRow: View {
    let lesson: LearnLesson
    let number: Int
    let isSelected: Bool
    let isWatched: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    if isWatched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                    } else {
                        Text("\(number)")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? Color.white : Color.secondary)
                            .frame(width: 17, height: 17)
                            .overlay(Circle().strokeBorder(isSelected ? Color.white.opacity(0.7) : Color.primary.opacity(0.25), lineWidth: 1))
                    }
                }
                .frame(width: 18)
                Text(lesson.title)
                    .font(.subheadline)
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(isHovered ? 0.08 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(lesson.title)
        .accessibilityValue(isWatched ? "Watched" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
