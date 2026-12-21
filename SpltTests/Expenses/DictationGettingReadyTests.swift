import Foundation
import Testing
@testable import Splt

@MainActor
@Suite("Dictation getting ready")
struct DictationGettingReadyTests {
    /// Listens until stopped. Unless it `goesLive`, the microphone never comes on, as while the speech
    /// model downloads.
    private actor Microphone: Dictating {
        let goesLive: Bool
        private var continuation: AsyncStream<DictationEvent>.Continuation?
        init(goesLive: Bool) {
            self.goesLive = goesLive
        }
        func requestPermission() async -> DictationPermission { .granted }
        func start(locale: Locale) async -> AsyncStream<DictationEvent> {
            let (stream, continuation) = AsyncStream<DictationEvent>.makeStream()
            self.continuation = continuation
            if goesLive { continuation.yield(.listening) }
            return stream
        }
        func stop() async {
            continuation?.finish()
            continuation = nil
        }
    }

    /// Waits up to two seconds for `condition`, however busy the machine is.
    private func wait(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func aSlowStartSaysItIsGettingReadyOnlyAfterAWhile() async {
        let controller = DictationController(service: Microphone(goesLive: false), slowAfter: .milliseconds(50))
        controller.toggle(locale: Locale(identifier: "en_US"), update: { _ in }, finished: {})
        // the spinner shows at once, the line not yet
        #expect(controller.isPreparing)
        #expect(!controller.isSlowToStart)
        await wait { controller.isSlowToStart }
        #expect(controller.isSlowToStart)

        controller.cancel()
        await wait { !controller.isActive }
        #expect(!controller.isActive)
        #expect(!controller.isSlowToStart)
    }

    @Test func aQuickStartNeverShowsTheLine() async throws {
        let controller = DictationController(service: Microphone(goesLive: true), slowAfter: .milliseconds(50))
        controller.toggle(locale: Locale(identifier: "en_US"), update: { _ in }, finished: {})
        await wait { controller.isListening }
        #expect(controller.isListening)
        // well past the wait: the microphone came on first, so the line never shows
        try await Task.sleep(for: .milliseconds(200))
        #expect(!controller.isSlowToStart)

        controller.cancel()
        await wait { !controller.isActive }
        #expect(!controller.isActive)
    }
}
