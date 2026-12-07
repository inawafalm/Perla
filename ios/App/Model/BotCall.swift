import AudioToolbox
import AVFoundation
import Observation
import PerlaKit

/// A live call with a bot, on this phone: the microphone's sound out to the Mac, the bot's voice
/// back in. The Mac holds the line to the voice model; this is the handset.
@MainActor
@Observable
final class BotCall {
    static let shared = BotCall()

    enum State: Equatable {
        case idle
        /// A bot is calling: pick up or decline.
        case ringing
        case connecting
        case live
        /// Over, with why when you didn't hang up.
        case ended(String?)
    }

    private(set) var state = State.idle
    private(set) var bot: Bot?
    /// What a bot that's calling wants to tell you.
    private(set) var about: String?
    /// The bot went to its brain for an answer, so it may be quiet for a moment.
    private(set) var isThinking = false
    /// When the call connected.
    private(set) var began: Date?
    var isMuted = false
    var onSpeaker = true { didSet { useSpeaker() } }

    /// The call screen is up: from the moment you call until you've seen why it ended.
    var isShown: Bool { state != .idle }

    @ObservationIgnored private weak var mac: AppModel?
    /// Buzzes while a bot rings.
    @ObservationIgnored private var buzzing: Task<Void, Never>?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var player: AVAudioPlayerNode?
    /// Watches for the sound hardware changing under the engine.
    @ObservationIgnored private var changes: NSObjectProtocol?
    /// As the sound travels: 16-bit, one channel, 24 kHz.
    @ObservationIgnored private let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(CallAudio.rate), channels: 1, interleaved: true)!
    /// As the player takes it.
    @ObservationIgnored private let playing = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(CallAudio.rate), channels: 1, interleaved: false)!

    // MARK: Calling and hanging up

    func start(_ bot: Bot, on mac: AppModel) async {
        guard state == .idle else { return }
        self.bot = bot
        self.mac = mac
        state = .connecting
        isThinking = false
        isMuted = false
        began = nil
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw AgentFailure("Perla can't use the microphone. Allow it in Settings.")
            }
            BotVoice.shared.stop()
            BotAudioPlayer.shared.stop()
            try startSound()
            _ = try await mac.connection.request(.callStart(bot: bot.id), timeout: 20)
        } catch {
            stopSound()
            state = .ended(error.localizedDescription)
        }
    }

    func hangUp() {
        mac?.connection.notify(.callEnd)
        stopSound()
        state = .idle
    }

    // MARK: A bot calling you

    /// From the Mac: a bot is ringing, or stopped.
    func handle(_ ring: Ring, from mac: AppModel) {
        if ring.isRinging {
            // One call at a time: a second caller rings out and leaves its message.
            guard state == .idle else { return }
            bot = mac.bots.bot(ring.bot) ?? Bot(id: ring.bot, name: ring.name, about: "", brain: "", watches: false, folder: "")
            self.mac = mac
            about = ring.text
            isThinking = false
            began = nil
            state = .ringing
            buzzing = Task { [weak self] in
                while !Task.isCancelled, self?.state == .ringing {
                    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                    try? await Task.sleep(for: .seconds(1.6))
                }
            }
            Notifier.shared.botCalling(ring, on: mac)
        } else if state == .ringing, mac === self.mac, ring.bot == bot?.id {
            // Rung out, or picked up on another device.
            stopRinging()
            state = .idle
        }
    }

    private func stopRinging() {
        buzzing?.cancel()
        buzzing = nil
        about = nil
    }

    /// You picked up: the call starts, and the bot says what it called about.
    func accept() async {
        guard state == .ringing, let bot, let mac else { return }
        stopRinging()
        state = .connecting
        isMuted = false
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw AgentFailure("Perla can't use the microphone. Allow it in Settings.")
            }
            BotVoice.shared.stop()
            BotAudioPlayer.shared.stop()
            try startSound()
            _ = try await mac.connection.request(.ringAnswer(bot: bot.id, accept: true), timeout: 20)
        } catch {
            stopSound()
            state = .ended(error.localizedDescription)
        }
    }

    /// You declined: what it wanted to say is left as a message.
    func decline() {
        guard state == .ringing, let bot else { return }
        mac?.connection.notify(.ringAnswer(bot: bot.id, accept: false))
        stopRinging()
        state = .idle
    }

    /// You've read why it ended.
    func dismiss() {
        if case .ended = state { state = .idle }
    }

    /// From the Mac: the call connected, its bot went to think, or it ended.
    func handle(_ update: CallUpdate, from mac: AppModel) {
        guard mac === self.mac, update.bot == bot?.id, state != .idle else { return }
        switch update.state {
        case .connecting:
            break
        case .live:
            if state != .live { began = Date() }
            state = .live
            isThinking = update.isThinking
        case .ended:
            stopSound()
            // Hung up from elsewhere there's nothing to read; otherwise the reason stays up.
            state = update.reason == nil ? .idle : .ended(update.reason)
        }
    }

    /// The line to the Mac went away.
    func dropped(_ mac: AppModel) {
        guard mac === self.mac, state == .connecting || state == .live else { return }
        stopSound()
        state = .ended("The connection to \(mac.displayName) was lost.")
    }

    // MARK: Sound

    private func startSound() throws {
        let session = AVAudioSession.sharedInstance()
        // The speaker by default, as the call screen's button shows; set here so it isn't a change of route later.
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
        try session.setActive(true)
        let engine = AVAudioEngine()
        // The phone's own echo cancelling, so the bot doesn't hear itself from the speaker.
        try? engine.inputNode.setVoiceProcessingEnabled(true)
        let player = AVAudioPlayerNode()
        engine.attach(player)
        self.engine = engine
        self.player = player
        // The engine stops itself whenever the sound hardware changes under it: turning on echo
        // cancelling, the speaker, headphones, a Bluetooth headset. Each time, it's set going again.
        changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.engine != nil else { return }
                try? self.run()
            }
        }
        onSpeaker = true
        try run()
    }

    /// Wires the microphone and the player to the engine as they are now, and starts it.
    private func run() throws {
        guard let engine, let player else { return }
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        engine.stop()
        try engine.connectNode(player, to: engine.mainMixerNode, format: playing)
        let microphone = input.outputFormat(forBus: 0)
        guard microphone.sampleRate > 0, microphone.channelCount > 0, let converter = AVAudioConverter(from: microphone, to: wire) else {
            throw AgentFailure("The microphone can't be used for a call right now.")
        }
        let wire = wire
        // About a tenth of a second at a time.
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(microphone.sampleRate / 10), format: microphone) { [weak self] buffer, _ in
            guard let samples = Self.samples(from: buffer, with: converter, as: wire) else { return }
            Task { @MainActor in self?.heard(samples) }
        }
        engine.prepare()
        try engine.start()
        try player.playAudio()
    }

    private func stopSound() {
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        engine?.inputNode.removeTap(onBus: 0)
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func useSpeaker() {
        // Only once the call's sound is going; before that the session already starts on the speaker.
        guard engine?.isRunning == true else { return }
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(onSpeaker ? .speaker : .none)
    }

    /// The microphone heard something: it goes to the Mac while the call is live and you aren't muted.
    private func heard(_ samples: Data) {
        guard state == .live, !isMuted, let mac else { return }
        mac.connection.sendTerminal(id: CallAudio.channel, bytes: samples)
    }

    /// The bot's voice, from the Mac.
    func receive(_ samples: Data, from mac: AppModel) {
        guard mac === self.mac, let player, engine?.isRunning == true, samples.count >= 2 else { return }
        let frames = samples.count / 2
        guard let buffer = AVAudioPCMBuffer(pcmFormat: playing, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        samples.withUnsafeBytes { raw in
            for index in 0..<frames {
                // Byte by byte: the data isn't promised to line up for a 16-bit read.
                let value = Int16(bitPattern: UInt16(raw[index * 2]) | UInt16(raw[index * 2 + 1]) << 8)
                channel[index] = Float(value) / 32768
            }
        }
        player.scheduleBuffer(buffer)
    }

    /// You started talking over it: what's queued to play is dropped.
    func flush(from mac: AppModel) {
        guard mac === self.mac, let player else { return }
        player.stop()
        try? player.playAudio()
    }

    /// The microphone's sound as it travels: converted, then its bytes.
    private nonisolated static func samples(from buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, as format: AVAudioFormat) -> Data? {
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
        guard error == nil, output.frameLength > 0, let channel = output.int16ChannelData?[0] else { return nil }
        return Data(bytes: channel, count: Int(output.frameLength) * 2)
    }
}
