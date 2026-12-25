import SpltCore
import SwiftUI

/// Edit Friend: their name while nobody has joined as them, and the phone number or email this iPhone
/// keeps to send them things.
struct EditFriendView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: EditFriendModel
    @State private var confirmsDiscard = false

    init(friend: Person, services: DataServices) {
        _model = State(initialValue: EditFriendModel(friend: friend, services: services))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RaisedRows {
                        if model.canRename {
                            TextField("Name", text: $model.name)
                                .textInputAutocapitalization(.words)
                                .submitLabel(.done)
                                .accessibilityIdentifier("editFriend.name")
                        } else {
                            Text(model.friend.name)
                                .foregroundStyle(Ink.secondary)
                        }
                    }
                } header: {
                    header("Name")
                } footer: {
                    if !model.canRename {
                        note(Text("\(ReminderMessage.firstName(model.friend.name)) uses Splt, so only they can change their name."))
                    }
                }
                .raisedSection()

                Section {
                    RaisedRows {
                        TextField("Phone or Email", text: $model.contact)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .accessibilityIdentifier("editFriend.contact")
                    }
                } header: {
                    header("Phone or Email")
                } footer: {
                    if model.isContactUnreadable {
                        note(Text("Enter a phone number or an email address."))
                    } else {
                        note(Text("For sending them invites and paying them. People in your groups don't see it."))
                    }
                }
                .raisedSection()
            }
            .paperBackground()
            .navigationTitle("Edit Friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) {
                        if model.hasChanges { confirmsDiscard = true } else { dismiss() }
                    }
                    // on Cancel itself, so the question points at the button that asked
                    .confirmationDialog("Discard Changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                        Button("Discard Changes", role: .destructive) { dismiss() }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!model.canSave)
                }
            }
            .alert("Couldn't Finish", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
        .guardsUnsavedWork { model.hasChanges }
        .halfHeightSheet()
    }

    private func save() {
        let hadChanges = model.hasChanges
        guard model.save() else { return }
        if hadChanges { Haptics.play(.success) }
        dismiss()
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        SectionHeader(title).paperHeader()
    }

    private func note(_ text: Text) -> some View {
        text.paperFooter()
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }
}
