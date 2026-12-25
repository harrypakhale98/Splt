import Foundation
import Observation
import SpltCore
import SwiftData

@MainActor
@Observable
final class RecurringExpensesModel {
    let groupID: GroupID
    @ObservationIgnored let services: DataServices
    @ObservationIgnored private var observer: ContainerChangeObserver?

    private(set) var group: SplitGroup?
    private(set) var templates: [RecurringExpense] = []
    private(set) var people: [PersonID: Person] = [:]
    private(set) var me: Person?
    private(set) var actionError: String?

    init(groupID: GroupID, services: DataServices) {
        self.groupID = groupID
        self.services = services
        observer = ContainerChangeObserver(
            container: services.container, watching: [RecurringExpenseRecord.self, GroupRecord.self, PersonRecord.self]
        ) { [weak self] in self?.reload() }
        reload()
    }

    func reload() {
        do {
            group = try services.groups.group(id: groupID)
            templates = try services.recurring.templates(in: groupID)
            me = try services.people.me()
            let ids = Set(templates.flatMap { $0.payers.keys }).sorted()
            people = Dictionary(try services.people.people(ids: ids).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        } catch {
            templates = []
        }
    }

    /// The next date the template will make an expense, or nil once its schedule has ended.
    func nextDate(for template: RecurringExpense) -> Date? {
        guard let last = template.lastCreatedOccurrence else { return template.rule.occurrence(at: 0) }
        return template.rule.nextOccurrence(after: last)
    }

    func payerSummary(for template: RecurringExpense) -> String {
        ExpenseSummary.payerText(template.payers, currentPerson: me?.id, names: people.mapValues(\.name))
    }

    func setActive(_ active: Bool, for template: RecurringExpense) {
        perform {
            // the template as it is now, not as the list last read it, so only the switch changes
            let current = try template.groupID.flatMap { try services.recurring.templates(in: $0).first { $0.id == template.id } }
            var updated = current ?? template
            updated.isActive = active
            try services.recurring.update(updated)
        }
    }

    /// Returns false, with an error to show, when it couldn't be deleted.
    @discardableResult
    func delete(_ template: RecurringExpense) -> Bool {
        perform { try services.recurring.delete(id: template.id) }
    }

    func dismissError() { actionError = nil }

    @discardableResult
    private func perform(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            reload()
            return true
        } catch {
            actionError = String(localized: "Something went wrong. Try again.")
            return false
        }
    }
}
