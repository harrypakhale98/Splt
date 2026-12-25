import SpltCore
import SwiftUI

/// The friends a half-typed name could mean, shown under the "Add by Name" field in New Group,
/// Group Settings and New Friend. They look like the rows in the friend picker: a tap adds that friend, and someone
/// already in is ticked and can't be tapped. When none of them is the whole name, a last row adds
/// what was typed as a new person, so that is always a choice and never an accident.
struct FriendSuggestionRows: View {
    let query: String
    let matches: [Person]
    let isAdded: (Person) -> Bool
    let offersNewPerson: Bool
    /// What VoiceOver says a tap does.
    var hint = String(localized: "Adds this friend")
    let pick: (Person) -> Void
    let addNewPerson: () -> Void

    /// The id for the "Add by Name" row above these rows. The form scrolls it to the top while names
    /// are typed, so the suggestions under it sit above the keyboard.
    static let fieldID = "add-by-name"
    /// Enough empty space under a short form for the field to reach the top with every suggestion showing.
    static let roomBelow: CGFloat = 360

    private var typedName: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ForEach(matches) { friend in
            let added = isAdded(friend)
            Button {
                // the same tick as the friend picker. Played here, since the rows go as the field clears
                Haptics.play(.tick)
                pick(friend)
            } label: {
                HStack(spacing: 12) {
                    AvatarView(person: friend, size: 28)
                        .accessibilityHidden(true)
                    Text(friend.name)
                        .foregroundStyle(Ink.text)
                    Spacer()
                    if added {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Ink.text)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(.rect)
            }
            .disabled(added)
            .accessibilityAddTraits(added ? .isSelected : [])
            .accessibilityHint(added ? "" : hint)
            .accessibilityIdentifier("member-suggestion")
        }
        if offersNewPerson {
            Button(action: addNewPerson) {
                Label("Add “\(typedName)” as New Person", systemImage: "person.badge.plus")
                    .labelStyle(.cardRow)
                    .foregroundStyle(Ink.text)
            }
            .accessibilityIdentifier("member-suggestion-new")
        }
    }
}

extension View {
    /// Scrolls the form as a name is typed so its suggestions sit above the keyboard, where they
    /// would otherwise be hidden. Goes on the Form whose "Add by Name" row has `FriendSuggestionRows.fieldID`.
    func keepsFriendSuggestionsInView(query: String, showing: Bool) -> some View {
        ScrollViewReader { proxy in
            // a short form, like New Group, can't scroll the field to the top without room under it
            contentMargins(.bottom, showing ? FriendSuggestionRows.roomBelow : 0, for: .scrollContent)
            .onChange(of: query) {
                guard showing else { return }
                // after the rows for the new text are laid out, or there is nothing to scroll to yet
                Task { @MainActor in
                    Motion.perform { proxy.scrollTo(FriendSuggestionRows.fieldID, anchor: .top) }
                }
            }
        }
    }
}
