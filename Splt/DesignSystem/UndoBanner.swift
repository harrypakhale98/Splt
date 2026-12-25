import SwiftUI

/// What happened and the one button that takes it back, for a payment or a deleted expense alike. At most two lines of text,
/// whatever the text size; the full sentence is always what VoiceOver reads.
struct UndoBanner: View {
    let message: String
    /// Inside the tab bar's accessory, which brings its own glass and has room for one line.
    var isAccessory = false
    /// "Undo" for something done a moment ago. For something that was already gone, "Restore".
    var actionTitle: LocalizedStringKey = "Undo"
    /// Nil when there is nothing to take back.
    let undo: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .lineLimit(isAccessory ? 1 : 2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(message)
            if let undo {
                Button(actionTitle, action: undo)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Ink.text)
                    .fixedSize()
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, isAccessory ? 0 : 2)
        .frame(minHeight: 44)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .modifier(BannerSurface(isOn: !isAccessory))
        .accessibilityElement(children: .contain)
    }
}

/// The glass the banner floats on by itself, the same as the tab bar's accessory brings, so a deleted expense's
/// Undo and a payment's look alike. The corners make a capsule of one line and still fit two.
private struct BannerSurface: ViewModifier {
    let isOn: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn {
            content.glassEffect(.regular, in: .rect(cornerRadius: Depth.cardRadius, style: .continuous))
        } else {
            content
        }
    }
}

#Preview {
    UndoBanner(message: "Expense deleted", undo: {})
        .padding()
        .paperBackground()
}
