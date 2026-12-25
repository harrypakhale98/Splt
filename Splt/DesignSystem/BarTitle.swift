import SwiftUI

extension View {
    /// A pushed screen's own name, said once, in the bar: a group's, a friend's or an expense's. One too long for a
    /// line takes two smaller ones, and it stays in the bar while the page scrolls.
    func namedInBar(_ name: String) -> some View {
        modifier(NamedInBar(name: name))
    }
}

private struct NamedInBar: ViewModifier {
    let name: String

    // read here, because the bar caps the text size it hands its own views
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    ViewThatFits(in: .horizontal) {
                        Text(name)
                            .font(.headline)
                            .lineLimit(1)
                        Text(name)
                            .font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            // the largest text has more to give before the name is cut
                            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.7 : 0.85)
                            // the bar offers one line's height, which would keep it on one
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
    }
}
