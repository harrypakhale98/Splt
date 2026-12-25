import SwiftUI

/// The menu a segmented control turns into at accessibility text sizes, where its segments would stay a third of
/// the size of the words around them. Its words start on the edge that text on paper keeps, which the system's own
/// menu button leaves a margin before.
struct ViewMenu<Value: Hashable>: View {
    /// What the menu is for. It isn't drawn, but VoiceOver says it before the choice.
    let label: LocalizedStringKey
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> Text

    init(_ label: LocalizedStringKey, options: [Value], selection: Binding<Value>, title: @escaping (Value) -> Text) {
        self.label = label
        self.options = options
        _selection = selection
        self.title = title
    }

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.self) { title($0).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                title(selection)
                RowChevron(kind: .choices)
            }
            .foregroundStyle(Ink.text)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel(label)
        .accessibilityValue(title(selection))
    }
}

#Preview {
    @Previewable @State var choice = "Expenses"
    ViewMenu("Show", options: ["Expenses", "Balances"], selection: $choice) { Text($0) }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Depth.paperMargin)
        .paperBackground()
        .dynamicTypeSize(.accessibility3)
}
