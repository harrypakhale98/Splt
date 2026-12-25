import SpltCore
import SwiftUI

struct PersonSelection: Identifiable {
    let id: PersonID
}

/// Who is in the split and how it is divided: the method switcher, the Split Bar (or a list), and
/// under it the people left out, each a tap away from joining. "Edit People" opens a picker with
/// everyone, which is how someone comes out however narrow their part of the bar is. Tapping someone
/// on the bar still opens Fine Tune.
struct SplitBarSection: View {
    @Bindable var model: ExpenseFormModel
    /// On a short screen with the number pad up: the parts sit closer, and the line under the bar waits until
    /// the pad is down, as only its top edge would show.
    var isTight = false
    var onFineTune: (PersonID) -> Void
    var onEditPeople: () -> Void
    var onInteract: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var listOverride: Bool?
    /// The drag hint shows until the first drag, then never again.
    @AppStorage("expenses.splitBarDragged") private var hasDragged = false

    var body: some View {
        VStack(alignment: .leading, spacing: isTight ? 8 : 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SectionHeader("Split")
                Spacer()
                // in Items the people come from the items, so there is no one to add or take out here
                if !isItemized {
                    Button("Edit People") {
                        onInteract()
                        onEditPeople()
                    }
                    .headerActionStyle()
                    .accessibilityIdentifier("split-edit-people")
                }
                if model.barData != nil {
                    Button {
                        Motion.perform(Motion.smooth) { listOverride = !showsList }
                    } label: {
                        Image(systemName: showsList ? "rectangle.split.3x1" : "list.bullet")
                    }
                    .headerActionStyle()
                    .accessibilityLabel(showsList ? "Show as Bar" : "Show as List")
                    .accessibilityInputLabels(showsList ? ["Bar", "Show as Bar"] : ["List", "Show as List"])
                }
            }
            // as tall as with a button in it, which an itemized split has none of until its items are assigned
            .frame(minHeight: 44)

            SplitMethodSwitcher(selection: model.split.method) { method in
                onInteract()
                Motion.perform(Motion.snappy) { model.selectMethod(method) }
            }
            .padding(.horizontal, typeSize.isAccessibilitySize ? -20 : 0)

            // a method that would move money is turned down, and this says why
            if let notice = model.methodNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .motionTransition(.opacity)
            }

            if let data = model.barData {
                let members = model.members.map(\.id)
                if showsList {
                    SplitShareList(
                        data: data, members: members, currentPerson: model.me?.id,
                        onStep: { person, increase in model.adjustShare(of: person, increase: increase) },
                        onRemove: isItemized ? nil : { person in takeOut(person) }
                    )
                } else {
                    SplitBarView(
                        data: data, members: members, currentPerson: model.me?.id, stepHint: model.barStepDescription,
                        onDrag: { divider, fraction in
                            onInteract()
                            if !hasDragged { Motion.perform(Motion.smooth) { hasDragged = true } }
                            return model.dragDivider(divider, toFraction: fraction)
                        },
                        onStep: { person, increase in model.adjustShare(of: person, increase: increase) },
                        onTap: onFineTune
                    )
                    // large text makes the bar taller, and the pad would cover its lower edge
                    .dynamicTypeSize(...(isTight ? DynamicTypeSize.large : .accessibility5))
                    if !isTight { caption(data) }
                }
            } else {
                Text(isItemized
                     ? "Assign items to people and the bar fills in."
                     : "Choose at least one person to split with.")
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56)
            }

            if !isItemized {
                LeftOutPeople(model: model) { person in
                    // joins with the same motion as taking someone out
                    Motion.perform(Motion.snappy) { model.toggleParticipant(person) }
                    onInteract()
                }
            }
        }
    }

    private var isItemized: Bool { model.split.method == .itemized }

    private var showsList: Bool {
        listOverride ?? (voiceOver || typeSize.isAccessibilitySize)
    }

    private func takeOut(_ person: PersonID) {
        Haptics.play(.tick)
        Motion.perform(Motion.snappy) { model.toggleParticipant(person) }
        onInteract()
    }

    @ViewBuilder
    private func caption(_ data: SplitBarData) -> some View {
        // Itemized needs no caption: the items tray above already says what to do.
        if data.method == .itemized {
            EmptyView()
        } else if data.total == nil {
            Text("Enter an amount to see what everyone pays.")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
        } else if data.canDrag, !hasDragged {
            Text("Drag the dividers. Tap a person to fine-tune.")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .motionTransition(.opacity)
        }
    }
}

/// The group's people who are not in the split, wrapping onto more lines rather than scrolling
/// sideways. Tap one to add them. Hidden while everyone is in.
private struct LeftOutPeople: View {
    let model: ExpenseFormModel
    var add: (PersonID) -> Void

    var body: some View {
        let ids = model.members.map(\.id)
        let out = model.members.filter { !model.participants.contains($0.id) }
        if !out.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                // with nobody in, the line above already says to choose
                if !model.participants.isEmpty {
                    Text("Not in the split")
                        .sectionHeaderStyle()
                        .padding(.top, 8)
                }
                FlowLayout(spacing: 16) {
                    ForEach(out) { person in
                        AddPersonChip(person: person, name: model.displayName(for: person.id), members: ids) {
                            add(person.id)
                        }
                    }
                }
            }
            .motionTransition(.opacity)
        }
    }
}

/// Someone left out of the split, dimmed, with a plus to say a tap adds them. Unlike `PersonToggle` it
/// keeps no room for a check, so a row of these sits evenly.
private struct AddPersonChip: View {
    let person: Person
    let name: String
    let members: [PersonID]
    var action: () -> Void

    var body: some View {
        Button {
            Haptics.play(.tick)
            action()
        } label: {
            HStack(spacing: 6) {
                AvatarView(person: person, members: members, size: 24)
                    .opacity(0.4)
                Text(name)
                    .font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                Image(systemName: "plus")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Ink.secondary)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
        }
        .buttonStyle(.plain)
        // read as what a tap does; Voice Control also answers to the name shown
        .accessibilityLabel(Text("Add \(name)"))
        .accessibilityInputLabels([Text("Add \(name)"), Text(name)])
    }
}

extension View {
    /// A section header's action, at the header's size so it never outweighs the label beside it.
    /// Use it for every text or icon button that sits in a section header. A narrow one keeps to the edge it
    /// sits on, inside its 44 points, so the actions of every header end on the same line.
    func headerActionStyle(alignment: Alignment = .trailing) -> some View {
        font(.footnote.weight(.medium))
            .foregroundStyle(Ink.text)
            .frame(minWidth: 44, minHeight: 44, alignment: alignment)
            .contentShape(.rect)
            .buttonStyle(.plain)
    }
}
