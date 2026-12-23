import Foundation
import SpltCore
import Synchronization

/// Remembers each group's ledger so a save only recomputes the group it touched.
///
/// Every write that can change a group's balances calls `invalidate` for that group; the change
/// tracker does this for local edits, soft deletes, undo and remote changes, so nothing else
/// needs to remember. A ledger computed while a write lands is not stored, so a slow reader
/// can never put a stale answer back.
final class BalanceCache: Sendable {
    private struct State {
        var ledgers: [GroupID: Ledger] = [:]
        /// How many live expenses in each group this version can't read, so the ledger leaves out.
        var unreadable: [GroupID: Int] = [:]
        var generations: [GroupID: Int] = [:]
        var epoch = 0
    }

    private let state = Mutex(State())

    private enum Lookup<Value> {
        case hit(Value)
        case miss(generation: Int, epoch: Int)
    }

    /// The cached ledger, or the result of `compute`, which is then cached.
    func ledger(for group: GroupID, compute: () throws -> Ledger) rethrows -> Ledger {
        try value(at: \.ledgers, for: group, compute: compute)
    }

    /// The cached ledger and count of expenses the group stores but can't read, or the result of `compute`, which
    /// is then cached. Both come from one read of the rows, so the count costs nothing on top of the ledger.
    func balances(
        for group: GroupID, compute: () throws -> (ledger: Ledger, unreadable: Int)
    ) rethrows -> (ledger: Ledger, unreadable: Int) {
        let lookup = state.withLock { state -> Lookup<(ledger: Ledger, unreadable: Int)> in
            if let ledger = state.ledgers[group], let unreadable = state.unreadable[group] { return .hit((ledger, unreadable)) }
            return .miss(generation: state.generations[group, default: 0], epoch: state.epoch)
        }
        guard case .miss(let generation, let epoch) = lookup else {
            if case .hit(let value) = lookup { return value }
            return try compute()
        }
        let value = try compute()
        state.withLock { state in
            if state.generations[group, default: 0] == generation, state.epoch == epoch {
                state.ledgers[group] = value.ledger
                state.unreadable[group] = value.unreadable
            }
        }
        return value
    }

    private func value<Value: Sendable>(
        at path: WritableKeyPath<State, [GroupID: Value]>, for group: GroupID, compute: () throws -> Value
    ) rethrows -> Value {
        let lookup = state.withLock { state -> Lookup<Value> in
            if let value = state[keyPath: path][group] { return .hit(value) }
            return .miss(generation: state.generations[group, default: 0], epoch: state.epoch)
        }
        guard case .miss(let generation, let epoch) = lookup else {
            if case .hit(let value) = lookup { return value }
            return try compute()
        }
        let value = try compute()
        state.withLock { state in
            if state.generations[group, default: 0] == generation, state.epoch == epoch {
                state[keyPath: path][group] = value
            }
        }
        return value
    }

    func invalidate(_ group: GroupID) {
        state.withLock { state in
            state.ledgers[group] = nil
            state.unreadable[group] = nil
            state.generations[group, default: 0] += 1
        }
    }

    func invalidateAll() {
        state.withLock { state in
            state.ledgers = [:]
            state.unreadable = [:]
            state.epoch += 1
        }
    }

    var cachedGroupCount: Int {
        state.withLock { $0.ledgers.count }
    }

    /// Tells one state of some groups from a later one without reading the store: it is different after
    /// every write the cache was told of in any of them. Sync keeps one for the groups that stay on this
    /// phone only, so it reads them again when something in them changed and not with every batch.
    struct ChangeMark: Equatable, Sendable {
        fileprivate let epoch: Int
        fileprivate let generations: [GroupID: Int]
    }

    func changeMark(for groups: Set<GroupID>) -> ChangeMark {
        state.withLock { state -> ChangeMark in
            var generations: [GroupID: Int] = [:]
            for group in groups {
                generations[group] = state.generations[group, default: 0]
            }
            return ChangeMark(epoch: state.epoch, generations: generations)
        }
    }
}
