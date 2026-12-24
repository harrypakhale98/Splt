import Foundation
import Synchronization
import Testing
@testable import Splt

@MainActor
@Suite("Notification removals")
struct NotificationRemovalsTests {
    @Test func removalsLandInOrderOffTheMainThread() async {
        let calls = Mutex<[String]>([])
        let onMain = Mutex<[Bool]>([])
        let removals = NotificationRemovals(
            removePending: { identifiers in
                calls.withLock { $0.append("pending " + identifiers.joined()) }
                onMain.withLock { $0.append(Thread.isMainThread) }
            },
            removeDelivered: { identifiers in
                calls.withLock { $0.append("delivered " + identifiers.joined()) }
                onMain.withLock { $0.append(Thread.isMainThread) }
            }
        )
        removals.start(pending: ["a"], delivered: ["b"])
        removals.start()
        await removals.finish(pending: ["c"])
        #expect(calls.withLock { $0 } == ["pending a", "delivered b", "pending c"])
        #expect(onMain.withLock { $0 } == [false, false, false])
    }
}
