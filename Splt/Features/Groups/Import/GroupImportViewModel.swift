import Foundation
import Observation
import SpltCore

/// Who a member of the imported file becomes in Splt.
struct MemberMapping: Identifiable, Equatable, Sendable {
    enum Choice: Hashable, Sendable {
        case newPerson
        case existing(PersonID)
    }

    var name: String
    var choice: Choice

    var id: String { name }
}

/// What the file holds, for the preview step.
struct GroupImportPreview: Equatable, Sendable {
    var expenseCount: Int
    var paymentCount: Int
    /// What was spent, one amount per currency.
    var totals: [Money]
    /// Rows that cannot be imported, with the reason.
    var warnings: [ImportWarning]
}

/// The steps of importing a CSV export: read the file, preview it, match people, import.
/// Nothing is written until `performImport()`, and a failed import removes what it started.
@MainActor
@Observable
final class GroupImportViewModel {
    enum Step {
        case instructions
        case preview
    }

    private(set) var step: Step = .instructions
    var groupName = ""
    var currencyCode: String
    var errorMessage: String?
    private(set) var mappings: [MemberMapping] = []
    private(set) var preview: GroupImportPreview?
    /// Set when this exact file was imported before and that group still exists.
    private(set) var existingGroupID: GroupID?
    private(set) var isImporting = false
    /// You first, then everyone else by name. You are always here to be matched, also before you have a
    /// profile: then a stand-in takes your place, and importing makes the profile.
    private(set) var candidates: [Person] = []

    @ObservationIgnored private let groups: any GroupRepository
    @ObservationIgnored private let people: any PersonRepository
    @ObservationIgnored private let history: GroupImportHistory
    @ObservationIgnored private let profile: AccountProfile
    @ObservationIgnored private let visibility: FriendVisibilityStore
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var fingerprint = ""
    /// What the file filled in, to tell a match, name or currency changed since.
    @ObservationIgnored private var filled: (name: String, currencyCode: String, mappings: [MemberMapping])?

    init(
        services: DataServices, history: GroupImportHistory = GroupImportHistory(), defaultCurrencyCode: String,
        profile: AccountProfile = .shared, visibility: FriendVisibilityStore = FriendVisibilityStore()
    ) {
        groups = services.groups
        people = services.people
        self.history = history
        self.profile = profile
        self.visibility = visibility
        currencyCode = defaultCurrencyCode
    }

    // MARK: Reading the file

    /// Reads the file at `url` and moves to the preview. Returns false and sets `errorMessage` when it cannot.
    @discardableResult
    func loadFile(at url: URL) -> Bool {
        do {
            return load(text: try ImportFile.read(url), fileName: url.lastPathComponent)
        } catch {
            errorMessage = String(localized: "Splt couldn't open that file. Choose the CSV export of a group.")
            return false
        }
    }

    @discardableResult
    func load(text raw: String, fileName: String) -> Bool {
        let cleaned = ImportFile.normalized(raw)
        do {
            let parsed = try GroupCSVImporter.parse(cleaned, groupID: GroupID())
            guard !parsed.expenses.isEmpty || !parsed.payments.isEmpty else {
                errorMessage = String(localized: "The file has no expenses or payments that Splt can import.")
                return false
            }
            candidates = sortedCandidates()
            text = cleaned
            fingerprint = ImportFile.fingerprint(cleaned)
            groupName = ImportFile.groupName(fromFileName: fileName)
            currencyCode = Self.commonCurrency(in: parsed) ?? currencyCode
            mappings = parsed.memberNames.map { MemberMapping(name: $0, choice: autoChoice(for: $0)) }
            preview = GroupImportPreview(
                expenseCount: parsed.expenses.count,
                paymentCount: parsed.payments.count,
                totals: MoneyTotals.sum(parsed.expenses.map(\.total)),
                warnings: parsed.warnings
            )
            existingGroupID = history.groupID(forFingerprint: fingerprint).flatMap { id in
                (try? groups.group(id: id)) == nil ? nil : id
            }
            filled = (groupName, currencyCode, mappings)
            errorMessage = nil
            step = .preview
            return true
        } catch {
            errorMessage = GroupErrorMessage.text(for: error)
            return false
        }
    }

    /// Whether closing the import would lose something: a match, the name or the currency changed since the file
    /// was read. A file on its own is quick to choose again. Nothing once it is imported.
    var hasUnsavedWork: Bool {
        guard step == .preview, existingGroupID == nil, let filled else { return false }
        return groupName != filled.name || currencyCode != filled.currencyCode || mappings != filled.mappings
    }

    /// Goes back to choosing a file. Nothing has been written yet.
    func chooseAnotherFile() {
        step = .instructions
        preview = nil
        existingGroupID = nil
        mappings = []
    }

