#if DEBUG
import Foundation
import SpltCore

/// `-samplesync fetching|offline|offlinefirst|error` shows the app as sync would leave it, for screenshots
/// and UI tests on a simulator that can't reach iCloud: still bringing groups to a new phone, offline,
/// offline before groups were ever read, or needing attention. Nothing is sent or shared.
@MainActor
final class SampleSyncEngine: SyncEngine {
    let status: SyncStatus
    let hasFetchedOnce: Bool
    private let broadcaster: StatusBroadcaster

    /// Nil for a launch without `-samplesync`, or with a state it doesn't know.
    init?(arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard let flag = arguments.firstIndex(of: "-samplesync"), arguments.indices.contains(flag + 1) else { return nil }
        switch arguments[flag + 1] {
        case "fetching":
            status = .syncing
            hasFetchedOnce = false
        case "offline":
            status = .offline
            hasFetchedOnce = true
        case "offlinefirst":
            // offline on a phone that has never read its groups from iCloud
            status = .offline
            hasFetchedOnce = false
        case "error":
            status = .error(String(localized: "Your iCloud storage is full. Free up space and try again."))
            hasFetchedOnce = true
        default:
            return nil
        }
        broadcaster = StatusBroadcaster(initial: status)
    }

    var statusUpdates: AsyncStream<SyncStatus> { broadcaster.updates() }

    func start() async {}
    func stop() async {}
    func sendChanges() async throws {}
    func fetchChanges() async throws {}
    func share(group: GroupID, anyoneWithLink: Bool) async throws -> GroupShare { throw SyncError.unavailable }
    func isSharedInviteOnly(group: GroupID) async throws -> Bool { throw SyncError.unavailable }
    func accept(_ invitation: ShareInvitation) async throws { throw SyncError.unavailable }
    func leave(group: GroupID) async throws { throw SyncError.unavailable }
    func isSharedByMe(group: GroupID) async -> Bool { false }
    var groupsSharedWithMe: Set<GroupID> { [] }
    var groupsSharedByMe: Set<GroupID> { [] }
}
#endif
