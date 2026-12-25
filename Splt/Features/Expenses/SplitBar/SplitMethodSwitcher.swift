import SwiftUI

/// The segmented control for how to split: Equally, Percent, Shares, Exact, Adjust, Items. The expense
/// form, its More sheet and a group's default split all use it.
/// It is the system control. At accessibility text sizes it becomes a scrolling row of plain
/// text buttons that never truncate, or with only a few methods a menu, as on a group and in Activity.
struct SplitMethodSwitcher: View {
    let selection: SplitMethod
    /// The ways offered, in `SplitMethod`'s order. A group's default split has only some of them.
    var methods = SplitMethod.allCases
    /// A menu at accessibility text sizes, for a short list of methods.
    var isMenuWhenLarge = false
    var onSelect: @MainActor @Sendable (SplitMethod) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                if isMenuWhenLarge {
                    ViewMenu("Split method", options: methods, selection: chosen) { Text($0.title) }
                } else {
                    scrolling
                }
            } else {
                Picker("Split method", selection: chosen) {
                    ForEach(methods) { method in
                        Text(method.shortTitle)
                            .accessibilityLabel(method.spokenShortTitle)
                            .tag(method)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("split-method")
            }
        }
    }

    private var chosen: Binding<SplitMethod> {
        Binding(get: { selection }, set: { select($0) })
    }

    /// The tick plays from the tap, so a method change made by dragging the bar only gets the bar's detent.
    private func select(_ method: SplitMethod) {
        guard method != selection else { return }
        Haptics.play(.tick)
        onSelect(method)
    }

    private var scrolling: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 20) {
                ForEach(methods) { method in
                    button(for: method)
                }
            }
            .padding(.horizontal, Depth.paperMargin)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Split method")
    }

    @ViewBuilder
    private func button(for method: SplitMethod) -> some View {
        let isSelected = method == selection
        Button { select(method) } label: {
            Text(method.shortTitle)
                .font(.body.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Ink.text : Ink.secondary)
                .underline(isSelected)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(method.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
