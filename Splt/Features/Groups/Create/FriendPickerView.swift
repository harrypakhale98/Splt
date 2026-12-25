import SpltCore
import SwiftUI

/// Chooses people you already split with.
struct FriendPickerView: View {
    let friends: [Person]
    let isSelected: (Person) -> Bool
    let toggle: (Person) -> Void
    /// False for a row a tap would not change, so it neither reacts nor plays the haptic.
    var canToggle: (Person) -> Bool = { _ in true }

    @State private var changeCount = 0
    /// Only what the list shows. Who is ticked belongs to the screen that opened this one.
    @State private var query = ""

    var body: some View {
        let found = FriendSections.search(friends, for: query)

        List {
            if !found.isEmpty {
                RaisedRows {
                    ForEach(found) { friend in
                        Button {
                            toggle(friend)
                            changeCount += 1
                        } label: {
                            HStack(spacing: 12) {
                                // the name follows, so the disc would only repeat it
                                AvatarView(person: friend, size: 28)
                                    .accessibilityHidden(true)
                                Text(friend.name)
                                    .foregroundStyle(Ink.text)
                                Spacer()
                                if isSelected(friend) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Ink.text)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .disabled(!canToggle(friend))
                        .accessibilityAddTraits(isSelected(friend) ? .isSelected : [])
                    }
                }
            }
        }
        .listStyle(.plain)
        .listRowSeparatorTint(Ink.hairline)
        .paperBackground()
        .searchable(text: $query, prompt: "Search friends")
        .overlay {
            if friends.isEmpty {
                EmptyStateView(
                    title: "No Friends Yet",
                    systemImage: "person.2",
                    description: "People you add to a group show up here next time."
                )
            } else if found.isEmpty {
                EmptyStateView.search(query: query)
            }
        }
        .navigationTitle("Friends")
        .navigationBarTitleDisplayMode(.inline)
        .haptic(.selection, trigger: changeCount)
    }
}
