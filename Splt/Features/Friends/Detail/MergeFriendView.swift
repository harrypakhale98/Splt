import SpltCore
import SwiftUI

/// Pick the person a placeholder really is. Everything shared moves over to them.
struct MergeFriendView: View {
    let placeholder: Person
    let services: DataServices
    let merger: any PlaceholderMerging
    var onMerged: (Person) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model: MergeFriendModel
    @State private var choice: Person?
    /// True from the alert's Merge until the merge fails or this sheet closes, so nobody else can be picked meanwhile.
    @State private var isMerging = false

    init(placeholder: Person, services: DataServices, merger: any PlaceholderMerging, onMerged: @escaping (Person) -> Void) {
        self.placeholder = placeholder
        self.services = services
        self.merger = merger
        self.onMerged = onMerged
        _model = State(initialValue: MergeFriendModel(placeholder: placeholder, services: services, merger: merger))
    }

    var body: some View {
        NavigationStack {
            List {
                if !model.suggestions.isEmpty {
                    Section {
                        RaisedRows { rows(model.suggestions) }
                    } header: {
                        SectionHeader("Possible matches").plainListHeader()
                    }
                }
                if !model.others.isEmpty {
                    Section {
                        RaisedRows { rows(model.others) }
                    } header: {
                        SectionHeader("Everyone else").plainListHeader()
                    }
                }
            }
            .listStyle(.plain)
            .listRowSeparatorTint(Ink.hairline)
            .paperBackground()
            .allowsHitTesting(!isMerging)
            .searchable(text: $model.query, prompt: "Search friends")
            .overlay {
                if model.hasNobody {
                    EmptyStateView(
                        title: "Nobody to Merge With",
                        systemImage: "person.2",
                        description: "Add the person's real name as a friend first."
                    )
                } else if model.suggestions.isEmpty, model.others.isEmpty {
                    EmptyStateView.search(query: model.query)
                }
            }
            .navigationTitle("Merge \(placeholder.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .alert("Merge \(placeholder.name)?", isPresented: choiceBinding, presenting: choice) { target in
                Button("Merge into \(target.name)", role: .destructive) { merge(into: target) }
                Button("Cancel", role: .cancel) {}
            } message: { target in
                Text("Everything shared with \(placeholder.name) moves to \(target.name). \(placeholder.name) is removed.")
            }
            .alert("Couldn't Merge", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onChange(of: model.didMerge) {
                if let target = model.didMerge {
                    dismiss()
                    onMerged(target)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Merges once the question has left the screen, since closing this sheet or showing why it failed
    /// can't happen while that alert is still closing.
    private func merge(into target: Person) {
        guard !isMerging else { return }
        isMerging = true
        Task {
            await PresentedScreens.waitForAlertToClose()
            model.merge(into: target)
            isMerging = model.didMerge != nil
        }
    }

    private func rows(_ people: [Person]) -> some View {
        ForEach(people) { person in
            Button {
                choice = person
            } label: {
                HStack(spacing: 12) {
                    AvatarView(person: person, size: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(person.name).foregroundStyle(Ink.text)
                        if person.isWithoutTheApp {
                            Text("Added by name")
                                .font(.subheadline)
                                .foregroundStyle(Ink.secondary)
                        }
                    }
                }
            }
        }
    }

    private var choiceBinding: Binding<Bool> {
        Binding(get: { choice != nil }, set: { if !$0 { choice = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}
