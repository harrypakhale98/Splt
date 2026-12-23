import SwiftUI

extension View {
    /// Asks before blocking someone and says what blocking does. Shows while `person` is set.
    /// `onBlock` runs only from the alert's Block button.
    func blockConfirmation(for person: Binding<Person?>, onBlock: @escaping (Person) -> Void) -> some View {
        modifier(BlockConfirmation(person: person, onBlock: onBlock))
    }
}

private struct BlockConfirmation: ViewModifier {
    @Binding var person: Person?
    let onBlock: (Person) -> Void

    /// The last name shown, so the title stays put while the alert closes.
    @State private var lastFirstName = ""

    func body(content: Content) -> some View {
        content
            // an alert: it is asked from menus, so there is no button on the screen for a dialog to sit on
            .alert("Block \(firstName)?", isPresented: isPresented, presenting: person) { person in
                Button("Block", role: .destructive) { onBlock(person) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("They stay out of your friends, search and reminders on this iPhone.")
            }
            .onChange(of: person?.id) {
                if let person { lastFirstName = ReminderMessage.firstName(person.name) }
            }
    }

    private var firstName: String {
        person.map { ReminderMessage.firstName($0.name) } ?? lastFirstName
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { person != nil }, set: { if !$0 { person = nil } })
    }
}
