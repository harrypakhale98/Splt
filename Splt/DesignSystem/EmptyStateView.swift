import SwiftUI

/// An empty state: one sentence on paper, with an optional primary action.
struct EmptyStateView: View {
    let title: LocalizedStringKey
    let systemImage: String
    let description: LocalizedStringKey
    var actionTitle: LocalizedStringKey?
    var action: (() -> Void)?
    /// A quieter second choice under the main button, such as importing instead of starting fresh.
    var secondaryTitle: LocalizedStringKey?
    var secondaryAction: (() -> Void)?
    /// A spinner in place of the symbol, for something on its way, such as groups coming from iCloud.
    var showsProgress = false
    /// One quiet line under the buttons, for something worth knowing that needs nothing done.
    var note: String?

    var body: some View {
        ContentUnavailableView {
            Label {
                // the system's own bold would make it heavier than the same face everywhere else
                Text(title).font(Typeface.heading).fontWeight(.regular)
            } icon: {
                if showsProgress {
                    ProgressView()
                } else {
                    Image(systemName: systemImage).foregroundStyle(Ink.tertiary)
                }
            }
        } description: {
            Text(description).foregroundStyle(Ink.secondary)
        } actions: {
            if let actionTitle, let action {
                // ContentUnavailableView shrinks its actions to fit, so the button can't rely on
                // filling the screen for its width.
                Button(actionTitle, action: action)
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(minWidth: 240)
                    .padding(.horizontal, Depth.pageMargin)
            }
            if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .buttonStyle(QuietButtonStyle())
                    .frame(minWidth: 240)
                    .padding(.horizontal, Depth.pageMargin)
            }
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Depth.pageMargin)
                    .padding(.top, 8)
                    .accessibilityIdentifier("emptyState.note")
            }
        }
        // this view doesn't scroll, so larger text would push the button under the tab bar
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

extension EmptyStateView {
    /// A search that found nothing.
    static func search(query: String) -> EmptyStateView {
        EmptyStateView(
            title: "No Results for “\(query)”",
            systemImage: "magnifyingglass",
            description: "Check the spelling or try a different search."
        )
    }

    /// The store couldn't be opened, so there is nothing to show. Use on any screen that needs it, with the
    /// screen's own title. It brings its own paper.
    static var dataUnavailable: some View {
        EmptyStateView(
            title: "Can't Open Your Data",
            systemImage: "exclamationmark.triangle",
            description: dataUnavailableDescription
        )
        .paperBackground()
    }

    /// Said wherever the store can't be opened, at launch too. Deleting the app would lose the data, so it says not to.
    static let dataUnavailableDescription: LocalizedStringKey =
        "Your groups and expenses couldn't be opened. Restart your iPhone and try again. Don't delete Splt, because that would remove them."
}

#Preview {
    EmptyStateView(
        title: "No Groups Yet",
        systemImage: "person.3",
        description: "Create a group for a trip, a home or a night out.",
        actionTitle: "Create Group",
        action: {}
    )
    .background(Ink.paper)
}
