import Observation
import SpltCore
import SwiftUI

/// Opens Manage Access, the system sheet for who can join, removing people and stopping sharing. The
/// Invite section and the alert after removing someone both use it, so it belongs to the settings form:
/// a section scrolled out of sight couldn't show a sheet.
@MainActor
@Observable
final class ManageAccess {
    fileprivate var sharing: GroupSharingModel?
    fileprivate var thumbnail: Data?

    /// Getting the share ready, which asks iCloud.
    var isPreparing: Bool { sharing?.phase == .preparing }

    func open(group: GroupID, symbol: String, coverFileName: String?) async {
        guard !isPreparing else { return }
        let model = GroupSharingModel(engine: SyncRuntime.shared.engine)
        sharing = model
        // drawn first, so the sheet opens with it rather than gaining it a moment later
        thumbnail = await GroupShareThumbnail.png(symbol: symbol, coverFileName: coverFileName)
        await model.prepare(group: group)
    }
}

extension View {
    /// Shows the system sheet once `access` has a share ready, or why it can't. `onClose` runs when the
    /// sheet has closed, since who can join, or whether the group is shared at all, may have changed there.
    func manageAccessSheet(_ access: ManageAccess, onClose: @escaping () -> Void) -> some View {
        modifier(ManageAccessPresenter(access: access, onClose: onClose))
    }
}

private struct ManageAccessPresenter: ViewModifier {
    let access: ManageAccess
    let onClose: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: preparedBinding, onDismiss: onClose) { prepared in
                CloudSharingView(
                    groupShare: prepared.groupShare, thumbnail: access.thumbnail,
                    onStopped: { access.sharing?.prepared = nil }
                )
                .ignoresSafeArea()
            }
            .alert("Couldn't Open Manage Access", isPresented: failureBinding) {
                Button("OK", role: .cancel) { access.sharing?.dismissError() }
            } message: {
                Text(failureMessage)
            }
    }

    private var preparedBinding: Binding<GroupSharingModel.Prepared?> {
        Binding(get: { access.sharing?.prepared }, set: { access.sharing?.prepared = $0 })
    }

    private var failureMessage: String {
        if case .failed(let message) = access.sharing?.phase { message } else { "" }
    }

    private var failureBinding: Binding<Bool> {
        Binding(
            get: { if case .failed = access.sharing?.phase { true } else { false } },
            set: { if !$0 { access.sharing?.dismissError() } }
        )
    }
}
