import AVFoundation
import NaturalLanguage
import Observation
import PerlaKit
import Speech

/// Voice in a chat with a bot: where voice notes are kept on this phone, turning one into words
/// (on the phone, with Apple's speech model), and reading a bot's answers aloud with the system's voice.
@MainActor
final class BotVoice: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = BotVoice()
    /// Read a bot's answers aloud while its chat is open.
    static let speaksKey = "botSpeaksReplies"

    // MARK: Voice notes

    private nonisolated static let folder: URL = {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("bot-voice")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// Where a message's voice note is, or would be, on this phone.
    nonisolated static func file(_ message: String) -> URL {
        folder.appendingPathComponent("\(message).aac")
    }

    /// Where a message's picture is, or would be, on this phone.
    nonisolated static func picture(_ message: String, _ kind: String) -> URL {
        folder.appendingPathComponent("\(message).\(kind.filter { $0.isLetter || $0.isNumber })")
    }

    /// The note's shape, when this phone has drawn or read it before.
    static func savedShape(_ message: String) -> [CGFloat]? {
        (try? Data(contentsOf: folder.appendingPathComponent("\(message).json")))
            .flatMap { try? JSONDecoder().decode([CGFloat].self, from: $0) }
    }

    static func keepShape(_ levels: [CGFloat], as message: String) {
        try? JSONEncoder().encode(levels).write(to: folder.appendingPathComponent("\(message).json"))
    }

    /// A note's shape read from its sound: how loud each stretch of it is, 0 to 1, on the scale a
    /// recording is drawn with. This is what gives a bot's voice message, or a note from another
    /// device, its real shape. Nil when the file can't be read as sound.
    nonisolated static func shape(of url: URL, bars: Int = 64) -> [CGFloat]? {
        guard let file = opened(url), file.length > 0 else { return nil }
        let total = Int(file.length)
        let chunk: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return nil }
        var sums = [Float](repeating: 0, count: bars)
        var counts = [Int](repeating: 0, count: bars)
        var position = 0
        // A stretch at a time, so a long message doesn't sit in memory whole.
        while position < total {
            guard (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0,
                  let channel = buffer.floatChannelData?[0] else { break }
            let frames = Int(buffer.frameLength)
            for frame in 0..<frames {
                let bar = min((position + frame) * bars / total, bars - 1)
                sums[bar] += channel[frame] * channel[frame]
                counts[bar] += 1
            }
            position += frames
        }
        guard position > 0 else { return nil }
        return (0..<bars).map { bar in
            guard counts[bar] > 0 else { return 0.05 }
            // Decibels below full scale, where -50 is as good as silence: as the recorder measures.
            let decibels = 20 * log10(max((sums[bar] / Float(counts[bar])).squareRoot(), 0.000_01))
            return CGFloat(min(max((decibels + 50) / 50, 0.05), 1))
        }
    }

    /// The file as sound. Its name doesn't always say what's inside (a bot's voice is kept under a
    /// recording's name), so it's tried under the other names it could have.
    private nonisolated static func opened(_ url: URL) -> AVAudioFile? {
        if let file = try? AVAudioFile(forReading: url) { return file }
        for kind in ["mp3", "wav", "m4a"] {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(kind)")
            guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { continue }
            // Open, it stays readable after its name is gone.
            defer { try? FileManager.default.removeItem(at: copy) }
            if let file = try? AVAudioFile(forReading: copy) { return file }
        }
        return nil
    }

    /// Where a bot's message, said in a voice, is kept on this phone.
    nonisolated static func spoken(_ message: String, in voice: BotVoiceChoice) -> URL {
        let name = "\(message)-\(voice.provider)-\(voice.id)".filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return folder.appendingPathComponent("\(name).mp3")
    }

    /// Keeps a recording just sent under its message, so it plays without asking the Mac.
    static func keep(_ recording: URL, samples: [CGFloat], as message: String) {
        try? FileManager.default.removeItem(at: file(message))
        try? FileManager.default.copyItem(at: recording, to: file(message))
        keepShape(samples, as: message)
    }

    /// What was said in a recording, in the phone's language. Nothing leaves the device.
    static func transcribe(_ url: URL) async throws -> String {
        let speech = await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) } }
        guard speech == .authorized else { throw AgentFailure("Perla can't use speech recognition. Allow it in Settings.") }
        let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en-US")
        let transcriber = DictationTranscriber(locale: locale, preset: .longDictation)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // The recognizer takes sound in a format of its own, not the recording's, so the file is
        // read and converted first. Handed the file as it is, it refuses it.
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw AgentFailure("This phone can't write down speech in its language.")
        }
        let sound = try converted(url, to: format)
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        input.yield(AnalyzerInput(buffer: sound))
        input.finish()
        async let words = transcriber.results.reduce(into: "") { text, result in text += String(result.text.characters) }
        if let last = try await analyzer.analyzeSequence(stream) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await words.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A recording's whole sound in another format.
    private nonisolated static func converted(_ url: URL, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let unreadable = AgentFailure("That recording couldn't be read.")
        guard file.length > 0, let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw unreadable }
        try file.read(into: source)
        if source.format == format { return source }
        let capacity = AVAudioFrameCount((Double(source.frameLength) * format.sampleRate / source.format.sampleRate).rounded(.up)) + 4096
        guard let converter = AVAudioConverter(from: source.format, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw unreadable }
        var supplied = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return source
        }
        if let failure { throw failure }
        guard output.frameLength > 0 else { throw unreadable }
        return output
    }

    // MARK: Reading aloud

    private let synthesizer = AVSpeechSynthesizer()
    /// A bot's own voice, playing now.
    private var player: AVAudioPlayer?
    /// What's being fetched to say. A newer request replaces it.
    private var saying: Task<Void, Never>?

    override private init() {
        super.init()
        synthesizer.delegate = self
    }

    /// A bot's message arrived in the chat on screen.
    func heard(_ message: BotMessage, in bots: MacBots) {
        guard message.from == .bot, UserDefaults.standard.bool(forKey: Self.speaksKey) else { return }
        say(message, in: bots)
    }

    /// Says a bot's message: its voice message as it was sent, else in the bot's own voice when it
    /// has one, else in the phone's.
    func say(_ message: BotMessage, in bots: MacBots) {
        stop()
        if message.voice != nil {
            saying = Task {
                // The recording the Mac keeps beside the message, played where its bubble shows it playing.
                if let url = await bots.voice(message), !Task.isCancelled, BotAudioPlayer.shared.start(message.id, at: url) { return }
                guard !Task.isCancelled else { return }
                speak(message.text)
            }
            return
        }
        guard let voice = bots.bot(message.bot)?.voice else { return speak(message.text) }
        saying = Task {
            do {
                let audio = try await bots.speech(message, in: voice)
                guard !Task.isCancelled else { return }
                try play(audio)
            } catch {
                // The provider or the Mac couldn't be reached: the words still get said.
                guard !Task.isCancelled else { return }
                speak(message.text)
            }
        }
    }

    /// Plays audio a provider made, such as a voice's sample.
    func play(_ audio: Data) throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? session.setActive(true)
        let player = try AVAudioPlayer(data: audio)
        player.play()
        self.player = player
    }

    /// Reads text aloud in a voice for the language it's written in.
    func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        if let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue {
            let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
            // The best one installed: premium, then enhanced, then the one it comes with.
            utterance.voice = voices.max { $0.quality.rawValue < $1.quality.rawValue }
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? session.setActive(true)
        synthesizer.speak(utterance)
    }

    /// Stops what's being read aloud. A voice note playing in its bubble is the player's to stop.
    func stop() {
        saying?.cancel()
        saying = nil
        player?.stop()
        player = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !synthesizer.isSpeaking { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
    }
}

