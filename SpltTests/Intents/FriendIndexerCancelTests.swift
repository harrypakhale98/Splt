import CoreSpotlight
import Foundation
import SpltCore
import Synchronization
import Testing
@testable import Splt

private final class CountingFriendIndex: FriendSearchIndex, Sendable {
    private let count = Mutex(0)
    var writes: Int { count.withLock { $0 } }

    func replaceAll(with items: [CSSearchableItem]) async throws {
        count.withLock { $0 += 1 }
    }
}

@MainActor
@Suite("Friend Spotlight updates")
struct FriendIndexerCancelTests {
    /// Turning on the Face ID lock replaces a running update with one that clears the index. The first one must
    /// not write its names after that.
    @Test func anUpdateThatWasReplacedNeverReachesTheIndex() async {
        let index = CountingFriendIndex()
        let ana = Person(name: "Ana")
        let replaced = Task { () -> Int in
            while !Task.isCancelled { await Task.yield() }
            return await FriendIndexer(index: index).update(friends: [ana], blocked: [])
        }
        replaced.cancel()
        let written = await replaced.value
        #expect(written == 0)
        #expect(index.writes == 0)

        let next = await FriendIndexer(index: index).update(friends: [ana], blocked: [])
        #expect(next == 1)
        #expect(index.writes == 1)
    }
}
