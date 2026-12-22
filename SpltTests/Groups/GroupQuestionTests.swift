import SpltCore
import SwiftUI
import Testing
@testable import Splt

@MainActor
@Suite("Group questions")
struct GroupQuestionTests {
    @Test func aQuestionShowsForOneRowAndClosingAnotherLeavesIt() {
        let lisbon = GroupID(), home = GroupID()
        var pending: GroupID? = lisbon
        let binding = Binding(get: { pending }, set: { pending = $0 })
        #expect(binding.isAsking(about: lisbon).wrappedValue)
        #expect(!binding.isAsking(about: home).wrappedValue)

        // another row going off screen, or closing late, doesn't take this question with it
        binding.isAsking(about: home).wrappedValue = false
        #expect(pending == lisbon)
        binding.isAsking(about: lisbon).wrappedValue = false
        #expect(pending == nil)
    }
}
