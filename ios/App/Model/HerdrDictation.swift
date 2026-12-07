import AVFoundation
import Foundation
import Observation
import Speech

/// Dictation for compose, on the phone itself with Apple's speech model (SpeechAnalyzer with a
/// DictationTranscriber, iOS 26). Nothing leaves the device; the model downloads once if needed.
@MainActor
@Observable
final class HerdrDictation {
    enum State: Equatable {
        case idle
        case preparing
        case listening
        case failed(String)
    }

    private(set) var state = State.idle
    /// What's been said so far: settled words, then the guess for the words still being spoken.
    private(set) var finished = ""
    private(set) var volatile = ""

    var transcript: String { finished + volatile }
    var isActive: Bool { state == .preparing || state == .listening }

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var input: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var results: Task<Void, Never>?

    func start() async {
        guard !isActive else { return }
        state = .preparing
        finished = ""
        volatile = ""
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw DictationError("Perla can't use the microphone. Allow it in Settings.")
            }
            let speech = await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) } }
            guard speech == .authorized else {
                throw DictationError("Perla can't use speech recognition. Allow it in Settings.")
            }
            let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en-US")
            let transcriber = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw DictationError("Dictation isn't available for this language.")
            }
            try await analyzer.prepareToAnalyze(in: format)

            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let engine = AVAudioEngine()
            let microphone = engine.inputNode.outputFormat(forBus: 0)
            guard let converter = AVAudioConverter(from: microphone, to: format) else {
                throw DictationError("The microphone's audio can't be used for dictation.")
            }
            engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: microphone) { buffer, _ in
                if let converted = Self.convert(buffer, with: converter, to: format) {
                    continuation.yield(AnalyzerInput(buffer: converted))
                }
            }
            engine.prepare()
            try engine.start()

            self.engine = engine
            self.analyzer = analyzer
            self.input = continuation
            results = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        guard let self else { return }
                        if result.isFinal {
                            self.finished += text
                            self.volatile = ""
                        } else {
                            self.volatile = text
                        }
                    }
                } catch {
                    self?.state = .failed(error.localizedDescription)
                }
            }
            try await analyzer.start(inputSequence: stream)
            state = .listening
        } catch {
            teardown()
            state = .failed((error as? DictationError)?.message ?? error.localizedDescription)
        }
    }

    /// Stops listening and settles the last words.
    func stop() async {
        guard isActive else { return }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        input?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await results?.value
        finished += volatile
        volatile = ""
        teardown()
        state = .idle
    }

    func cancel() {
        guard isActive else { return }
        let analyzer = analyzer
        teardown()
        Task { await analyzer?.cancelAndFinishNow() }
        state = .idle
    }

    private func teardown() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        input?.finish()
        input = nil
        results?.cancel()
        results = nil
        analyzer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private nonisolated static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}

private struct DictationError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
