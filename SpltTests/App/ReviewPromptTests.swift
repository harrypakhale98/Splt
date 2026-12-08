import Foundation
import Testing
@testable import Splt

@MainActor
@Suite("Review prompt")
struct UIReviewPromptTests {
    private func freshDefaults() -> UserDefaults {
        let name = "review-prompt-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func waitsForTheThirdExpense() {
        let prompt = ReviewPrompt(defaults: freshDefaults(), version: "1.2.1")
        prompt.expenseAdded()
        prompt.expenseAdded()
        #expect(!prompt.isDue)
        prompt.expenseAdded()
        #expect(prompt.isDue)
    }

    @Test func aSettleUpAfterAnExpenseIsAGoodMoment() {
        let prompt = ReviewPrompt(defaults: freshDefaults(), version: "1.2.1")
        prompt.settleRecorded()
        #expect(!prompt.isDue)
        prompt.expenseAdded()
        #expect(prompt.isDue)
    }

    @Test func asksOncePerVersion() {
        let defaults = freshDefaults()
        let first = ReviewPrompt(defaults: defaults, version: "1.2.1")
        for _ in 0..<3 { first.expenseAdded() }
        first.didAsk()
        #expect(!first.isDue)
        first.expenseAdded()
        #expect(!first.isDue)

        let next = ReviewPrompt(defaults: defaults, version: "1.3")
        next.expenseAdded()
        #expect(next.isDue)
    }

    @Test func sharedTextEndsWithTheAppStoreLink() {
        let signed = AppStoreLink.signed("Dinner\n$30.00")
        #expect(signed.hasPrefix("Dinner\n$30.00\n\n"))
        #expect(signed.hasSuffix(AppStoreLink.url.absoluteString))
        #expect(AppStoreLink.signed("").isEmpty)
    }
}
