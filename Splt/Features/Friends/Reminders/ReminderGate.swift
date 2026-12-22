/// Takes work on the scheduled reminders one piece at a time, in the order it was asked for. A sweep
/// reads what is waiting and then writes it back, so a reminder cancelled or set again halfway through
/// would otherwise be put back as it was.
@MainActor
final class ReminderGate {
    /// The one everything in the app goes through. Tests that hold work up use their own.
    static let shared = ReminderGate()

    private var last: Task<Void, Never>?

    /// Runs `work` once everything asked for earlier has finished. Work inside it must not call `run` again.
    func run<Result: Sendable>(_ work: @escaping @MainActor () async -> Result) async -> Result {
        let previous = last
        let task = Task { @MainActor in
            if let previous { await previous.value }
            return await work()
        }
        last = Task { @MainActor in _ = await task.value }
        return await task.value
    }
}
