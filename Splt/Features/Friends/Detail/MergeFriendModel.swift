import Foundation
import Observation
import SpltCore

/// Chooses who a placeholder really is and merges the two.
@MainActor
@Observable
final class MergeFriendModel {
    let placeholder: Person
    /// What is typed in the search field. It only narrows what the two lists show.
    var query = ""
    private var allSuggestions: [Person] = []
    private var allOthers: [Person] = []
    private(set) var didMerge: Person?
    var errorMessage: String?

    @ObservationIgnored private let merger: any PlaceholderMerging

    init(
        placeholder: Person, services: DataServices, merger: any PlaceholderMerging,
        visibility: FriendVisibilityStore = FriendVisibilityStore()
    ) {
        self.placeholder = placeholder
        self.merger = merger
        let blocked = visibility.ids(in: .blocked)
        let everyone = ((try? services.people.friends()) ?? [])
            .filter { $0.id != placeholder.id && !blocked.contains($0.id) }
        allSuggestions = DuplicateFinder.candidates(for: placeholder, among: everyone)
        let suggested = Set(allSuggestions.map(\.id))
        allOthers = everyone.filter { !suggested.contains($0.id) }
    }

    var suggestions: [Person] { FriendSections.search(allSuggestions, for: query) }
    var others: [Person] { FriendSections.search(allOthers, for: query) }
    /// True when there is nobody to merge with at all, whatever is typed.
    var hasNobody: Bool { allSuggestions.isEmpty && allOthers.isEmpty }

    func merge(into target: Person) {
        do {
            try merger.merge(placeholder.id, into: target.id)
            didMerge = target
            errorMessage = nil
        } catch let error as MergeError {
            errorMessage = error.message
        } catch {
            errorMessage = String(localized: "Something went wrong. Please try again.")
        }
    }
}