/// Recording a voice note for a bot, as Messages records one: it starts at once, stopping it leaves
/// the recording to listen to, add to, send or drop, and its loudness along the way draws its shape.
@MainActor
@Observable
final class BotRecorder {
    enum Phase {
        case idle
        case recording
        /// Stopped, with a recording to listen to, add to, send or drop.
        case review
    }

    private(set) var phase = Phase.idle
    /// How long the recording is, what was recorded before an addition included.
    private(set) var seconds: Double = 0
    /// How loud it was, a sample every few hundredths of a second, each 0 to 1.
    private(set) var samples: [CGFloat] = []
    /// The recording, once it's stopped.
    private(set) var take: URL?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var meter: Task<Void, Never>?
    /// The recording's length and shape before the part being added now.
    @ObservationIgnored private var kept: (seconds: Double, samples: Int) = (0, 0)

    /// The recording's shape in about sixty bars.
    var shape: [CGFloat] {
        let all = samples
        let bars = 64
        guard all.count > bars else { return all }
        return (0..<bars).map { bar in
            all[(bar * all.count / bars)..<max((bar + 1) * all.count / bars, bar * all.count / bars + 1)].max() ?? 0.05
        }
    }

    /// Starts recording, or adds to the recording that was stopped.
    func start() async throws {
        guard phase != .recording else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw AgentFailure("Perla can't use the microphone. Allow it in Settings.")
        }
        guard phase != .recording else { return }
        BotVoice.shared.stop()
        BotAudioPlayer.shared.stop()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        // Clear enough for the phone to make out the words, small enough to send.
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ])
        recorder.isMeteringEnabled = true
        guard recorder.record() else { throw AgentFailure("The recording couldn't start.") }
        self.recorder = recorder
        if take == nil {
            samples = []
            seconds = 0
        }
        kept = (seconds, samples.count)
        phase = .recording
        meter = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, let recorder = self.recorder, recorder.isRecording else { return }
                recorder.updateMeters()
                // Decibels below full scale, where -50 is as good as silence.
                let level = (recorder.averagePower(forChannel: 0) + 50) / 50
                self.samples.append(CGFloat(min(max(level, 0.05), 1)))
                self.seconds = self.kept.seconds + recorder.currentTime
            }
        }
    }

    /// Stops recording and keeps what was said, to listen to before it's sent.
    func stop() async {
        guard phase == .recording, let recorder else { return }
        let length = recorder.currentTime
        recorder.stop()
        let part = recorder.url
        meter?.cancel()
        meter = nil
        self.recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if let before = take {
            // Added to what was there; too short to be meant, it's left as it was.
            if length >= 0.3, let whole = await Self.joined(before, part) {
                try? FileManager.default.removeItem(at: before)
                take = whole
                seconds = kept.seconds + length
            } else {
                seconds = kept.seconds
                samples = Array(samples.prefix(kept.samples))
            }
            try? FileManager.default.removeItem(at: part)
            phase = .review
        } else if length >= 0.4 {
            take = part
            seconds = length
            phase = .review
        } else {
            try? FileManager.default.removeItem(at: part)
            reset()
        }
    }

    /// Ends the recording to send it: the file, how long it is, and its shape. The file is then the caller's.
    func finish() async -> (url: URL, seconds: Double, samples: [CGFloat])? {
        if phase == .recording { await stop() }
        guard phase == .review, let take else { return nil }
        let note = (take, seconds, shape)
        reset()
        return note
    }

    /// Drops the recording.
    func cancel() {
        if let recorder {
            recorder.stop()
            recorder.deleteRecording()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        if let take { try? FileManager.default.removeItem(at: take) }
        reset()
    }

    private func reset() {
        meter?.cancel()
        meter = nil
        recorder = nil
        take = nil
        samples = []
        seconds = 0
        kept = (0, 0)
        phase = .idle
    }

    /// Two recordings as one, the second after the first.
    private nonisolated static func joined(_ first: URL, _ second: URL) async -> URL? {
        let whole = AVMutableComposition()
        guard let track = whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        do {
            var end = CMTime.zero
            for url in [first, second] {
                let part = AVURLAsset(url: url)
                guard let sound = try await part.loadTracks(withMediaType: .audio).first else { return nil }
                let length = try await part.load(.duration)
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sound, at: end)
                end = end + length
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
            guard let export = AVAssetExportSession(asset: whole, presetName: AVAssetExportPresetAppleM4A) else { return nil }
            try await export.export(to: url, as: .m4a)
            return url
        } catch {
            return nil
        }
    }
}

