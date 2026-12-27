import Foundation
import SpltCore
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
        #expect(table.category(for: ["Gas for the road trip"]) == .fuel)
        #expect(table.category(for: ["Coffee"]) == .drinks)
    }

    @Test func aStoreThatSellsEverythingOnlyTipsTheBalance() {
        #expect(table.category(for: ["IKEA furniture"]) == .home)
        #expect(table.category(for: ["Market lunch"]) == .food)
        #expect(table.category(for: ["Subway sandwich"]) == .food)
        // alone, the model decides
        #expect(table.category(for: ["Target run"]) == nil)
        #expect(table.category(for: ["Costco run"]) == .groceries)
    }

    @Test func anApostropheInAShopsNameChangesNothing() {
        for name in ["McDonald's", "McDonald’s", "MCDONALD'S", "McDonalds", "Wendy's", "Domino's", "Nando's"] {
            #expect(table.category(for: [name]) == .food, "\(name)")
        }
        #expect(table.category(for: ["Trader Joe's"]) == .groceries)
        #expect(table.category(for: ["Sainsbury's"]) == .groceries)
        #expect(table.category(for: ["Sam's dinner"]) == .food)
    }

    @Test func uberEatsIsFoodAndUberIsARide() {
        #expect(table.category(for: ["Uber Eats"]) == .food)
        #expect(table.category(for: ["UberEats"]) == .food)
        #expect(table.category(for: ["Uber"]) == .transport)
        #expect(table.category(for: ["Uber to the airport hotel"]) != .food)
    }

    // MARK: One list for the detector, search and import

    /// Search, import and what Splt files by itself disagreed on these words, so asking for one missed the other.
    @Test func everyPlaceGivesAWordTheSameCategory() {
        for (word, category) in [
            ("Petrol", .fuel), ("Fuel", .fuel), ("Furniture", .home), ("Household", .home), ("Cleaning", .home),
            ("Maintenance", .home), ("Subscription", .subscriptions), ("Train", .transport), ("Coffee", .drinks),
            ("Pets", .pets), ("Pet food", .pets), ("Dog food", .pets), ("Cat food", .pets), ("School", .education),
            ("Education", .education)
        ] as [(String, ExpenseCategory)] {
            #expect(table.category(for: [word]).map { ExpenseCategory($0) } == category, "\(word)")
            #expect(ImportCategoryMap.category(for: word) == category, "\(word)")
        }
        // "bill" is also a friend's name, and the others go with anything: "Dinner at home", "Tickets to Rome"
        let leftToTheModel: Set<String> = ["bill", "home", "ticket", "tickets"]
        for (word, category) in SearchVocabulary.categoryWords {
            let found = table.category(for: [word]).map { ExpenseCategory($0) }
            #expect(found == (leftToTheModel.contains(word) ? nil : category), "\(word)")
        }
    }

    @Test func aCategoryOfItsOwnIsFound() {
        for (title, category) in [
            ("Diesel for the van", .fuel), ("Gas station", .fuel), ("Plumber", .home), ("House cleaning", .home),
            ("Netflix subscription", .subscriptions), ("Gym subscription", .subscriptions), ("Vet for Luna", .pets),
            ("Dog food", .pets), ("School fees", .education), ("Train tickets", .transport), ("Concert tickets", .entertainment),
            // and what sounds like one of them is not
            ("Dinner at home", .food), ("Hot dogs", .food), ("Flight tickets", .travel), ("Gas bill", .utilities),
            ("Netflix", .entertainment)
        ] as [(String, ExpenseCategoryHint)] {
            #expect(table.category(for: [title]) == category, "\(title)")
        }
    }

    @Test func aPetrolExpenseSpltFiledIsFoundByAskingForFuel() throws {
        let now = Date(timeIntervalSince1970: 1_781_000_000), me = PersonID()
        let hint = try #require(KeywordCategorySuggester().suggestNow(title: "Petrol", merchant: nil))
        let expense = Expense(
            title: "Petrol", total: Money(minorUnits: 4000, currencyCode: "GBP"), date: now, category: ExpenseCategory(hint.category),
            paidBy: me, split: .equal(participants: [me])
        )
        let filter = NaturalSearchParser(people: [], now: now).parse("fuel this month")
        #expect(filter.matches(expense, groupName: nil, names: [:]))
    }
}
