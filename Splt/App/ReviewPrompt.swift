import Foundation
import Observation
import StoreKit
import SwiftUI

/// Decides when to ask for an App Store rating: after something went well, never on first use, and at
/// most once per version. iOS decides whether the prompt really shows, and shows it at most three times
/// a year, so asking here is only ever a request.
///
/// The good moments are a third expense you added yourself, or a settle up recorded once there is
/// at least one expense. Edits, imports and caught payments that were only marked Mine don't count.
@MainActor
@Observable
final class ReviewPrompt {
    static let shared = ReviewPrompt()

    enum Key {
        static let expensesAdded = "review.expensesAdded"
        static let settlesRecorded = "review.settlesRecorded"
        static let askedVersion = "review.askedVersion"
    }

    static let expensesBeforeAsking = 3

    /// True when a moment came and this version hasn't asked yet. The root view asks once no sheet is open.
    private(set) var isDue = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let version: String

    init(
        defaults: UserDefaults = .standard,
        version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    ) {
        self.defaults = defaults
        self.version = version
    }

    func expenseAdded() {
        defaults.set(defaults.integer(forKey: Key.expensesAdded) + 1, forKey: Key.expensesAdded)
        evaluate()
    }

    func settleRecorded() {
        defaults.set(defaults.integer(forKey: Key.settlesRecorded) + 1, forKey: Key.settlesRecorded)
        evaluate()
    }

    /// Call once the request went to iOS, so this version doesn't ask again.
    func didAsk() {
        isDue = false
        defaults.set(version, forKey: Key.askedVersion)
    }

    private func evaluate() {
        // UI tests and screenshot runs add expenses fast, and a rating alert would cover the screens they check
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-uitesting"), !arguments.contains("-sampledata") else { return }
        guard defaults.string(forKey: Key.askedVersion) != version else { return }
        let expenses = defaults.integer(forKey: Key.expensesAdded)
        let settles = defaults.integer(forKey: Key.settlesRecorded)
        if expenses >= Self.expensesBeforeAsking || (settles > 0 && expenses > 0) {
            isDue = true
        }
    }
}

extension View {
    /// Asks for a rating when `ReviewPrompt` says a good moment came, a moment after the last sheet
    /// closes, so the request never lands on top of a form or the welcome tour.
    func asksForReviewWhenDue(_ prompt: ReviewPrompt = .shared) -> some View {
        modifier(ReviewRequester(prompt: prompt))
    }
}

private struct ReviewRequester: ViewModifier {
    let prompt: ReviewPrompt

    @Environment(\.requestReview) private var requestReview
    @Environment(Router.self) private var router

    private var isClear: Bool { router.sheet == nil && !router.showsOnboarding && !router.hasUnsavedForm }

    func body(content: Content) -> some View {
        content
            .task(id: prompt.isDue && isClear) {
                guard prompt.isDue, isClear else { return }
                // let the sheet finish closing and the undo banner settle first
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, prompt.isDue, isClear else { return }
                prompt.didAsk()
                requestReview()
            }
    }
}
