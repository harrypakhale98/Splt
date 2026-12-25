import SwiftUI

extension View {
    /// Opens the page of Splt's website that the router asks for in the browser.
    func openingWebPages(router: Router) -> some View {
        modifier(WebPageOpening(router: router))
    }
}

private struct WebPageOpening: ViewModifier {
    let router: Router
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            // a link can launch Splt, and iOS opens nothing for an app that isn't in front yet
            .onChange(of: scenePhase == .active ? router.webPage : nil, initial: true) { _, page in
                guard let page else { return }
                router.webPage = nil
                UIApplication.shared.open(page)
            }
    }
}
