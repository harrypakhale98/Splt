import SwiftUI

extension View {
    /// A sheet that opens at half the screen and can be pulled up to all of it. At accessibility text sizes half
    /// a screen has no room for a sheet's words and its button, so it opens at full height.
    func halfHeightSheet() -> some View {
        modifier(HalfHeightSheet())
    }
}

private struct HalfHeightSheet: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }
}
