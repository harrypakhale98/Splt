import SpltCore
import SwiftUI

/// An invite to send: for which group, and who it is for.
struct InviteRequest: Identifiable, Hashable {
    let groupID: GroupID
    let invitee: Invitee

    var id: Self { self }
}

extension View {
    /// Shows the invite sheet for `request`. Once it closes, `onClose` runs, and if there was a link to
    /// send, Splt asks once about notifications: the people invited will start adding things.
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
    @State private var linkWasReady = false
    /// The links the router had opened when the sheet showed. One opened since then closed the sheet.
    @State private var linksWhenShown: Int?
    @State private var asksForNotifications = false

    func body(content: Content) -> some View {
        content
            // on dismiss, not when the link is ready, so the question never lands over the sheet
            .sheet(item: $request, onDismiss: closed) { request in
                if let services {
                    InvitePersonSheet(
                        groupID: request.groupID, invitee: request.invitee, services: services,
                        onLinkReady: { linkWasReady = true }
                    )
                    .onAppear { linksWhenShown = router?.openedLinks }
                }
            }
            .notificationAsk(isPresented: $asksForNotifications)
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
