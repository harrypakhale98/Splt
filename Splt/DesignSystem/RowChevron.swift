import SwiftUI

/// The quiet mark at the end of a row, or beside a line of text, that says a tap goes further.
struct RowChevron: View {
    enum Kind {
        /// Goes to another screen.
        case opens
        /// Opens a menu of things to do.
        case actions
        /// Opens a menu to pick a value.
        case choices

        var symbolName: String {
            switch self {
            case .opens: "chevron.right"
            case .actions: "chevron.down"
            case .choices: "chevron.up.chevron.down"
            }
        }
    }

    var kind: Kind = .opens

    var body: some View {
        Image(systemName: kind.symbolName)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Ink.tertiary)
            .accessibilityHidden(true)
    }
}

#Preview {
    VStack(alignment: .trailing, spacing: 16) {
        HStack { Text("See Spending"); RowChevron() }
        HStack { Text("Export"); RowChevron(kind: .actions) }
        HStack { Text("Paid by you"); RowChevron(kind: .choices) }
    }
    .padding()
}
