import CoreSpotlight
import Foundation
import SpltCore
import Synchronization
import Testing
@testable import Splt

private final class CountingIndex: GroupSearchIndex, Sendable {
    private let count = Mutex(0)
    var writes: Int { count.withLock { $0 } }

    func replaceAll(with items: [CSSearchableItem]) async throws {
        count.withLock { $0 += 1 }
    }
}

@Suite("Spotlight updates")
struct GroupIndexerCancelTests {
    /// Turning on the Face ID lock replaces a running update with one that clears the index. The first one must
    /// not write its names after that.
    @Test func anUpdateThatWasReplacedNeverReachesTheIndex() async {
        let index = CountingIndex()
        let trip = SplitGroup(name: "Trip", currencyCode: "EUR")
        let replaced = Task { () -> Int in
            while !Task.isCancelled { await Task.yield() }
            return await GroupIndexer(index: index).update(groups: [trip], people: [:])
        }
        replaced.cancel()
        #expect(await replaced.value == 0)
        #expect(index.writes == 0)

        #expect(await GroupIndexer(index: index).update(groups: [trip], people: [:]) == 1)
        #expect(index.writes == 1)
    }
}
