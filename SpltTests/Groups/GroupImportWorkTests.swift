import Foundation
import SpltCore
import Testing
@testable import Splt

/// When closing Import would lose something, so it asks first.
@MainActor
@Suite("Group import work")
struct GroupImportWorkTests {
    private let csv = """
        Date,Description,Category,Cost,Currency,Me,Sam,Alex
        2025-03-14,Dinner,Dining out,30.00,USD,20.00,-10.00,-10.00
        """

    private func loadedModel(_ fixture: Fixture) -> GroupImportViewModel {
        let history = GroupImportHistory(defaults: UserDefaults(suiteName: "splt.tests.\(UUID().uuidString)")!)
        let model = GroupImportViewModel(services: fixture.services, history: history, defaultCurrencyCode: "EUR")
        #expect(!model.hasUnsavedWork)
        #expect(model.load(text: csv, fileName: "Weekend Trip_2025-03-14_export.csv"))
        return model
    }

    @Test func aFileJustReadHoldsNothing() throws {
        let fixture = try Fixture()
        #expect(!loadedModel(fixture).hasUnsavedWork)
    }

    @Test func aChangedMatchIsHeldUntilItIsPutBack() throws {
        let fixture = try Fixture()
        let model = loadedModel(fixture)
        model.setChoice(.existing(fixture.priya.id), for: "Alex")
        #expect(model.hasUnsavedWork)
        model.setChoice(.newPerson, for: "Alex")
        #expect(!model.hasUnsavedWork)
    }

    @Test func aChangedNameOrCurrencyIsHeld() throws {
        let fixture = try Fixture()
        let renamed = loadedModel(fixture)
        renamed.groupName = "Porto"
        #expect(renamed.hasUnsavedWork)

        let converted = loadedModel(fixture)
        converted.currencyCode = "GBP"
        #expect(converted.hasUnsavedWork)
    }

    @Test func nothingIsHeldOnceImportedOrStartedOver() throws {
        let fixture = try Fixture()
        let imported = loadedModel(fixture)
        imported.setChoice(.existing(fixture.priya.id), for: "Alex")
        #expect(imported.performImport() != nil)
        #expect(!imported.hasUnsavedWork)

        let startedOver = loadedModel(fixture)
        startedOver.groupName = "Porto"
        startedOver.chooseAnotherFile()
        #expect(!startedOver.hasUnsavedWork)
    }
}
