import SwiftUI

extension View {
    /// The bar at the foot of a screen that holds its main button: paper, and the button on the edge that text
    /// on paper keeps. What scrolls fades out just before the button, so words are never cut in half behind it.
    /// Use it for every button that stays on screen. With nothing to press, `isShown` takes the whole bar away.
    func bottomBar<Content: View>(isShown: Bool = true, @ViewBuilder content: () -> Content) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if isShown {
                BottomBar(content: content)
                    .motionTransition(.opacity)
            }
        }
    }

    /// What `bottomBar` is drawn on. By itself it is for the expense form, whose bar also holds the
    /// number pad and keeps its own spacing. The pad's keys leave no room to fade, so it passes `fades: false`
    /// there: faint words behind the keys would be worse than a clean edge.
    func bottomBarSurface(fades: Bool = true) -> some View {
        frame(maxWidth: .infinity)
            .background { BottomBarPaper(fades: fades) }
    }

    /// The space under the bar's last control: close to the home indicator, and a little more where the screen's
    /// edge or the keyboard is right there, so the button's shadow is not cut off. `fixed` keeps one value.
    func bottomBarGap(fixed: CGFloat? = nil) -> some View {
        modifier(BottomBarGap(fixed: fixed))
    }
}

/// How far down the bar the fade runs. The bar's controls start below it.
enum BottomBarFade {
    static let height: CGFloat = 12
}

/// Paper that fades in over the top of the bar. There is no line: with nothing scrolled behind it, a line only
/// marked out empty space.
private struct BottomBarPaper: View {
    let fades: Bool

    var body: some View {
        VStack(spacing: 0) {
            if fades {
                // to the same paper with no opacity, as `clear` can turn grey on the way
                LinearGradient(colors: [Ink.paper.opacity(0), Ink.paper], startPoint: .top, endPoint: .bottom)
                    .frame(height: BottomBarFade.height)
            }
            Ink.paper
        }
        .ignoresSafeArea(edges: [.horizontal, .bottom])
    }
}

private struct BottomBarGap: ViewModifier {
    let fixed: CGFloat?
    @State private var isAboveHomeIndicator = true

    func body(content: Content) -> some View {
        content
            .padding(.bottom, fixed ?? (isAboveHomeIndicator ? 4 : 10))
            .onGeometryChange(for: Bool.self) { proxy in
                // a home indicator takes a little; no inset is a screen edge, and a large one is the keyboard
                let below = proxy.safeAreaInsets.bottom
                return below > 0 && below <= 40
            } action: {
                isAboveHomeIndicator = $0
            }
    }
}

private struct BottomBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 10) { content }
            .padding(.horizontal, Depth.paperMargin)
            .padding(.top, BottomBarFade.height)
            .bottomBarGap()
            .bottomBarSurface()
    }
}
