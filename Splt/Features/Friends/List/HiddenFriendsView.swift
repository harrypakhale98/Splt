import SwiftUI

/// People you hid or blocked on this device, with a way back.
struct HiddenFriendsView: View {
    let model: FriendsViewModel

    /// The person the block alert asks about, while it shows.
    @State private var blockTarget: Person?

    var body: some View {
        List {
            Section {
                RaisedRows {
                    ForEach(model.hiddenSummaries) { summary in
                        HStack(spacing: 12) {
                            AvatarView(person: summary.person, size: 28)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading) {
                                Text(summary.person.name)
                                Text(model.state(of: summary.id) == .blocked ? "Blocked" : "Hidden")
                                    .font(.footnote)
                                    .foregroundStyle(Ink.secondary)
                            }
                            Spacer(minLength: 8)
                            Menu {
                                Button("Show in Friends", systemImage: "eye") {
                                    Motion.perform { model.setState(nil, for: summary.id) }
                                }
                                if model.state(of: summary.id) == .blocked {
                                    Button("Unblock", systemImage: "hand.raised.slash") { model.setState(.hidden, for: summary.id) }
                                } else {
                                    Button("Block\u{2026}", systemImage: "nosign", role: .destructive) { blockTarget = summary.person }
                                }
                            } label: {
                                Label("Options", systemImage: "ellipsis.circle")
                                    .labelStyle(.iconOnly)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Options for \(summary.person.name)")
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } footer: {
                Text("Blocked people also stay out of search and reminders on this iPhone.")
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
        .overlay {
            if model.hiddenSummaries.isEmpty {
                EmptyStateView(
                    title: "Nobody Hidden",
                    systemImage: "eye",
                    description: "People you hide or block show up here."
                )
            }
        }
        .blockConfirmation(for: $blockTarget) { person in
            model.setState(.blocked, for: person.id)
        }
        .navigationTitle("Hidden and Blocked")
        .navigationBarTitleDisplayMode(.inline)
    }
}
