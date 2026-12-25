import Foundation
import Observation
import Speech

/// Starts and stops dictation for the "Describe it" field and passes the text heard so far to the form.
@MainActor
@Observable
final class DictationController {
    /// True from the tap until the microphone is on. The first time, the speech model may still be downloading.
    private(set) var isPreparing = false {
        didSet { if !isPreparing { endSlowStart() } }
    }
    /// True once getting ready has taken a while, as when the speech model downloads, so the form can say
    /// so under the spinner. A quick start shows the spinner only, so no line flashes by.
    private(set) var isSlowToStart = false
    /// True while the microphone is on.
    private(set) var isListening = false
    /// Why dictation ended without hearing anything: it could not start, or was stopped before it could listen.
    private(set) var notice: String?

    @ObservationIgnored private let service: any Dictating
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Set by `cancel()`, so the words heard so far stay but the form is not filled in.
    @ObservationIgnored private var skipsFinish = false
    @ObservationIgnored private var stopRequested = false

    @ObservationIgnored private let slowAfter: Duration
    @ObservationIgnored private var slowStart: Task<Void, Never>?

    init(service: any Dictating = DictationController.launchService, slowAfter: Duration = .seconds(1)) {
        self.service = service
        self.slowAfter = slowAfter
    }

    /// False on devices and languages without on-device dictation, where the microphone button is hidden.
    static var isSupported: Bool {
        #if DEBUG
        if SlowDictation.isAsked { return true }
        #endif
        return SpeechTranscriber.isAvailable
    }

    static var launchService: any Dictating {
        #if DEBUG
        if SlowDictation.isAsked { return SlowDictation() }
        #endif
        return SpeechDictationService()
    }

    /// True from the tap until dictation ends, getting ready or listening.
    var isActive: Bool { isPreparing || isListening }

    func toggle(locale: Locale, update: @escaping @MainActor (String) -> Void, finished: @escaping @MainActor () -> Void) {
        if isActive {
            stop()
            return
        }
        isPreparing = true
        slowStart = Task { [slowAfter] in
            try? await Task.sleep(for: slowAfter)
            guard !Task.isCancelled, isPreparing else { return }
            Motion.perform { isSlowToStart = true }
        }
        skipsFinish = false
        notice = nil
        stopRequested = false
        task = Task { [service] in
            let stream = await service.start(locale: locale)
            // a stop sent before the service started had nothing to stop, so send it again
            if stopRequested { await service.stop() }
            var wentLive = false
            var heardSomething = false
            for await event in stream {
                // words can only come once the microphone is on, so either event means it is
                if !wentLive {
                    wentLive = true
                    isPreparing = false
                    isListening = true
                }
                if case .heard(let text) = event {
                    heardSomething = true
                    // after a cancel the person is typing, so words that arrive late never land on that
                    if !skipsFinish { update(text) }
                }
            }
            isPreparing = false
            isListening = false
            if stopRequested, !wentLive, !skipsFinish {
                notice = String(localized: "Dictation stopped before it could listen. You can try again.")
            } else if !heardSomething, !stopRequested {
                notice = await service.requestPermission() == .denied
                    ? String(localized: "Microphone access is off for Splt. Turn it on in the Settings app, or type instead.")
                    : String(localized: "Dictation couldn't start. You can type instead.")
            }
            if !skipsFinish { finished() }
            skipsFinish = false
        }
    }

    private func endSlowStart() {
        slowStart?.cancel()
        slowStart = nil
        isSlowToStart = false
    }

    func stop() {
        stopRequested = true
        // stopping while getting ready: no line about getting ready now
        slowStart?.cancel()
        Task { [service] in await service.stop() }
    }

    /// Stops listening and waits for the last words and the fill they start, so Save stores all of them. Words
    /// that take longer than `limit` are left out.
    func finish(within limit: Duration = .seconds(3)) async {
        guard isActive else { return }
        stop()
        let end = ContinuousClock.now + limit
        while isActive, ContinuousClock.now < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(30))
        }
        cancel()
    }

    /// Stops listening without filling in the form, for when the person leaves the field or the screen.
    func cancel() {
        guard isActive else { return }
        skipsFinish = true
        stop()
    }
}

#if DEBUG
/// `-slowdictation`: a microphone that never comes on, as while the speech model downloads, to see the
/// form getting ready to listen. A stop ends it. Debug builds only.
private actor SlowDictation: Dictating {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-slowdictation") }

    private var continuation: AsyncStream<DictationEvent>.Continuation?

    func requestPermission() async -> DictationPermission { .granted }

    func start(locale: Locale) async -> AsyncStream<DictationEvent> {
        let (stream, continuation) = AsyncStream<DictationEvent>.makeStream()
        self.continuation = continuation
        return stream
    }

    func stop() async {
        continuation?.finish()
        continuation = nil
    }
}
#endif
