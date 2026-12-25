import SpltCore
import SwiftUI

/// An invite to send: for which group, and who it is for.
struct InviteRequest: Identifiable, Hashable {
    let groupID: GroupID
    let invitee: Invitee

    var id: Self { self }
}

extension View {
    /// Shows the invite sheet for `request`, after asking for your name if you never gave one. Once it
    /// closes, `onClose` runs, and if there was a link to send, Splt asks once about notifications: the
    /// people invited will start adding things.
    func inviteSheet(
        _ request: Binding<InviteRequest?>, services: DataServices?, onClose: @escaping () -> Void = {}
    ) -> some View {
        modifier(InviteSheetPresenter(request: request, services: services, onClose: onClose))
    }
}

private struct InviteSheetPresenter: ViewModifier {
    @Binding var request: InviteRequest?
    let services: DataServices?
    let onClose: () -> Void

    @Environment(Router.self) private var router: Router?
    /// The request whose sheet may show: the name question, if there was one, is out of the way.
    @State private var ready: InviteRequest?
    @State private var asksForName = false
    @State private var linkWasReady = false
    /// The links the router had opened when the sheet showed. One opened since then closed the sheet.
    @State private var linksWhenShown: Int?
    @State private var asksForNotifications = false

    func body(content: Content) -> some View {
        content
            // on dismiss, not when the link is ready, so the question never lands over the sheet
            .sheet(item: $ready, onDismiss: closed) { request in
                if let services {
                    InvitePersonSheet(
                        groupID: request.groupID, invitee: request.invitee, services: services,
                        onLinkReady: { linkWasReady = true }
                    )
                    .onAppear { linksWhenShown = router?.openedLinks }
                }
            }
            .inviteNameQuestion($asksForName, services: services) { ready = request }
            .notificationAsk(isPresented: $asksForNotifications)
            .onChange(of: request) { prepare() }
            // swiped away or done
            .onChange(of: ready) { if ready == nil { request = nil } }
    }

    private func prepare() {
        // cleared by a link that closes the screen's sheets, the question included
        guard let request else {
            asksForName = false
            ready = nil
            return
        }
        if let services, InviteNameQuestion().isDue(services: services) {
            asksForName = true
        } else {
            ready = request
        }
    }

    private func closed() {
        if NotificationAsk.shouldAsk(
            afterInviteWithLink: linkWasReady, openedAnotherLink: router?.openedLinks != linksWhenShown
        ) {
            asksForNotifications = true
        }
        linkWasReady = false
        onClose()
    }
}
