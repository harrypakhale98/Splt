import Foundation
import SpltCore
import Testing
@testable import Splt

@MainActor
@Suite("Group import flow")
struct GroupImportViewModelTests {
    private let fileName = "Weekend Trip_2025-03-14_export.csv"

    private let csv = """
        Date,Description,Category,Cost,Currency,Me,Sam,Alex
        2025-03-14,Dinner,Dining out,30.00,USD,20.00,-10.00,-10.00
        2025-03-15,Taxi,Taxi,12.00,USD,-4.00,8.00,-4.00
        not a date,Broken,General,10.00,USD,5.00,-5.00,0.00
        2025-03-16,Alex paid Me,Payment,5.00,USD,-5.00,0.00,5.00
        ,Total balance,,,USD,11.00,-2.00,-9.00
        """

    private func isolatedHistory() -> GroupImportHistory {
        GroupImportHistory(defaults: UserDefaults(suiteName: "splt.tests.\(UUID().uuidString)")!)
    }

    private func makeModel(
        _ fixture: Fixture, history: GroupImportHistory? = nil,
        visibility: FriendVisibilityStore = FriendVisibilityStore(defaults: isolatedDefaults())
    ) -> GroupImportViewModel {
        GroupImportViewModel(
            services: fixture.services, history: history ?? isolatedHistory(), defaultCurrencyCode: "EUR",
            visibility: visibility
        )
    }

    private func groupCount(_ fixture: Fixture) throws -> Int {
        try fixture.services.groups.groups(includeArchived: true).count
    }

    // MARK: Preview

    @Test func previewShowsWhatIsInTheFile() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        #expect(model.step == .instructions)
        #expect(model.load(text: csv, fileName: fileName))

