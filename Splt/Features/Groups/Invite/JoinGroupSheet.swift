import SpltCore
import SwiftUI

/// "Which one are you", right after joining from an invite. Built like Merge: the person the invite
/// was for first, then anyone else still waiting, then someone new. An invite for the whole group chat,
/// or a plain iCloud link, has nobody first, so it lists everyone still waiting.
/// It is only shown when someone is waiting (`JoinClaim.asking`). The group is already joined, so closing
/// it undoes nothing.
struct JoinGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: JoinGroupModel
    @State private var choice: Person?
    /// True from the alert's Join until joining as them fails or this sheet closes, so nobody else can be picked meanwhile.
    @State private var isJoining = false
    /// Who was picked last, for saying it didn't work.
    @State private var picked = ""
    /// The group's members in order, so a disc has the color it has everywhere in the group.
    private let memberIDs: [PersonID]

    init(claim: JoinClaim, services: DataServices, merger: (any PlaceholderMerging)? = nil) {
        memberIDs = (try? services.groups.group(id: claim.group))?.memberIDs ?? []
        _model = State(initialValue: JoinGroupModel(claim: claim, services: services, merger: merger))
    }

    var body: some View {
        NavigationStack {
            List {
                if let invited = model.invited {
                    Section {
                        RaisedRows { row(invited, detail: model.invitedLine) }
                    } header: {
                        SectionHeader("Invited as").plainListHeader()
                    }
                }
                Section {
                    RaisedRows {
                        ForEach(model.others) { row($0, detail: nil) }
                        Button {
                            dismiss()
                        } label: {
                            Label("Someone New", systemImage: "person.badge.plus")
                                .foregroundStyle(Ink.text)
                        }
                        .accessibilityIdentifier("join.someoneNew")
                    }
                } header: {
                    // with nobody first, the title already asks
                    if model.invited != nil {
                        SectionHeader("Someone else").plainListHeader()
                    }
                } footer: {
                    Text("You've already joined. To choose later, open the invite again.")
                        .font(.footnote)
                        .sectionFooterStyle()
                        // a plain list gives a footer its own backing and line, which show on paper
                        .listRowBackground(Ink.paper)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .listRowSeparatorTint(Ink.hairline)
            .paperBackground()
            .allowsHitTesting(!isJoining)
            .navigationTitle("Which One Are You?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not Now", role: .cancel) { dismiss() }
                        // the join is already going through
                        .disabled(isJoining)
                }
            }
            .alert("Join as \(choice?.name ?? "")?", isPresented: choiceBinding, presenting: choice) { person in
                Button("Join as \(person.name)") { join(as: person) }
                Button("Cancel", role: .cancel) {}
            } message: { person in
                Text("Everything added for \(person.name) becomes yours.")
            }
            // the group is joined already: only taking over the name failed
            .alert("Couldn't Join as \(picked)", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onChange(of: model.didJoin) {
                if model.didJoin { dismiss() }
            }
            .task {
                // the last person waiting was claimed just now, perhaps on another device: nothing to ask
                if model.isEmpty { dismiss() }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("join.sheet")
    }

    /// Joins as them once the question has left the screen, since closing this sheet or showing why it
    /// failed can't happen while that alert is still closing. The name question follows only when this
    /// sheet has gone, so by then the name taken here counts.
    private func join(as person: Person) {
        guard !isJoining else { return }
        isJoining = true
        picked = person.name
        Task {
            await PresentedScreens.waitForAlertToClose()
            model.join(as: person)
            isJoining = model.didJoin
        }
    }

    private func row(_ person: Person, detail: String?) -> some View {
        Button {
            choice = person
        } label: {
            HStack(spacing: 12) {
                AvatarView(person: person, members: memberIDs, size: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(person.name).foregroundStyle(Ink.text)
                    if let detail {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(Ink.secondary)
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