/// Plays voice notes in a chat, one at a time: paused and picked up again, moved along by a finger
/// on its shape, at the speed chosen, and says how far along it is.
@MainActor
@Observable
final class BotAudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = BotAudioPlayer()
    /// The speeds Messages offers for an audio message.
    static let rates: [Float] = [1, 1.25, 1.5, 2]

    /// The message whose note is loaded: playing, or paused part way.
    private(set) var current: String?
    private(set) var isPlaying = false
    /// How much of it has played, 0 to 1, and how far in that is in seconds.
    private(set) var progress: Double = 0
    private(set) var time: Double = 0
    /// How fast notes play.
    var rate: Float = 1 {
        didSet { player?.rate = rate }
    }

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// Plays a message's note, or pauses it when it's the one playing.
    func toggle(_ message: String, at url: URL) {
        if current == message, let player {
            if player.isPlaying { pause() } else { play() }
            return
        }
        guard load(message, at: url) else { return }
        play()
    }

    /// Plays a message's note from its start, as when an answer is read aloud.
    func start(_ message: String, at url: URL) -> Bool {
        guard load(message, at: url) else { return false }
        play()
        return true
    }

    /// Moves to a place in a message's note, 0 to 1, as a finger drags along its shape.
    func seek(_ message: String, at url: URL, to place: Double) {
        if current != message, !load(message, at: url) { return }
        guard let player else { return }
        player.currentTime = player.duration * min(max(place, 0), 0.995)
        mark()
    }

    /// Plays on from where a finger left it.
    func resume(_ message: String) {
        if current == message, !isPlaying { play() }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        player?.stop()
        player = nil
        current = nil
        isPlaying = false
        progress = 0
        time = 0
    }

    private func load(_ message: String, at url: URL) -> Bool {
        stop()
        BotVoice.shared.stop()
        // From its bytes: the file's name doesn't always say what's inside.
        guard let data = try? Data(contentsOf: url), let player = try? AVAudioPlayer(data: data) else { return false }
        player.delegate = self
        player.enableRate = true
        player.prepareToPlay()
        self.player = player
        current = message
        return true
    }

    private func play() {
        guard let player else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        player.rate = rate
        player.play()
        isPlaying = true
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                self.mark()
            }
        }
    }

    private func pause() {
        ticker?.cancel()
        ticker = nil
        player?.pause()
        isPlaying = false
        mark()
    }

    private func mark() {
        guard let player, player.duration > 0 else { return }
        time = player.currentTime
        progress = player.currentTime / player.duration
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
