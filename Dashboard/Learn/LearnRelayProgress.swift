//
//  LearnRelayProgress.swift
//  Relay
//

import Foundation
import Observation

/// Which Learn Relay lessons this person has seen. Shown as checkmarks and a count in the
/// sidebar, so an unfinished set invites a return visit without nagging (ui-rules U25, U26).
@MainActor
@Observable
final class LearnRelayProgress {
    static let defaultsKey = "learn_relay_watched_lessons"

    private(set) var watchedLessonIDs: Set<String>
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        watchedLessonIDs = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    func isWatched(_ lessonID: String) -> Bool {
        watchedLessonIDs.contains(lessonID)
    }

    func markWatched(_ lessonID: String) {
        guard !watchedLessonIDs.contains(lessonID) else { return }
        watchedLessonIDs.insert(lessonID)
        defaults.set(watchedLessonIDs.sorted(), forKey: Self.defaultsKey)
    }

    /// Lessons in the catalog that have been seen (ignores ids of lessons since removed).
    var watchedCount: Int {
        LearnRelayCatalog.allLessons.filter { watchedLessonIDs.contains($0.id) }.count
    }

    /// The first lesson not yet seen, in catalog order: where "Continue" picks up.
    var nextUnwatchedLesson: LearnLesson? {
        LearnRelayCatalog.allLessons.first { !watchedLessonIDs.contains($0.id) }
    }
}
