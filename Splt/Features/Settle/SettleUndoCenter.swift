import Observation
import SwiftUI
import UIKit

/// Holds the payment that was just recorded so a banner can offer to undo it for a few seconds.
/// The activity feed offers the same undo later.
@MainActor
@Observable
final class SettleUndoCenter {
    enum Banner: Equatable {
        case recorded(SettleReceipt)
        case undone(String)

        var message: String {
            switch self {
            case .recorded(let receipt): receipt.message
            case .undone(let text): text
            }
        }

        /// Only a banner with Undo on it waits for VoiceOver. What Undo did is said aloud, and goes on time.
        var offersUndo: Bool {
            if case .recorded = self { true } else { false }
        }
    }

    private(set) var banner: Banner?

    @ObservationIgnored private let timeout: UndoTimeout
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    init(
        visibleFor: Duration = SettleTiming.banner,
        voiceOverIsRunning: @escaping UndoTimeout.VoiceOverCheck = UndoTimeout.systemVoiceOver,
        voiceOverChanges: @escaping UndoTimeout.VoiceOverChanges = UndoTimeout.systemVoiceOverChanges
    ) {
        timeout = UndoTimeout(visibleFor: visibleFor, voiceOverIsRunning: voiceOverIsRunning, voiceOverChanges: voiceOverChanges)
    }

    func show(_ receipt: SettleReceipt) {
        present(.recorded(receipt))
    }

    /// Reverses the recorded payments and says so. Returns false if nothing was showing.
    @discardableResult
    func undo(using payments: any PaymentRepository) -> Bool {
        guard case .recorded(let receipt) = banner else { return false }
        var failed = false
        for id in receipt.paymentIDs {
            do { try payments.undo(id: id) } catch { failed = true }
        }
        present(.undone(Self.undoneMessage(count: receipt.paymentIDs.count, failed: failed)))
        return !failed
    }

    private static func undoneMessage(count: Int, failed: Bool) -> String {
        guard count > 1 else {
            return failed ? String(localized: "Couldn't undo the payment") : String(localized: "Payment undone")
        }
        return failed ? String(localized: "Couldn't undo all the payments") : String(localized: "\(count) payments undone")
    }

    func dismiss() {
        hideTask?.cancel()
        banner = nil
    }

    private func present(_ banner: Banner) {
        hideTask?.cancel()
        self.banner = banner
        AccessibilityNotification.Announcement(banner.message).post()
        hideTask = timeout.start(waitsForVoiceOver: banner.offersUndo) { [weak self] in self?.banner = nil }
    }
}

extension EnvironmentValues {
    /// Set once by the app root. Nil in a bare preview, where nothing offers an undo.
    @Entry var settleUndo: SettleUndoCenter?
}

/// How long the calm moments last. UI tests pass `-slowfeedback` so a slow machine cannot miss them.
enum SettleTiming {
    #if DEBUG
    private static let slow = ProcessInfo.processInfo.arguments.contains("-slowfeedback")
    #else
    private static let slow = false
    #endif

    /// The settled sheet, before it closes by itself. Nothing on it needs to be caught by a test,
    /// since the undo banner that follows lasts.
    static let confirmation: Duration = slow ? .seconds(3) : .seconds(2)
    /// The undo banner.
    static let banner: Duration = slow ? .seconds(120) : .seconds(8)
}

/// When an Undo line goes by itself, for Settle Up's banner and the To Split line alike: once its time is
/// up, unless VoiceOver is on. Then it stays until the next settle or swipe takes its place, Splt goes to
/// the background, or VoiceOver goes off, which gives it its time again: a timer would take it away before
/// VoiceOver gets to it.
struct UndoTimeout {
    typealias VoiceOverCheck = @MainActor @Sendable () -> Bool
    /// A new stream of VoiceOver going on or off, for each line that waits.
    typealias VoiceOverChanges = @MainActor @Sendable () -> AsyncStream<Void>

    static let systemVoiceOver: VoiceOverCheck = { UIAccessibility.isVoiceOverRunning }

    static let systemVoiceOverChanges: VoiceOverChanges = {
        AsyncStream { continuation in
            let observer = Observer(NotificationCenter.default.addObserver(
                forName: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil, queue: nil
            ) { _ in continuation.yield() })
            continuation.onTermination = { _ in observer.remove() }
        }
    }

    var visibleFor: Duration
    /// Asked when the time is up, so VoiceOver turned on in the meantime counts too.
    var voiceOverIsRunning: VoiceOverCheck
    var voiceOverChanges: VoiceOverChanges = UndoTimeout.systemVoiceOverChanges

    /// Runs `hide` once the time is up, unless it `waitsForVoiceOver` and VoiceOver is on by then. Cancel
    /// the task to keep the line.
    @MainActor
    func start(waitsForVoiceOver: Bool = true, hiding hide: @escaping @MainActor @Sendable () -> Void) -> Task<Void, Never> {
        Task { [visibleFor, voiceOverIsRunning, voiceOverChanges] in
            // listening from the start, so VoiceOver going off during the wait isn't missed
            let changes = voiceOverChanges()
            try? await Task.sleep(for: visibleFor)
            guard !Task.isCancelled else { return }
            guard waitsForVoiceOver, voiceOverIsRunning() else {
                hide()
                return
            }
            // once VoiceOver goes off, the line gets its time again, then goes unless it came back on
            for await _ in changes where !voiceOverIsRunning() {
                try? await Task.sleep(for: visibleFor)
                guard !Task.isCancelled else { return }
                if !voiceOverIsRunning() {
                    hide()
                    return
                }
            }
        }
    }

    /// Removes a notification observer when the stream it feeds ends.
    private final class Observer: @unchecked Sendable {
        private let token: any NSObjectProtocol
        init(_ token: any NSObjectProtocol) { self.token = token }
        func remove() { NotificationCenter.default.removeObserver(token) }
    }
}
