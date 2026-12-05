import Testing
@testable import Splt

@Suite("Category keywords accuracy")
struct KeywordCategoryAccuracyTests {
    private let table = KeywordCategoryTable.standard

    @Test func aTwoWordPhraseOutranksItsWords() {
        #expect(table.category(for: ["Gas bill"]) == .utilities)
        #expect(table.category(for: ["Water park tickets"]) == .entertainment)
        #expect(table.category(for: ["Bottled water"]) == .groceries)
        #expect(table.category(for: ["Cleaning supplies"]) == .groceries)
        #expect(table.category(for: ["Coffee beans"]) == .groceries)
        // the words alone still mean what they did
        #expect(table.category(for: ["Gas for the road trip"]) == .transport)
        #expect(table.category(for: ["Coffee"]) == .drinks)
    }

    @Test func aStoreThatSellsEverythingOnlyTipsTheBalance() {
        #expect(table.category(for: ["IKEA furniture"]) == .shopping)
        #expect(table.category(for: ["Market lunch"]) == .food)
        #expect(table.category(for: ["Subway sandwich"]) == .food)
        // alone, the model decides
        #expect(table.category(for: ["Target run"]) == nil)
        #expect(table.category(for: ["Costco run"]) == .groceries)
    }
}
