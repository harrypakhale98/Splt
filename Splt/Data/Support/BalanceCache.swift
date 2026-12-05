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

    /// The cached count of expenses the group stores but can't read, or the result of `compute`, which is then cached.
    func unreadableCount(for group: GroupID, compute: () throws -> Int) rethrows -> Int {
        try value(at: \.unreadable, for: group, compute: compute)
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
}
