import AVFAudio
import Testing
@testable import Splt

@Suite("Dictation")
struct DictationTests {
    @Test func transcriptShowsFinishedPhrasesPlusTheLiveOne() {
        var transcript = DictationTranscript()
        transcript.apply("dinner sixty", isFinal: false)
        #expect(transcript.text == "dinner sixty")
        transcript.apply("Dinner 60 dollars", isFinal: true)
        #expect(transcript.text == "Dinner 60 dollars")
        transcript.apply("with sam", isFinal: false)
        #expect(transcript.text == "Dinner 60 dollars with sam")
        transcript.apply("with Sam and Priya", isFinal: false)
        #expect(transcript.text == "Dinner 60 dollars with Sam and Priya")
        transcript.apply("with Sam and Priya", isFinal: true)
        #expect(transcript.text == "Dinner 60 dollars with Sam and Priya")
        #expect(transcript.finalized == transcript.text)
    }

    @Test func emptySegmentsAddNoStraySpaces() {
        var transcript = DictationTranscript()
        transcript.apply("  ", isFinal: true)
        transcript.apply("hello", isFinal: false)
        #expect(transcript.text == "hello")
    }

    @Test func converterPassesMatchingFormatsThrough() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        buffer.frameLength = 160
        let converter = AudioBufferConverter(from: format, to: format)
        #expect(converter.convert(buffer) === buffer)
    }

    @Test func converterResamplesToTheAnalyzerFormat() throws {
        let input = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let output = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4800))
        buffer.frameLength = 4800
        let converted = try #require(AudioBufferConverter(from: input, to: output).convert(buffer))
        #expect(converted.format.sampleRate == 16_000)
        #expect(converted.frameLength > 1000 && converted.frameLength <= 1700)
    }

    @Test func anEmptyMicrophoneFormatIsNeverTapped() throws {
        let microphone = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        #expect(SpeechDictationService.canRecord(from: microphone))
        // what the input node reports before the session allows recording, or with no microphone
        let empty = AVAudioFormat()
        #expect(!SpeechDictationService.canRecord(from: empty))
    }

    @Test func stoppingWithNothingRunningReturnsAtOnce() async {
        let service = SpeechDictationService()
        await service.stop()
        await service.stop()
    }

    @Test func permissionIsNeverGrantedWithoutAUsageDescription() async {
        let hasDescription = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
        guard !hasDescription else { return }
        #expect(await SpeechDictationService().requestPermission() == .unavailable)
    }

    private actor FakeDictation: Dictating {
        let permission: DictationPermission
        let heard: [String]
        init(permission: DictationPermission, heard: [String] = []) {
            self.permission = permission
            self.heard = heard
        }
        func requestPermission() async -> DictationPermission { permission }
        /// Hears the words, if any, once the microphone is on. With none, it never came on.
        func start(locale: Locale) async -> AsyncStream<DictationEvent> {
            let words = heard
            return AsyncStream { continuation in
                if !words.isEmpty { continuation.yield(.listening) }
                words.forEach { continuation.yield(.heard($0)) }
                continuation.finish()
            }
        }
        func stop() async {}
    }

    @MainActor
    private func run(_ controller: DictationController) async -> [String] {
        var updates: [String] = []
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            controller.toggle(locale: Locale(identifier: "en_US"), update: { updates.append($0) }, finished: { done.resume() })
        }
        return updates
    }

    @MainActor
    @Test func aDeniedMicrophoneIsExplained() async {
        let controller = DictationController(service: FakeDictation(permission: .denied))
        #expect(await run(controller).isEmpty)
        #expect(controller.notice?.contains("Settings") == true)
        #expect(!controller.isListening)
    }

    @MainActor
    @Test func dictationThatCannotStartIsExplained() async {
        let controller = DictationController(service: FakeDictation(permission: .granted))
        _ = await run(controller)
        #expect(controller.notice?.contains("could not start") == true)
    }

    /// Listens until stopped, like the real service. A stop that comes before the start stops nothing. Unless it
    /// `goesLive`, the microphone never comes on, as while the speech model downloads.
    private actor ListeningDictation: Dictating {
        let goesLive: Bool
        private var continuation: AsyncStream<DictationEvent>.Continuation?
        init(goesLive: Bool = false) {
            self.goesLive = goesLive
        }
        func requestPermission() async -> DictationPermission { .granted }
        func start(locale: Locale) async -> AsyncStream<DictationEvent> {
            let (stream, continuation) = AsyncStream<DictationEvent>.makeStream()
            self.continuation = continuation
            if goesLive {
                continuation.yield(.listening)
                continuation.yield(.heard("dinner"))
            }
            return stream
        }
        func stop() async {
            continuation?.finish()
            continuation = nil
        }
    }

    @MainActor
    @Test func aStopTappedRightAwayStillEndsDictation() async {
        let controller = DictationController(service: ListeningDictation())
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            controller.toggle(locale: Locale(identifier: "en_US"), update: { _ in }, finished: { done.resume() })
            controller.stop()
        }
        #expect(!controller.isActive)
        // the microphone never came on, so the person is told why nothing was heard
        #expect(controller.notice == "Dictation stopped before it could listen. You can try again.")
    }

    @MainActor
    @Test func theStopButtonWaitsForTheMicrophone() async {
        let controller = DictationController(service: ListeningDictation(goesLive: true))
        var listeningWhenHeard = false
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            controller.toggle(locale: Locale(identifier: "en_US"), update: { _ in
                listeningWhenHeard = controller.isListening && !controller.isPreparing
                controller.stop()
            }, finished: { done.resume() })
            // getting ready, not listening, until the service says the microphone is on
            #expect(controller.isPreparing)
            #expect(!controller.isListening)
            #expect(controller.isActive)
        }
        #expect(listeningWhenHeard)
        #expect(!controller.isActive)
        // stopped after the microphone came on: nothing to explain
        #expect(controller.notice == nil)
    }

    @MainActor
    @Test func leavingWhileGettingReadySaysNothing() async {
        let controller = DictationController(service: ListeningDictation())
        var finished = false
        controller.toggle(locale: Locale(identifier: "en_US"), update: { _ in }, finished: { finished = true })
        #expect(controller.isPreparing)
        controller.cancel()
        while controller.isActive { await Task.yield() }
        #expect(!finished)
        #expect(controller.notice == nil)
    }

    @MainActor
    @Test func dictationThatHeardWordsSaysNothing() async {
        let controller = DictationController(service: FakeDictation(permission: .granted, heard: ["dinner"]))
        #expect(await run(controller) == ["dinner"])
        #expect(controller.notice == nil)
    }
}
