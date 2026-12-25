import SwiftUI

/// What the expense form's bottom bar holds: the Save button, with a line above it only when something in the
/// split needs fixing. The number pad shares the bar, so the bar itself is the form's.
struct SaveBar: View {
    let summary: String
    let hint: String?
    let canSave: Bool
    var onSave: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
                    .accessibilityIdentifier("expense-summary")
            }
            Button(action: onSave) {
                Text("Save")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSave)
            .accessibilityHint(summary)
            .accessibilityIdentifier("expense-save")
        }
        .padding(.horizontal, Depth.paperMargin)
        // it stays on screen, so at the largest sizes it must leave room for the form above it
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}