        #expect(model.step == .preview)
        #expect(model.groupName == "Weekend Trip")
        #expect(model.currencyCode == "USD")
        let preview = try #require(model.preview)
        #expect(preview.expenseCount == 2)
        #expect(preview.paymentCount == 1)
        #expect(preview.totals == [usdAmount(4200)])
        #expect(model.mappings.map(\.name) == ["Me", "Sam", "Alex"])
    }

    @Test func skippedRowsComeWithALineAndAReason() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        let warnings = try #require(model.preview?.warnings)
        #expect(warnings.count == 1)
        #expect(warnings.first?.line == 4)
        #expect(warnings.first?.message == "Unreadable date.")
    }

    @Test func peopleAreMatchedByNameAndOthersAreNew() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        #expect(model.choice(for: "Me") == .existing(fixture.me.id))
        #expect(model.choice(for: "Sam") == .existing(fixture.sam.id))
        #expect(model.choice(for: "Alex") == .newPerson)
        #expect(model.candidates.first?.id == fixture.me.id)
        #expect(model.mappingProblem == nil)
        #expect(model.canImport)
    }

    /// Three people called Alex: the one in the Friends list is meant, then the hidden one, then the blocked one,
    /// whichever comes first in the store.
    @Test func aNameSeveralPeopleHaveIsTheOneAddFriendWouldTake() throws {
        let fixture = try Fixture()
        for _ in 0..<3 { try fixture.services.people.add(Person(name: "Alex")) }
        let alexes = try fixture.services.people.allPeople().filter { $0.name == "Alex" }.map(\.id)
        for start in 0..<3 {
            let blocked = alexes[start], hidden = alexes[(start + 1) % 3], visible = alexes[(start + 2) % 3]
            let visibility = FriendVisibilityStore(defaults: isolatedDefaults())
            visibility.set(.blocked, for: blocked)
            visibility.set(.hidden, for: hidden)
            func match() -> MemberMapping.Choice {
                let model = makeModel(fixture, visibility: visibility)
                model.load(text: csv, fileName: fileName)
                return model.choice(for: "Alex")
            }
            #expect(match() == .existing(visible))
            visibility.set(.blocked, for: visible)
            #expect(match() == .existing(hidden))
        }
    }

    /// Extra spaces in a stored name don't make it someone else's, to the end of the import.
    @Test func aFriendStoredWithExtraSpacesIsMatched() throws {
        let fixture = try Fixture()
        let ken = Person(name: "Ken  Abe")
        try fixture.services.people.add(ken)
        let model = makeModel(fixture)
        model.load(text: csv.replacingOccurrences(of: ",Alex\n", with: ",Ken Abe\n"), fileName: fileName)
        #expect(model.choice(for: "Ken Abe") == .existing(ken.id))

        let people = try fixture.services.people.allPeople().count
        let id = try #require(model.performImport())
        #expect(try fixture.services.people.allPeople().count == people)
        #expect(try fixture.services.groups.group(id: id)?.memberIDs.contains(ken.id) == true)
    }

    /// Nor does a new person get a name that only the spaces tell apart from someone's in the group.
    @Test func aNewPersonsNameDiffersByMoreThanSpaces() throws {
        let fixture = try Fixture()
        let ken = Person(name: "Ken  Abe")
        try fixture.services.people.add(ken)
        let model = makeModel(fixture)
        model.load(text: csv.replacingOccurrences(of: ",Alex\n", with: ",Ken Abe\n"), fileName: fileName)
        model.setChoice(.newPerson, for: "Ken Abe")
        model.setChoice(.existing(ken.id), for: "Sam")
        #expect(model.resolvedNames(me: fixture.me)["Ken Abe"] == "Ken Abe (imported)")
    }

    @Test func theCommonCurrencyBecomesTheGroupCurrency() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: """
            Date,Description,Category,Cost,Currency,Me,Sam
            2025-03-14,Lunch,Dining out,10.00,EUR,5.00,-5.00
            2025-03-15,Coffee,Dining out,4.00,EUR,2.00,-2.00
            2025-03-16,Ramen,Dining out,1000,JPY,500,-500
            """, fileName: "Trip.csv")
        #expect(model.currencyCode == "EUR")
        #expect(model.preview?.totals.count == 2)
    }

    // MARK: Bad files

    @Test func badFilesChangeNothing() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        let groupsBefore = try groupCount(fixture)
        let peopleBefore = try fixture.services.people.allPeople().count

        #expect(!model.load(text: "", fileName: "empty.csv"))
        #expect(model.errorMessage != nil)
        #expect(!model.load(text: "just some words\nnot a table", fileName: "words.csv"))
        #expect(!model.load(text: "Date,Description,Category,Cost,Currency,Me,Sam", fileName: "header.csv"))
        #expect(!model.load(text: """
            Date,Description,Category,Cost,Currency,Me,Sam
            nope,Lunch,Dining out,10.00,EUR,5.00,-5.00
            """, fileName: "bad rows.csv"))

        #expect(model.step == .instructions)
        #expect(model.preview == nil)
        #expect(!model.canImport)
        #expect(model.performImport() == nil)
        #expect(try groupCount(fixture) == groupsBefore)
        #expect(try fixture.services.people.allPeople().count == peopleBefore)
    }

    @Test func aGoodFileClearsAnEarlierError() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: "nothing", fileName: "x.csv")
        #expect(model.errorMessage != nil)
        #expect(model.load(text: csv, fileName: fileName))
        #expect(model.errorMessage == nil)
    }

    @Test func filesAreReadFromDisk() throws {
        let fixture = try Fixture()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName)
        try ("\u{FEFF}" + csv.replacingOccurrences(of: "\n", with: "\r\n")).write(to: url, atomically: true, encoding: .utf8)

        let model = makeModel(fixture)
        #expect(model.loadFile(at: url))
        #expect(model.preview?.expenseCount == 2)
        #expect(model.groupName == "Weekend Trip")

        let missing = makeModel(fixture)
        #expect(!missing.loadFile(at: folder.appendingPathComponent("missing.csv")))
        #expect(missing.errorMessage != nil)
    }

    @Test func unreadableBytesAreRejected() {
        #expect(throws: ImportFile.Unreadable.self) { try ImportFile.text(from: Data([0x00, 0x01, 0x02])) }
        #expect((try? ImportFile.text(from: Data("caf\u{E9}".utf8))) == "caf\u{E9}")
    }

    // MARK: Importing

    @Test func aSecondTapOnImportMakesNoSecondGroup() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        let groupsBefore = try groupCount(fixture)
        #expect(model.performImport() != nil)
        #expect(model.performImport() == nil)
        #expect(try groupCount(fixture) == groupsBefore + 1)
    }

    @Test func importCreatesTheGroupWithEverythingInIt() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        let peopleBefore = try fixture.services.people.allPeople().count

        let id = try #require(model.performImport())
        let group = try #require(try fixture.services.groups.group(id: id))
        #expect(group.name == "Weekend Trip")
        #expect(group.currencyCode == "USD")
        #expect(group.memberIDs.count == 3)
        #expect(group.memberIDs.starts(with: [fixture.me.id, fixture.sam.id]))

        #expect(try fixture.services.expenses.expenses(in: id).count == 2)
        #expect(try fixture.services.payments.payments(in: id).count == 1)
        let balances = try fixture.services.groups.balances(for: id)
        #expect(balances.net(for: fixture.me.id) == [usdAmount(1100)])
        #expect(balances.net(for: fixture.sam.id) == [usdAmount(-200)])

        let people = try fixture.services.people.allPeople()
        #expect(people.count == peopleBefore + 1)
        let alex = try #require(people.first { $0.name == "Alex" })
        #expect(alex.isPlaceholder)
        #expect(balances.net(for: alex.id) == [usdAmount(-900)])

        let imported = try fixture.services.activity.entries(in: id, limit: 50).filter {
            if case .expensesImported = $0.event { return true }
            return false
        }
        #expect(imported.count == 1)
    }

    @Test func anImportedMemberCanBeMatchedToADifferentFriend() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        model.setChoice(.existing(fixture.priya.id), for: "Alex")
        let peopleBefore = try fixture.services.people.allPeople().count

        let id = try #require(model.performImport())
        let group = try #require(try fixture.services.groups.group(id: id))
        #expect(Set(group.memberIDs) == [fixture.me.id, fixture.sam.id, fixture.priya.id])
        #expect(try fixture.services.people.allPeople().count == peopleBefore)
        #expect(try fixture.services.groups.balances(for: id).net(for: fixture.priya.id) == [usdAmount(-900)])
    }

    @Test func aNewPersonNeverTakesOverAMatchedPersonsName() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        model.setChoice(.existing(fixture.sam.id), for: "Alex")
        model.setChoice(.newPerson, for: "Sam")
        #expect(model.resolvedNames(me: fixture.me)["Sam"] == "Sam (imported)")
        #expect(model.resolvedNames(me: fixture.me)["Alex"] == "Sam")

        let id = try #require(model.performImport())
        let balances = try fixture.services.groups.balances(for: id)
        #expect(balances.net(for: fixture.sam.id) == [usdAmount(-900)])
        let stranger = try #require(try fixture.services.people.allPeople().first { $0.name == "Sam (imported)" })
        #expect(balances.net(for: stranger.id) == [usdAmount(-200)])
    }

    @Test func matchingTwoMembersToOnePersonIsRefused() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        model.setChoice(.existing(fixture.sam.id), for: "Alex")
        model.setChoice(.existing(fixture.sam.id), for: "Sam")
        #expect(model.mappingProblem?.contains("Sam") == true)
        #expect(!model.canImport)
        let before = try groupCount(fixture)
        #expect(model.performImport() == nil)
        #expect(try groupCount(fixture) == before)
    }

    @Test func twoMatchedPeopleWithTheSameNameAreRefused() throws {
        let fixture = try Fixture()
        let twin = Person(name: "me")
        try fixture.services.people.add(twin)
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        model.setChoice(.existing(twin.id), for: "Alex")
        #expect(model.mappingProblem != nil)
        #expect(!model.canImport)
    }

    @Test func aBlankGroupNameCannotBeImported() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        model.groupName = "   "
        #expect(!model.canImport)
        model.groupName = "Trip"
        #expect(model.canImport)
    }

    @Test func importingWorksWithoutAnExistingProfile() throws {
        let services = try DataServices.inMemory()
        let model = GroupImportViewModel(services: services, history: isolatedHistory(), defaultCurrencyCode: "USD")
        model.load(text: csv, fileName: fileName)
        let id = try #require(model.performImport())
        let me = try #require(try services.people.me())
        #expect(try services.groups.group(id: id)?.memberIDs.first == me.id)
    }

    // MARK: Running twice

    @Test func theSameFileIsNotImportedTwice() throws {
        let fixture = try Fixture()
        let history = isolatedHistory()
        let first = makeModel(fixture, history: history)
        first.load(text: csv, fileName: fileName)
        let id = try #require(first.performImport())
        let groupsAfterFirst = try groupCount(fixture)
        let expensesAfterFirst = try fixture.services.expenses.expenses(in: id).count

        let second = makeModel(fixture, history: history)
        #expect(second.load(text: csv.replacingOccurrences(of: "\n", with: "\r\n"), fileName: "again.csv"))
        #expect(second.existingGroupID == id)
        #expect(!second.canImport)
        #expect(second.performImport() == nil)
        #expect(try groupCount(fixture) == groupsAfterFirst)
        #expect(try fixture.services.expenses.expenses(in: id).count == expensesAfterFirst)
    }

    @Test func aDeletedImportCanBeImportedAgain() throws {
        let fixture = try Fixture()
        let history = isolatedHistory()
        let first = makeModel(fixture, history: history)
        first.load(text: csv, fileName: fileName)
        let id = try #require(first.performImport())
        try fixture.services.groups.delete(id: id)

        let second = makeModel(fixture, history: history)
        second.load(text: csv, fileName: fileName)
        #expect(second.existingGroupID == nil)
        #expect(second.canImport)
    }

    @Test func aChangedFileIsANewImport() throws {
        let fixture = try Fixture()
        let history = isolatedHistory()
        let first = makeModel(fixture, history: history)
        first.load(text: csv, fileName: fileName)
        _ = first.performImport()

        let second = makeModel(fixture, history: history)
        second.load(text: csv + "\n2025-03-20,Lunch,Dining out,10.00,USD,5.00,-5.00,0.00", fileName: fileName)
        #expect(second.existingGroupID == nil)
        #expect(second.canImport)
    }

    @Test func goingBackKeepsNothing() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        model.load(text: csv, fileName: fileName)
        model.chooseAnotherFile()
        #expect(model.step == .instructions)
        #expect(model.preview == nil)
        #expect(!model.canImport)
    }

    @Test func twoMembersWithTheSameNameBecomeTwoPeople() throws {
        let fixture = try Fixture()
        let model = makeModel(fixture)
        let text = """
            Date,Description,Category,Cost,Currency,Me,Sam,Sam
            2025-03-01,Dinner,Dining,30.00,USD,20.00,-20.00,
            2025-03-02,Taxi,Taxi,30.00,USD,10.00,,-10.00
            """
        #expect(model.load(text: text, fileName: fileName))
        #expect(model.mappings.map(\.name) == ["Me", "Sam", "Sam (2)"])
        #expect(model.choice(for: "Sam") == .existing(fixture.sam.id))
        #expect(model.choice(for: "Sam (2)") == .newPerson)

        let id = try #require(model.performImport())
        let group = try #require(try fixture.services.groups.group(id: id))
        #expect(group.memberIDs.count == 3)
        #expect(Set(group.memberIDs).count == 3)
        let balances = try fixture.services.groups.balances(for: id)
        #expect(balances.net(for: fixture.sam.id) == [usdAmount(-2000)])
        let second = try #require(try fixture.services.people.allPeople().first { $0.name == "Sam (2)" })
        #expect(balances.net(for: second.id) == [usdAmount(-1000)])
    }

    // MARK: Before you have a name

    /// A phone nobody has used yet: no profile, and no name.
    private func freshModel() throws -> (GroupImportViewModel, DataServices, AccountProfile) {
        let services = try DataServices.inMemory()
        let profile = AccountProfile(defaults: isolatedDefaults(), deviceName: "iPhone")
        let model = GroupImportViewModel(
            services: services, history: isolatedHistory(), defaultCurrencyCode: "EUR", profile: profile
        )
        return (model, services, profile)
    }

    @Test func withoutANameYouCanStillBeMatched() throws {
        let (model, services, profile) = try freshModel()
        #expect(model.load(text: csv, fileName: fileName))
        #expect(model.addsYouAsExtra)
        let you = try #require(model.candidates.first)
        #expect(you.isMe)
        #expect(model.label(for: you) == "You")
        model.setChoice(.existing(you.id), for: "Alex")
        #expect(!model.addsYouAsExtra)

        #expect(model.performImport() != nil)
        let group = try #require(try services.groups.groups(includeArchived: true).first)
        // you are Alex, not a fourth person
        #expect(group.memberIDs.count == 3)
        let me = try #require(try services.people.me())
        #expect(group.memberIDs.contains(me.id))
        #expect(try services.people.friends().map(\.name).sorted() == ["Me", "Sam"])
        // the file knows your name, so nobody is asked for it later
        #expect(me.name == "Alex")
        #expect(profile.effectiveName == "Alex")
        // Alex paid nothing and owes 9.00 after paying 5.00 back
        let balances = try services.groups.balances(for: group.id)
        #expect(balances.net(for: me.id) == [usdAmount(-900)])
    }

    @Test func aNameYouChoseIsNotReplacedByTheFile() throws {
        let (_, services, profile) = try freshModel()
        profile.displayName = "Jamie"
        profile.save()
        let model = GroupImportViewModel(
            services: services, history: isolatedHistory(), defaultCurrencyCode: "EUR", profile: profile
        )
        model.load(text: csv, fileName: fileName)
        let you = try #require(model.candidates.first)
        #expect(model.label(for: you) == "Jamie (You)")
        model.setChoice(.existing(you.id), for: "Alex")
        #expect(model.performImport() != nil)
        #expect(try services.people.me()?.name == "Jamie")
        #expect(try services.people.friends().count == 2)
    }

    @Test func matchingTwoNamesToYouSaysSo() throws {
        let (model, _, _) = try freshModel()
        model.load(text: csv, fileName: fileName)
        let you = try #require(model.candidates.first)
        model.setChoice(.existing(you.id), for: "Alex")
        model.setChoice(.existing(you.id), for: "Sam")
        #expect(model.mappingProblem == "You're matched to both Sam and Alex. Match each person once.")
        #expect(!model.canImport)
    }
}

@Suite("Import files")
struct ImportFileTests {
    @Test func groupNamesComeFromTheFileName() {
        #expect(ImportFile.groupName(fromFileName: "Weekend Trip_2025-03-14_export.csv") == "Weekend Trip")
        #expect(ImportFile.groupName(fromFileName: "Flat_4B_2025-03-14_export.csv") == "Flat 4B")
        #expect(ImportFile.groupName(fromFileName: "Lisbon.csv") == "Lisbon")
        #expect(ImportFile.groupName(fromFileName: "_export.csv") == "Imported Group")
        #expect(ImportFile.groupName(fromFileName: "") == "Imported Group")
    }

    @Test func fingerprintsIgnoreLineEndingsAndTheByteOrderMark() {
        let text = "a,b\n1,2\n"
        #expect(ImportFile.fingerprint(text) == ImportFile.fingerprint("\u{FEFF}a,b\r\n1,2\r\n"))
        #expect(ImportFile.fingerprint(text) != ImportFile.fingerprint("a,b\n1,3\n"))
    }

    @Test func renamingChangesOnlyTheMemberColumns() throws {
        let text = "Date,Description,Category,Cost,Currency,Ana,Ben\n2025-03-14,\"Sam, Ana\",General,10.00,USD,5.00,-5.00\n"
        let renamed = try #require(ImportFile.renamingMembers(in: text, to: ["Ana": "Anastasia", "Ben": "Ben"]))
        let rows = CSVText.rows(renamed)
        #expect(rows[0] == ["Date", "Description", "Category", "Cost", "Currency", "Anastasia", "Ben"])
        #expect(rows[1][1] == "Sam, Ana")
        #expect(ImportFile.renamingMembers(in: "no header here", to: [:]) == nil)
    }

    @Test func renamingKeepsTwoColumnsWithTheSameNameApart() throws {
        let text = "Date,Description,Category,Cost,Currency,Sam,Sam\n2025-03-14,Cab,General,10.00,USD,5.00,-5.00\n"
        let renamed = try #require(ImportFile.renamingMembers(in: text, to: ["Sam": "Sam", "Sam (2)": "Sam B"]))
        #expect(CSVText.rows(renamed)[0] == ["Date", "Description", "Category", "Cost", "Currency", "Sam", "Sam B"])
    }

    @Test func renamingFindsTheMembersOfAHeaderInAnotherLanguage() throws {
        let text = "Fecha,Descripción,Categoría,Coste,Moneda,Ana,Ben\n2025-03-14,Cena,General,10.00,USD,5.00,-5.00\n"
        let renamed = try #require(ImportFile.renamingMembers(in: text, to: ["Ana": "Anastasia"]))
        #expect(CSVText.rows(renamed)[0] == ["Fecha", "Descripción", "Categoría", "Coste", "Moneda", "Anastasia", "Ben"])
    }

    @Test func historyRemembersFiles() {
        let history = GroupImportHistory(defaults: UserDefaults(suiteName: "splt.tests.\(UUID().uuidString)")!)
        let id = GroupID()
        #expect(history.groupID(forFingerprint: "abc") == nil)
        history.record(fingerprint: "abc", groupID: id)
        #expect(history.groupID(forFingerprint: "abc") == id)
    }
}
