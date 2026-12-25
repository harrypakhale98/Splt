import SpltCore
import SwiftUI

/// An icon and words in a card's row, such as "Export" or "Copy Message": the icon in a column of its own, so
/// the words of every row start on one edge and wrap under themselves at large text sizes, never under the icon.
/// The column is as wide as a person's disc in a row, so names and these words line up on one card.
struct CardRowLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.icon
                .frame(width: iconWidth)
            configuration.title
        }
    }
}

extension LabelStyle where Self == CardRowLabelStyle {
    /// For every `Label` that is a row of a card.
    static var cardRow: CardRowLabelStyle { CardRowLabelStyle() }
}

extension View {
    /// For every button in `swipeActions`: the fill behind the white label the system draws, and hidden from
    /// VoiceOver. The list offers a row's swipes to VoiceOver by itself, and iOS 27 adds the buttons to the row as
    /// well, so each action was read twice. In the row's long-press menu the same buttons go without this.
    func swipeActionStyle() -> some View {
        tint(Ink.whiteLabelFill)
            .accessibilityHidden(true)
    }
}

/// One person with a switch for whether they are in. Every list of who is in a split, or who paid, uses it.
/// `PeopleChips` are only for who had an item, where a row each would bury the items.
struct PersonSwitch: View {
    let person: Person
    /// "You" for the person using the app.
    let name: String
    let members: [PersonID]
    let isOn: Bool
    var toggle: () -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in toggle() })) {
            HStack(spacing: 12) {
                AvatarView(person: person, members: members, size: 28)
                Text(name)
            }
        }
        .tint(Ink.switchOn)
        .accessibilityLabel(name)
    }
}

#Preview {
    let people = ["Jamie Rivera", "Maya Chen"].map { Person(name: $0) }
    return List {
        RaisedRows {
            Label("Export", systemImage: "square.and.arrow.up").labelStyle(.cardRow)
            Label("Archive Group", systemImage: "archivebox").labelStyle(.cardRow)
            ForEach(people) { person in
                PersonSwitch(person: person, name: person.name, members: people.map(\.id), isOn: true) {}
            }
        }
    }
    .listStyle(.plain)
    .paperBackground()
}
