import CloudKit
import Foundation
import SpltCore
import Synchronization
@testable import Splt

/// An engine that records what it was asked and reports a status you can set.
@MainActor
final class FakeSyncEngine: SyncEngine {
    let identifier: String
    private let broadcaster = StatusBroadcaster(initial: .idle)
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var sendCount = 0
    private(set) var fetchCount = 0
    private(set) var accepted: [ShareInvitation] = []
    private(set) var left: [GroupID] = []
    var hasFetchedOnce = true

    init(identifier: String = "fake") {
        self.identifier = identifier
    }

    var status: SyncStatus { broadcaster.current }
    var statusUpdates: AsyncStream<SyncStatus> { broadcaster.updates() }

    func report(_ status: SyncStatus) {
        broadcaster.send(status)
    }

    func start() async { startCount += 1 }
    var beforeStop: (@MainActor () async -> Void)?
    func stop() async {
        stopCount += 1
        await beforeStop?()
    }
    func sendChanges() async throws { sendCount += 1 }
    var fetchError: (any Error)?
    func fetchChanges() async throws {
        fetchCount += 1
        if let fetchError { throw fetchError }
    }

    var shareError: any Error = SyncError.unavailable
    func share(group: GroupID, anyoneWithLink: Bool) async throws -> GroupShare {
        throw shareError
    }

    func existingShare(of group: GroupID) async throws -> GroupShare {
        throw shareError
    }

    /// What reading an invite link finds, or the error it fails with. With neither, the link reads as an
    /// invite that says nothing about its group.
    var readInvitation: ((URL, JoinAs?) -> ShareInvitation)?
    var readError: (any Error)?
    private(set) var readLinks: [URL] = []
    /// Runs while a link is being read, to hold the answer back.
    var whileReading: (@MainActor () async -> Void)?
    func invitation(for url: URL, claim: JoinAs?) async throws -> ShareInvitation {
        readLinks.append(url)
        await whileReading?()
        if let readError { throw readError }
        return readInvitation?(url, claim) ?? ShareInvitation(shareURL: url, claim: claim, groupName: nil, sharedBy: nil)
    }

    var acceptError: (any Error)?
    var sharedInviteOnly = false
    func isSharedInviteOnly(group: GroupID) async throws -> Bool { sharedInviteOnly }

    func accept(_ invitation: ShareInvitation) async throws {
        if let acceptError { throw acceptError }
        accepted.append(invitation)
    }

    func leave(group: GroupID) async throws {
        left.append(group)
    }

    var sharedByMe = false
    func isSharedByMe(group: GroupID) async -> Bool { sharedByMe }

    var groupsSharedWithMe: Set<GroupID> = []
    var groupsSharedByMe: Set<GroupID> = []
}

final class FakeAccountProbe: AccountProbe {
    private let state: Mutex<AccountAvailability>
    private let asked = Mutex<[String]>([])

    init(_ availability: AccountAvailability) {
        state = Mutex(availability)
    }

    func set(_ availability: AccountAvailability) {
        state.withLock { $0 = availability }
    }

    var requests: [String] { asked.withLock { $0 } }

    func availability(containerIdentifier: String) async -> AccountAvailability {
        asked.withLock { $0.append(containerIdentifier) }
        return state.withLock { $0 }
    }
}

extension Entitlements {
    static func cloudKit(_ containers: String...) -> Entitlements {
        Entitlements(values: [
            "com.apple.developer.icloud-container-identifiers": .strings(containers),
            "com.apple.developer.icloud-services": .strings(["CloudKit"]),
        ])
    }
}

extension SyncEnvironment {
    /// A signed device build with an iCloud account, the one case that may use CloudKit.
    static func signedDevice(
        entitlements: Entitlements = .cloudKit("iCloud.com.example.app"), hasIdentityToken: Bool = true
    ) -> SyncEnvironment {
        SyncEnvironment(
            isSimulator: false, isPreview: false, isTesting: false,
            entitlements: entitlements, hasIdentityToken: hasIdentityToken
        )
    }
}

/// Waits until the condition holds, for tests of code that reacts on another task. It returns as soon as
/// the condition holds, so the limit only matters when something is wrong: it is generous because a busy CI
/// machine can take more than ten seconds to start low priority work that takes milliseconds locally.
@MainActor
func eventually(timeout: Duration = .seconds(60), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
