import SwiftUI

extension View {
    /// For a form in a sheet: while `isUnsaved` is true the sheet can't be swiped away, and links wait
    /// instead of closing it. The form's Cancel asks before it throws the work away.
    ///
    /// Goes on the sheet's outermost view, such as its navigation stack, because a form also disappears
    /// under a picker pushed over it. `isUnsaved` is read in a modifier of its own, so working it out
    /// never redraws the form.
    func guardsUnsavedWork(_ isUnsaved: @escaping () -> Bool) -> some View {
        modifier(UnsavedWorkGuard(isUnsaved: isUnsaved))
    }
}

private struct UnsavedWorkGuard: ViewModifier {
    let isUnsaved: () -> Bool
    @Environment(Router.self) private var router: Router?

    func body(content: Content) -> some View {
        let holdsWork = isUnsaved()
        content
            .interactiveDismissDisabled(holdsWork)
            .onChange(of: holdsWork, initial: true) { router?.hasUnsavedForm = holdsWork }
            .onDisappear { router?.hasUnsavedForm = false }
    }
}
