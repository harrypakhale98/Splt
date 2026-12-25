import Foundation
import Observation
import SpltCore

/// Reads the share of a group that is already shared and holds it for the sheet that manages who has
/// access. It never shares a group: when the group turns out not to be shared any more, it says so.
///
///     .sheet(item: $model.prepared) { CloudSharingView(groupShare: $0.groupShare) }
@MainActor
@Observable
final class GroupSharingModel {
    struct Prepared: Identifiable {
        let id = UUID()
        let groupShare: GroupShare
    }

    enum Phase: Equatable {
        case idle
        case preparing
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    var prepared: Prepared?

    @ObservationIgnored private let engine: any SyncEngine

    init(engine: any SyncEngine) {
        self.engine = engine
    }

    func prepare(group: GroupID) async {
        phase = .preparing
        do {
            prepared = Prepared(groupShare: try await engine.existingShare(of: group))
            phase = .idle
        } catch {
            phase = .failed(SyncFailure.message(for: error))
        }
    }

    func dismissError() {
        if case .failed = phase { phase = .idle }
    }
}