    private static func commonCurrency(in parsed: GroupCSVImport) -> String? {
        let codes = parsed.expenses.map(\.total.currencyCode) + parsed.payments.map(\.amount.currencyCode)
        let counts = Dictionary(codes.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { lhs, rhs in
            lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key
        }?.key
    }

    // MARK: Matching people

    private func sortedCandidates() -> [Person] {
        let everyone = (try? people.allPeople()) ?? []
        let me = everyone.filter(\.isMe)
        let standIn = Person(name: profile.hasChosenName ? profile.effectiveName : String(localized: "You"), kind: .me)
        return (me.isEmpty ? [standIn] : me) + everyone.filter { !$0.isMe }
    }

    /// Someone in the picker: you as "Sam (You)", or only "You" while you have no name.
    func label(for person: Person) -> String {
        guard person.isMe, person.name != String(localized: "You") else { return person.name }
        return String(localized: "\(person.name) (You)")
    }

    /// The name in the file that is you, once one is matched.
    private var myNameInFile: String? {
        mappings.first { mapping in
            if case .existing(let id) = mapping.choice { person(id)?.isMe == true } else { false }
        }?.name
    }

    /// True while nobody in the file is matched to you, so you would join the group as one more person.
    var addsYouAsExtra: Bool { myNameInFile == nil }

    /// Whoever has the name: you, or of several people the one Add Friend would take.
    private func autoChoice(for name: String) -> MemberMapping.Choice {
        let matches = candidates.filter { FriendMatcher.isWholeName(name, of: $0) }
        let match = matches.first(where: \.isMe) ?? visibility.preferred(among: matches)
        return match.map { .existing($0.id) } ?? .newPerson
    }

    func setChoice(_ choice: MemberMapping.Choice, for name: String) {
        guard let index = mappings.firstIndex(where: { $0.name == name }) else { return }
        mappings[index].choice = choice
    }

    func choice(for name: String) -> MemberMapping.Choice {
        mappings.first { $0.name == name }?.choice ?? .newPerson
    }

    func person(_ id: PersonID) -> Person? {
        candidates.first { $0.id == id }
    }

    /// Why the current matches cannot be imported, or nil when they are fine.
    var mappingProblem: String? {
        var seen: [PersonID: String] = [:]
        for mapping in mappings {
            guard case .existing(let id) = mapping.choice else { continue }
            if let other = seen[id], let person = person(id) {
                if person.isMe {
                    return String(localized: "You're matched to both \(other) and \(mapping.name). Match each person once.")
                }
                let name = person.name
                return String(localized: "\(name) is matched to both \(other) and \(mapping.name). Match each person once.")
            }
            seen[id] = mapping.name
        }
        var members = candidates.filter(\.isMe)
        for mapping in mappings {
            if case .existing(let id) = mapping.choice, let person = person(id), !person.isMe { members.append(person) }
        }
        for (index, person) in members.enumerated() {
            if let twin = members[..<index].first(where: { FriendMatcher.isWholeName(person.name, of: $0) }) {
                let name = twin.name
                return String(localized: "Two people in the group are named \(name). Rename one of them first.")
            }
        }
        return nil
    }

    var canImport: Bool {
        preview != nil && existingGroupID == nil && mappingProblem == nil && !isImporting
            && !groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Importing

    /// Creates the group and imports into it, then returns the group. On any failure the group is
    /// removed again and nothing is left behind.
    func performImport() -> GroupID? {
        guard canImport else { return nil }
        isImporting = true
        defer { isImporting = false }

        var created: GroupID?
        do {
            let me = try people.me() ?? people.ensureMe(name: candidates.first(where: \.isMe)?.name ?? String(localized: "You"))
            var memberIDs = [me.id]
            for mapping in mappings {
                // you are first already, also when the stand-in was matched
                if case .existing(let id) = mapping.choice, person(id)?.isMe != true, !memberIDs.contains(id) {
                    memberIDs.append(id)
                }
            }
            guard let renamed = ImportFile.renamingMembers(in: text, to: resolvedNames(me: me)) else {
                throw DataError.unreadableCSV("The header couldn't be read.")
            }
            let name = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
            let group = SplitGroup(
                name: name,
                symbol: GroupSymbolSuggester.symbol(for: name) ?? GroupTemplate.standard.defaultSymbol,
                currencyCode: currencyCode,
                memberIDs: memberIDs
            )
            try groups.create(group)
            created = group.id
            let summary = try groups.importGroupCSV(renamed, into: group.id)
            guard summary.expensesAdded + summary.paymentsAdded > 0 else {
                throw DataError.unreadableCSV("Nothing in the file could be imported.")
            }
            history.record(fingerprint: fingerprint, groupID: group.id)
            existingGroupID = group.id
            // without a name of your own yet, the one the file knows you by beats "You". One you chose stays.
            if let myNameInFile, me.name == String(localized: "You") {
                try? profile.takeInvitedName(myNameInFile, people: people)
            }
            return group.id
        } catch {
            if let created { try? groups.delete(id: created) }
            errorMessage = GroupErrorMessage.text(for: error)
            return nil
        }
    }

    /// The name each member of the file gets in the file handed to the importer. Matched people keep
    /// their own names. New people keep the name from the file unless it would be taken for someone in the group.
    func resolvedNames(me: Person) -> [String: String] {
        var used: Set<String> = [Self.key(me.name)]
        var result: [String: String] = [:]
        for mapping in mappings {
            if case .existing(let id) = mapping.choice, let person = person(id) {
                let name = person.isMe ? me.name : person.name
                result[mapping.name] = name
                used.insert(Self.key(name))
            }
        }
        for mapping in mappings where mapping.choice == .newPerson {
            var candidate = mapping.name
            var attempt = 1
            while used.contains(Self.key(candidate)) {
                attempt += 1
                candidate = attempt == 2 ? "\(mapping.name) (imported)" : "\(mapping.name) (imported \(attempt - 1))"
            }
            used.insert(Self.key(candidate))
            result[mapping.name] = candidate
        }
        return result
    }

    /// Names with the same key are read as one person's, as `FriendMatcher.isWholeName` compares them.
    private static func key(_ name: String) -> String {
        name.tidied.matchKey
    }
}
