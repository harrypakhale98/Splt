import SpltCore
import SwiftUI

/// The people to assign a receipt item to, shown only while splitting by item. In the other methods
/// the Split section holds who is in. Long press a person for who paid.
struct WhoIsInSection: View {
    let model: ExpenseFormModel
    @Environment(\.dynamicTypeSize) private var typeSize
    var onChange: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(headline)
                .sectionHeaderStyle()
            let ids = model.members.map(\.id)
            // wraps onto more lines rather than scrolling sideways, so nobody is hidden past the edge
            FlowLayout(spacing: 8) {
                ForEach(model.members) { person in chip(for: person, members: ids) }
            }
        }
        // on the edge "Items" and "Split" below it keep, however short the names are
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headline: LocalizedStringKey {
        if let item = model.itemToAssign { return "Assign \(model.itemName(item))" }
        return model.split.items.isEmpty ? "Who had it" : "Select an item, then who had it"
    }

    private func chip(for person: Person, members: [PersonID]) -> some View {
        let fullName = model.displayName(for: person.id)
        var name = fullName
        if typeSize.isAccessibilitySize, let first = fullName.split(separator: " ").first {
            name = String(first)
        }
        return PersonToggle(person: person, name: name, members: members, isSelected: isHighlighted(person.id)) {
            model.tapPerson(person.id)
            onChange()
        }
        // before the menu, so holding a person still sets who paid
        .disabled(model.split.method == .itemized && model.itemToAssign == nil)
        .contextMenu {
            Button("Paid by \(model.displayName(for: person.id))", systemImage: "banknote") {
                model.makeSolePayer(person.id)
                onChange()
            }
            Button(
                model.isPayer(person.id) && model.payer.isMultiple ? "Didn't pay" : "Also paid",
                systemImage: "plus.circle"
            ) {
                model.toggleAlsoPaid(person.id)
                onChange()
            }
        }
        .accessibilityLabel(fullName)
        .accessibilityValue(model.isPayer(person.id) ? String(localized: "Paid") : "")
        .accessibilityAction(named: Text("Paid by \(model.displayName(for: person.id))")) {
            model.makeSolePayer(person.id)
            onChange()
        }
        .accessibilityAction(named: Text(model.isPayer(person.id) && model.payer.isMultiple ? "Didn't pay" : "Also paid")) {
            model.toggleAlsoPaid(person.id)
            onChange()
        }
    }

    private func isHighlighted(_ id: PersonID) -> Bool {
        if model.split.method == .itemized {
            return model.itemToAssign?.assignees.contains(id) ?? false
        }
        return model.participants.contains(id)
    }
}

/// A small avatar and a name. Selected people are in ink with a check and an underline,
/// and the others are dimmed, so the state never rests on color alone. The name keeps one
/// weight so a row of these never shifts as people are picked. Use it for every
/// "who's in" or "who had it" picker.
struct PersonToggle: View {
    let person: Person
    /// What the chip says: "You" for the person using the app.
    let name: String
    let members: [PersonID]
    let isSelected: Bool
    var action: () -> Void

    var body: some View {
        Button {
            // The tick plays from the tap, not the state change, so Everyone and None don't tick once per person.
            Haptics.play(.tick)
            action()
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    AvatarView(person: person, members: members, size: 24)
                        .opacity(isSelected ? 1 : 0.4)
                    Text(name)
                        .font(.subheadline)
                        .foregroundStyle(isSelected ? Ink.text : Ink.secondary)
                        .lineLimit(1)
                    // Always laid out, so the chip keeps its width when the check comes and goes.
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Ink.text)
                        .opacity(isSelected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Rectangle()
                    .fill(isSelected ? Ink.text : Color.clear)
                    .frame(height: 1)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .motion(Motion.quick, value: isSelected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
