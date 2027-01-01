import AVFoundation
import Network

/// Runs exactly TWO concurrent Gemini Live Translate sessions — one targeting
/// each side of the selected language pair, HOME and PARTNER — because the API
/// supports only one fixed target language per session.
///
/// Direction comes from which session actually translated the utterance: a
/// session translates substantially only when the input was not already its
/// own target. Detected language codes are a veto and a straggler filter, not
/// the decision — they lie often enough that trusting them directly swallowed
/// whole turns. Those decisions live in `TurnLogic` (pure, testable); this
/// class owns the audio hardware, the sessions, and the timers that decide
/// when a turn ends.
///
/// The pair is explicit and user-chosen (settings). `Lang.allCases` is the
/// settings menu, never the session set — conflating them once had the startup
/// watchdog spin up all six languages.
///
/// The model is a continuous interpreter (each session streams 24kHz audio
/// nonstop), so output PCM is held until `TurnLogic.commit` makes the
/// translator irrevocable. The app then plays only that committed session's
/// audio; the hardware voice-processing unit's echo cancellation (see
/// `startAudioIO`) stops the app from re-hearing its own output. Each
/// completed turn is reported via `onUtterance`.

/// The hardware touchpoints of the audio path, extracted so the startup
/// choreography — the order, the once-only player wiring, the rollback on a
/// partial failure — is testable without an AVAudioEngine (GitHub #16). The
/// real implementation is a mechanical pass-through; every decision stays in
/// the service.
protocol AudioGraphControlling: AnyObject {
    func activateSession() throws
    func enableVoiceProcessing() throws
    /// Attach the player node and connect it to the mixer. The service calls
    /// this at most once per engine lifetime — that guard is the service's,
    /// deliberately not the implementation's, so a test can see it.
    func wirePlayer()
    func startEngine() throws
    func inputFormat() -> AVAudioFormat
    func installTap(_ block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void)
    func removeTap()
    func startPlayback()
    func stopPlaybackAndEngine()
    func deactivateSession()
}

final class RealAudioGraph: AudioGraphControlling {
    private let engine: AVAudioEngine
    private let player: AVAudioPlayerNode
    private let playbackFormat: AVAudioFormat

    init(engine: AVAudioEngine, player: AVAudioPlayerNode, playbackFormat: AVAudioFormat) {
        self.engine = engine
        self.player = player
        self.playbackFormat = playbackFormat
    }

    func activateSession() throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
    }

    func enableVoiceProcessing() throws {
        try engine.inputNode.setVoiceProcessingEnabled(true)
    }

    func wirePlayer() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
    }

    func startEngine() throws {
        engine.prepare()
        try engine.start()
    }

    func inputFormat() -> AVAudioFormat {
        engine.inputNode.outputFormat(forBus: 0)
    }

    func installTap(_ block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil, block: block)
    }

    func removeTap() {
        engine.inputNode.removeTap(onBus: 0)
    }

    func startPlayback() {
        player.play()
    }

    func stopPlaybackAndEngine() {
        player.stop()
        engine.stop()
    }

    func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor
final class GeminiLiveTranslationService: ObservableObject {
    @Published private(set) var isRunning = false

    /// Time, and the timers armed on it. `WallClock` in the app; a test
    /// injects `ManualClock` and drives it, so the same timers the app arms
    /// fire on a virtual clock instead of the wall clock. GitHub #153.
    let clock: any TimerScheduling

    init(clock: any TimerScheduling = WallClock()) {
        self.clock = clock
    }

    /// Target languages. Raw value is the BCP-47 code sent to the API.
    typealias Lang = TurnLogic.Lang

    /// Coarse state for the UI status line and pulse.
    enum Activity { case connecting, idle, understanding, translating }
    private var currentActivity: Activity = .idle
    private var anySessionReady = false
    private var readySessions: Set<Lang> = []

    /// When each session last produced ANYTHING with content in it — a
    /// transcript either side, or an audio chunk — and when it became ready.
    ///
    /// Both sessions transcribe the same microphone, so in a healthy run both
    /// report input transcripts for every turn; only the OUTPUT is expected to
    /// be one-sided. A session that stays empty while its partner is talking
    /// is therefore not "the quiet side of the turn", it is broken.
    private var lastContentAt: [Lang: Date] = [:]
    private var readyAt: [Lang: Date] = [:]
    /// Reconnects triggered by muteness, per session. Capped: a session that
    /// comes back mute twice is telling us something a third reconnect will
    /// not fix, and a silent reconnect loop is worse than a visible failure.
    private var muteReconnects: [Lang: Int] = [:]

    /// Silence watchdog: finalizes a turn even when no translated audio ever
    /// played, so a stale `translator` can't persist into the next utterance.
    private var inputIdleTimer: (any ScheduledTimer)?
    private let inputIdleTimeout: TimeInterval = 1.6

    /// A finalize that would DROP the turn because the needed translation
    /// hasn't arrived gets deferred instead of giving up — SPEC §5.1: "keep
    /// showing live text and wait." Device log 2026-07-29 10:53: English
    /// spoken, en echo present, de translation still in flight on a starved
    /// uplink — the old code rejected at 1.6s and wiped the turn, which
    /// swallowed the bubble AND the audio.
    /// Shared with the L3 harness — see `FinalizePolicy`.
    private var finalizePolicy = FinalizePolicy()
    private var deferralTimer: (any ScheduledTimer)?

    private var sessions: [Lang: any LiveTranslationSocket] = [:]

    /// Which session instance is current, per language. Every asynchronous
    /// continuation — a session's event callback, a reconnect timer —
    /// captures the token current when it was created and checks it before
    /// acting, so anything from a stopped run or a replaced instance is
    /// dropped at the door. The rule itself lives in `SessionRegistry` so it
    /// is L1-testable without audio or network. GitHub #20.
    ///
    /// ONE deliberate exception: `.usage` frames are recorded for cost
    /// accounting BEFORE the token check in `makeSession`'s callback — and
    /// only there. Billing happened whether or not the instance is still
    /// current, and a cost tally steers no session state, so staleness
    /// protection has no business filtering it (GitHub #4). Nothing else may
    /// join that exception: every event that touches turn, direction,
    /// readiness or liveness state stays behind the token.
    private var registry = SessionRegistry()

    /// The only way sessions are constructed: mints the token and wires the
    /// event callback behind a token check. `start()` and `reconnect()` both
    /// use it, so there is no path that creates an unguarded session.
    private func makeSession(_ lang: Lang, apiKey: String) -> any LiveTranslationSocket {
        let token = registry.register(lang)
        let onEvent: (GeminiLiveSession.Event) -> Void = { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                // Cost counts no matter which run or instance the frame came
                // from: the token check exists to keep a stale event from
                // steering the CURRENT session, and billing steers nothing.
                // Usage frames in flight at a mute or a goAway renewal used
                // to be dropped here, before handle() could record them —
                // the tally only ever erred low. This is the ONE recording
                // point; handle()'s .usage case keeps only the liveness
                // bookkeeping. GitHub #4.
                if case .usage(let usage) = event {
                    CostTracker.shared.record(usage: usage)
                }
                guard self.registry.isCurrent(token, for: lang) else { return }
                self.handle(lang, event)
            }
        }
        #if DEBUG
        if let factory = sessionFactoryForTesting { return factory(lang, onEvent) }
        #endif
        return LiveSessionFactory.make(engine: engine,
                                       target: lang.rawValue,
                                       partner: activePair.subtracting([lang]).first?.rawValue ?? lang.rawValue,
                                       languageSet: Lang.allCases.map(\.rawValue),
                                       apiKey: apiKey,
                                       onEvent: onEvent)
    }
    /// The two languages this run is supposed to be running, and the ONLY
    /// ones any code here may connect. `Lang.allCases` is the settings menu
    /// (six languages), never the session set — conflating them made the
    /// startup watchdog spin up all six, which the device log caught as a
    /// turn with output from five sessions on a two-language pair.
    private var activePair: Set<Lang> = []
    /// Which vendor the sessions ride. Read when a session is BUILT — at
    /// start and at every reconnect — so it must only change while stopped:
    /// a change mid-run would give the pair two different engines after the
    /// first reconnect. `ConversationViewModel` restarts around a change.
    /// Gemini until the view model says otherwise: the service's own tests
    /// are Gemini-shaped, and the view model sets this before every start.
    var engine: TranslationEngine = .gemini
    /// Per run; reset at start, summarized at stop.
    private var audioGate = AudioGate()
    private var dead: Set<Lang> = []
    /// Per-session reconnect attempts after an error, so a transient network
    /// blip doesn't kill a language for the rest of the conversation (R7) —
    /// but a persistent failure (bad key, no network) stops retrying and
    /// stays surfaced instead of looping.
    private var retryAttempts: [Lang: Int] = [:]

    /// How many abrupt post-handshake drops this language has seen since it
    /// last connected cleanly. Indexes `dropReconnectDelays`. GitHub #3.
    private var dropBackoff: [Lang: Int] = [:]
    /// Escalating cooldown after an abrupt drop; the last value repeats
    /// forever rather than the retries stopping.
    private let dropReconnectDelays: [TimeInterval] = [1.0, 2.0, 5.0, 10.0]
    private let sessionRetryDelays: [TimeInterval] = [2.0, 5.0, 10.0]

    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()

    /// True once the player node has been attached and connected — exactly
    /// once per engine lifetime. Every start used to repeat the pair, so the
    /// watchdog's rebuild and every mute/unmute re-attached an
    /// already-attached node, which nothing documents as safe. GitHub #16.
    private var playerWired = false

    #if DEBUG
    /// Test seam (GitHub #16): stand in for the audio hardware so the startup
    /// choreography — ordering, the once-only wiring, rollback on partial
    /// failure — runs as deterministic L1 cases. `nil` (the shipping state)
    /// means the real engine.
    var audioGraphForTesting: (any AudioGraphControlling)?

    func installReplayGraph() -> DuoReplayAudioGraph {
        let graph = DuoReplayAudioGraph(output: realAudioGraph)
        audioEngine.mainMixerNode.outputVolume = 0
        audioGraphForTesting = graph
        return graph
    }

    var replayHandshakeReady: Bool { !readySessions.isEmpty }
    #endif
    private lazy var realAudioGraph = RealAudioGraph(
        engine: audioEngine, player: playerNode, playbackFormat: playbackFormat)
    private var audioGraph: any AudioGraphControlling {
        #if DEBUG
        if let graph = audioGraphForTesting { return graph }
        #endif
        return realAudioGraph
    }
    private let playbackFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
    /// Mic converter state, deliberately NOT a stored property of this
    /// `@MainActor` type. See `MicConverterBox`. GitHub #2.
    private let micConverters = MicConverterBox()
    private var tapInstalled = false
    // A live WebSocket can finish a turn with the recording hardware off.
    private(set) var inputReleased = false
    private var pendingFinish: Set<Lang> = []
    private var tailPlayer: CaptionPlayback?
    /// Which installed tap a buffer belongs to. Each install takes a new
    /// value, captured by value into that tap's block, and each teardown
    /// moves it on again; the main-actor hops drop a buffer whose value is no
    /// longer current. A buffer the render thread delivered just before its
    /// tap was removed — by a stop, or by a watchdog or echo-cancellation
    /// rebuild — is still queued when the next tap goes live, and `isRunning`
    /// alone cannot tell it from the new tap's: it used to be counted as
    /// proof the new tap works (satisfying the startup watchdog and feeding
    /// `MicLiveness`) and held or sent as the new run's audio. Main-actor
    /// state, read only in the hops; the render thread sees only the copy.
    /// Separate from the session registry's tokens (GitHub #20). GitHub #160.
    private var tapGeneration = 0

    /// Startup health, for the watchdog below.
    private var micBufferCount = 0
    private var peakMicRMS: Double = 0
    /// Mic energy floor above which the turn has plausibly heard speech.
    /// Measured on device 2026-07-29: inter-turn silence peaks 0–75, real
    /// speech 991–5263 — straggler codes during that silence once settled
    /// a turn's language before its speech even began.
    private static let micSpeechRMSFloor: Double = 400
    /// Codes may only vote once this turn has actually heard something.
    private var speechHeardThisTurn = false
    private var audioRebuilds = 0
    private var startupWatchdog: (any ScheduledTimer)?
    private var micWatchdog: (any ScheduledTimer)?
    /// The mid-run half of the mic watchdog (#129): once buffers have flowed,
    /// a stall is rebuilt and then given up on, like the startup case.
    private var micLiveness = MicLiveness()
    private var micLivenessTimer: (any ScheduledTimer)?
    private var lastMicHeartbeat = Date.distantPast
    private var secondPeakRMS: Double = 0

    /// When the server last sent ANYTHING content-bearing. Healthy sessions
    /// stream usage frames about once a second, so this staying stale while
    /// we stream speech means the uplink is starved or the server is gone —
    /// the "I spoke for nine seconds and nothing happened" failure, which
    /// used to be completely silent (R8 violation, device log 2026-07-29).
    private var lastServerEventAt = Date.distantPast
    private var reportedServerSilence = false
    private let serverSilenceLimit: TimeInterval = 6.0

    /// Called as the user's speech is transcribed, word by word, in the
    /// language being spoken — for a live "what I'm hearing" display.
    private var onPartialInput: ((String) -> Void)?
    private var onReaderDraft: ((ReaderDraft?) -> Void)?
    private var previewSource: Lang?
    /// Called once per finished spoken turn: both lines of the turn and whether
    /// the HOME language was spoken.
    private var onUtterance: ((_ original: String, _ translation: String, _ wasHome: Bool) -> Void)?
    private var onActivity: ((Activity) -> Void)?
    private var onError: ((String) -> Void)?
    /// Live microphone loudness, 0...1, ~15× a second. Drives the flag so the
    /// app visibly reacts the instant someone speaks — long before the API
    /// has decided anything.
    private var onInputLevel: ((Double) -> Void)?
    /// Which way this turn is going, once it's actually known: `true` German
    /// was spoken, `false` a foreign language, `nil` still undecided. Driven
    /// by which session translated — the reliable signal — so the live line
    /// can wait rather than guess a side and jump.
    private var onDirection: ((Bool?) -> Void)?
    /// Called when the server starts answering again after a reported
    /// silence, so the UI can clear the connection warning.
    private var onServerRecovered: (() -> Void)?
    /// Fired when every session in the pair is dead with no retries left, so
    /// the UI can say "stopped" instead of spinning forever. GitHub #4.
    private var onSessionsExhausted: (() -> Void)?
    /// Fired when the mic watchdog has spent both rebuilds and the tap is
    /// still delivering nothing — the run has already been torn down through
    /// `stopSession()` when this arrives, so the UI's job is to show the
    /// stopped state and say why. GitHub #87.
    private var onMicUnrecoverable: (() -> Void)?

    /// Fired when a turn REFUSED to pick a side because its evidence
    /// contradicted itself, so the UI can ask for the sentence again (#152).
    ///
    /// Distinct from the ordinary rejections, which mean something is missing
    /// and may still arrive — those are retried and must stay silent. This one
    /// is terminal for the turn, and silence is the failure being fixed: the
    /// home reader cannot check a translation, so a turn that vanishes with no
    /// explanation leaves them waiting instead of repeating.
    private var onTurnUnresolved: (() -> Void)?
    /// Whether hardware echo cancellation is on for this run, reported on
    /// every change. `false` shows the warning; `true` clears it. GitHub #130.
    private var onEchoCancellation: ((Bool) -> Void)?
    /// Assumed on until a start says otherwise, so the first successful
    /// enable of a run publishes nothing.
    private var echoCancellationActive = true
    private var echoRecovery = EchoCancellationRecovery()
    private var echoRecoveryTimer: (any ScheduledTimer)?

    /// Effective connection quality, measured end to end. iOS exposes no
    /// signal-strength API to apps (bars are private); what we CAN measure
    /// is better anyway: whether Google's answers are actually arriving.
    /// Healthy sessions stream usage frames ~1/s, so the gap since the last
    /// server event is a live throughput probe of the real path.
    enum ConnectionQuality: Equatable { case good, degraded, silent, offline }
    private var onConnectionQuality: ((ConnectionQuality) -> Void)?
    private var reportedQuality: ConnectionQuality = .good
    private var goodBeats = 0
    private let pathMonitor = NWPathMonitor()
    private var pathIsOnline = true
    private var lastReportedDirection: Bool??

    /// Per-utterance state. The decisions themselves (which language was
    /// spoken, which session translates, whose transcript to trust, when a
    /// turn may commit) live in `TurnLogic` so the L1 tests exercise the
    /// exact code the app runs.
    private var turn = TurnLogic()
    /// Each session's rendering of what was heard. Kept per-session because
    /// the session whose target equals the spoken language can transcribe
    /// garbage — `TurnLogic.bestTranscript` picks the trustworthy one.
    private var inputs: [Lang: String] = [:]
    private var outputs: [Lang: String] = [:]

    /// A stable, single-line record of what every active session heard.
    ///
    /// This is deliberately diagnostic-only: it must not influence which
    /// transcript TurnLogic commits. Quoting and escaping preserve an empty
    /// or multi-line raw transcript as one log entry, so the next diagnostic
    /// line cannot be mistaken for part of what Gemini heard. Kept internal so
    /// L1 can pin the exact format emitted by this real service.
    static func inputTranscriptDiagnosticLine(inputs: [Lang: String],
                                              sessions: Set<Lang>) -> String {
        let heard = sessions.sorted { $0.rawValue < $1.rawValue }.map { lang in
            "heard[\(lang.rawValue)] \"\(escapedDiagnosticTranscript(inputs[lang] ?? ""))\""
        }.joined(separator: "   ")
        return "  \(heard)"
    }

    private static func escapedDiagnosticTranscript(_ transcript: String) -> String {
        transcript
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
    }

    /// Translated audio, held until a turn has committed. The model is a
    /// *simultaneous* interpreter, but a provisional direction can still be
    /// invalidated by later codes or transcripts. Playing early is
    /// irreversible and can speak the other person's words as Heiko's.
    private var pendingOutput: [Lang: [Data]] = [:]
    private var directionRecheckTimer: (any ScheduledTimer)?
    /// After a commit, the translator's late audio chunks (text can arrive
    /// seconds before the audio on a starved uplink) play straight through
    /// for a short window instead of being misfiled into the next turn.
    private var lingeringTranslator: Lang?
    private var lingerUntil = Date.distantPast
    private let maxPendingOutputChunks = 1500   // ≈40s of 24kHz audio
    /// One pure owner for this turn's endpoint and timer identity. The service
    /// schedules platform timers; it never gets to finalize around this gate.
    private var turnCoordinator = TurnCoordinator()
    private var speechEndTimer: (any ScheduledTimer)?
    // The transcript-idle threshold that arms release lives in
    // `SpeechEndPolicy`. The policy also owns the microphone veto: transcripts
    // may lag the speaker, while the microphone signal does not.
    /// Most recent mic buffer above `micSpeechRMSFloor`.
    private var lastLoudMicAt: Date?

    /// How long the model's own output stream must be silent before its held
    /// audio counts as a finished translation.
    ///
    /// Was 0.9s. Lowered with `transcriptIdleThreshold` after measuring the
    /// device pause at ~3.2s against SPEC §3.3's "about a second". Kept well
    /// above `outputTailTimeout` and lowered only to 0.65 rather than further:
    /// this is the value that decides whether a translation is COMPLETE, and
    /// cutting it too fine truncates the spoken sentence on a laggy
    /// connection, which R5 forbids. L3 asserts translation completeness on
    /// every replay, so a value that starts clipping fails in the harness
    /// rather than mid-conversation in front of a user.
    private let outputQuietPause: TimeInterval = 0.65

    /// Did anyone actually say anything this turn?
    ///
    /// The gate on asking for a repeat. A turn with no transcript from any
    /// session was never a turn someone took — a stray buffer, a door, a
    /// cough — and telling a quiet room to say it again is worse than saying
    /// nothing, which is the whole standard #152 is held to.
    ///
    /// Static and pure so L1 can hold it without a clock: the surrounding
    /// `finalizeTurn` runs on real timers, and #153 is open precisely because
    /// tests that wait on wall-clock time flake into false regressions.
    static func turnHeardSpeech(_ inputs: [TurnLogic.Lang: String]) -> Bool {
        inputs.values.contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// True only when the current turn has an endpoint confirmed by the mic,
    /// then both input and output streams have gone quiet. Transcript idleness
    /// may request this check; it never bypasses the speaker-end decision.
    private func turnMayFinalize(_ id: TurnCoordinator.ID) -> Bool {
        turnCoordinator.finalization(
            for: id,
            at: clock.now,
            inputQuietFor: outputTailTimeout,
            outputQuietFor: outputQuietPause
        ) == .granted
    }

    /// Minimum input quiet time before a turn may commit. Kept separate from
    /// `outputQuietPause`: both the speaker and translation stream must be
    /// quiet before held PCM is released.
    private var isPlayingOutput = false
    private var outputActivityTimer: (any ScheduledTimer)?
    private let outputTailTimeout: TimeInterval = 0.45

    private let speechRMSThreshold: Double = 220
    private var isSendingAudio = false

    /// Mic audio captured before the sockets finished connecting. Flushed on
    /// connect so a sentence spoken immediately after launch isn't lost (which
    /// is what forced a mute/unmute to get the first translation).
    private var pendingAudio: [Data] = []
    /// Both audio windows are stated in SECONDS and sized into chunk counts
    /// by `AudioWindow` once the tap reports what a chunk is (GitHub #131).
    /// The old constants — 250 at launch, 50 across a reconnect — assumed a
    /// 64ms chunk the hardware does not deliver: device logs of 2026-08-18
    /// count ~11 buffers a second, so on that phone the counts held more
    /// than documented, and on one delivering 1024 frames at 48kHz they
    /// would hold a third of it. Until the first buffer the counts are the
    /// old ones exactly.
    static let pendingAudioWindow: TimeInterval = 16
    static let replacementAudioWindow: TimeInterval = 3.2
    private var maxPendingChunks = AudioWindow.chunks(spanning: pendingAudioWindow,
                                                      chunkDuration: AudioWindow.assumedChunkDuration)
    private var measuredChunkDuration: TimeInterval?

    /// The tap's real chunk, measured once per audio path: sizes both
    /// windows and writes the number the counts were guessed against into
    /// the log, so the next device run states it instead of assuming it.
    ///
    /// An audio path is one installed tap with one converter format. Every
    /// start of a run, every rebuild and every converter rebuild clears the
    /// sentinel, so that path's first buffer measures again — a route can
    /// change while muted or under a rebuild, and a chunk measured on the old
    /// one says nothing about the new. GitHub #158.
    private func noteMicChunkShape(frames: Int, sampleRate: Double) {
        guard measuredChunkDuration == nil,
              let duration = AudioWindow.chunkDuration(frames: frames, sampleRate: sampleRate) else { return }
        measuredChunkDuration = duration
        maxPendingChunks = AudioWindow.chunks(spanning: Self.pendingAudioWindow, chunkDuration: duration)
        maxReplacementChunks = AudioWindow.chunks(spanning: Self.replacementAudioWindow, chunkDuration: duration)
        diag("audio", "mic chunk \(frames) frames @ \(Int(sampleRate)) Hz = \(Int((duration * 1000).rounded()))ms"
             + " — holding \(maxPendingChunks) chunks at launch (\(Self.pendingAudioWindow)s),"
             + " \(maxReplacementChunks) across a reconnect (\(Self.replacementAudioWindow)s)")
    }

    /// Mic audio captured for a session that is mid-replacement — between its
    /// predecessor closing (goAway renewal, abrupt drop) and its own
    /// `.setupComplete`. Sending `realtimeInput` before the server
    /// acknowledges setup is exactly the premature-audio state the connect
    /// path already guards against, and the renewal path used to do it on
    /// every goAway. Held per language: the other side of the pair keeps
    /// streaming live. GitHub #15.
    private var pendingReplacementAudio: [Lang: [Data]] = [:]

    /// `replacementAudioWindow` of chunks, kept as a ROLLING window (newest win). The
    /// opposite trade from `pendingAudio`, which keeps the oldest because at
    /// launch the start of the first utterance is what must survive (R4).
    /// Mid-conversation, the newest audio is the speech being said right
    /// now — and the roll is also the staleness bound: a reconnect that takes
    /// 10s flushes at most ~3s of tail into the fresh session, not 10s of
    /// history into a turn whose timers have long moved on. GitHub #15.
    private var maxReplacementChunks = AudioWindow.chunks(spanning: replacementAudioWindow,
                                                          chunkDuration: AudioWindow.assumedChunkDuration)

    /// A new run starts unmeasured, with the fallback caps exactly as a new
    /// service would. The service outlives a run — the view model keeps one
    /// across every mute/unmute — and these three used to outlive it too: a
    /// second run on a path with a smaller chunk kept the first run's cap,
    /// holding 0.8s across a reconnect instead of 3.2s (R4), and never logged
    /// its own measurement. A rebuild within a run only clears the sentinel
    /// (`startAudioIO`): it may be holding a replacement queue, and a
    /// fallback cap applied before the new tap reports would cut it.
    /// GitHub #158.
    private func resetChunkMeasurement() {
        measuredChunkDuration = nil
        maxPendingChunks = AudioWindow.chunks(spanning: Self.pendingAudioWindow,
                                              chunkDuration: AudioWindow.assumedChunkDuration)
        maxReplacementChunks = AudioWindow.chunks(spanning: Self.replacementAudioWindow,
                                                  chunkDuration: AudioWindow.assumedChunkDuration)
    }

    #if DEBUG
    /// Test seams (GitHub #15): stand in for the WebSocket sessions so the
    /// replacement window runs as deterministic L1 cases. The factory
    /// receives the same event callback the real session would own — the
    /// registry token check included — so a fake's events take the shipping
    /// route into `handle`. `nil` (the shipping state) means the real thing.
    var sessionFactoryForTesting: ((Lang, @escaping (GeminiLiveSession.Event) -> Void) -> any LiveTranslationSocket)?
    /// Skips the AVAudioEngine setup so `start()` runs without audio
    /// hardware; tests drive `forward(_:)` directly instead of the mic tap.
    var skipAudioIOForTesting = false
    /// Stands in for a loud mic buffer (GitHub #39): with the tap skipped,
    /// nothing sets `speechHeardThisTurn`, and the straggler gates treat
    /// every event as post-turn noise. A test marks speech exactly where the
    /// real tap would have.
    func markSpeechHeardForTesting() { speechHeardThisTurn = true }
    /// The #83 wiring, reachable without an audio graph. Same code path as
    /// a real loud buffer.
    func noteLoudMicSampleForTesting() { noteLoudMicSample() }
    /// Reaching a stopped turn for real needs timers and transcripts. A turn
    /// has to exist before it can be sealed, so open one if the test has not
    /// spoken yet.
    func forceSpeakerStoppedForTesting() {
        let id: TurnCoordinator.ID
        if let current = turnCoordinator.currentID {
            id = current
        } else {
            id = turnCoordinator.noteInput(at: clock.now)
        }
        turnCoordinator.confirmSpeakerStopped(for: id)
    }
    var speakerHasStoppedForTesting: Bool { turnCoordinator.speakerHasStopped }
    /// The mic watchdog's check, fired on demand so L1.68f/g can walk it past
    /// exhaustion deterministically instead of sleeping through three real
    /// 0.5s timers. Same method the timers call. GitHub #87.
    func fireMicWatchdogForTesting() { checkMicAlive() }
    /// One mic buffer, delivered without an audio graph — the counter the
    /// watchdog reads is the real one the tap increments. GitHub #87.
    func noteMicBufferForTesting() { noteMicBuffer() }
    /// Ends the current turn the way a finalize does, without the transcript
    /// and timer choreography a real one needs. GitHub #130's mid-turn case.
    func endTurnForTesting() { resetForNextUtterance() }
    /// The mute-session check, on demand. On device it runs on the tap's
    /// per-second heartbeat, which a test without an audio graph never has.
    func checkForMuteSessionForTesting() { checkForMuteSession() }
    /// The tap's chunk shape, reported without an audio graph — the same
    /// method the tap calls, so the windows it sizes are the real ones.
    /// GitHub #131.
    func noteMicChunkShapeForTesting(frames: Int, sampleRate: Double) {
        noteMicChunkShape(frames: frames, sampleRate: sampleRate)
    }
    var replacementWindowChunksForTesting: Int { maxReplacementChunks }
    var pendingWindowChunksForTesting: Int { maxPendingChunks }
    #endif

    /// The key, read only when a REAL session will be built. The factory
    /// seam must not depend on bundle I/O: a transient Secrets.plist read
    /// failure under simulator load fatalErrored the test host mid-suite,
    /// intermittently, with a message blaming a missing file that was
    /// present (GitHub #68). Under the seam the value is never used —
    /// makeSession's factory branch ignores it.
    ///
    /// **Outside the test-seam block, and it has to be.** It sat inside it
    /// from 2026-08-11 while both callers — `start()` and `reconnect()` —
    /// are unconditional, so every Release build failed to compile with
    /// "cannot find 'liveAPIKey' in scope" and the archive step could not
    /// run at all. Nothing caught it: L1 builds the Debug simulator
    /// configuration, L3 compiles its own harness, and CI runs only those.
    /// Its own inner `#if DEBUG` is the tell — a property that guards its
    /// body for Debug was never meant to vanish in Release. GitHub #148's
    /// neighbour: a gate that cannot see the configuration it ships.
    private var liveAPIKey: String {
        #if DEBUG
        if sessionFactoryForTesting != nil { return "unused-under-test-seam" }
        #endif
        return AppConfig.apiKey(for: engine)
    }

    func requestPermissions() async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { granted in cont.resume(returning: granted) }
        }
    }

    func start(
        home: Lang,
        partner: Lang,
        onPartialInput: @escaping (String) -> Void,
        onUtterance: @escaping (_ original: String, _ translation: String, _ wasHome: Bool) -> Void,
        onActivity: @escaping (Activity) -> Void,
        onError: @escaping (String) -> Void,
        onReaderDraft: ((ReaderDraft?) -> Void)? = nil,
        onInputLevel: ((Double) -> Void)? = nil,
        onDirection: ((Bool?) -> Void)? = nil,
        onServerRecovered: (() -> Void)? = nil,
        onSessionsExhausted: (() -> Void)? = nil,
        onMicUnrecoverable: (() -> Void)? = nil,
        onConnectionQuality: ((ConnectionQuality) -> Void)? = nil,
        onTurnUnresolved: (() -> Void)? = nil,
        onEchoCancellation: ((Bool) -> Void)? = nil
    ) throws {
        // Second line of defence for GitHub #1. Whatever the caller does, a
        // start() that lands while we are already running must not install a
        // second tap on bus 0 (AVAudioEngine traps) and must not overwrite
        // `sessions` while the previous WebSockets are still open — those
        // would keep streaming and billing with no reference left to close
        // them. Tearing down first makes a duplicate start merely redundant.
        if isRunning {
            diag("app", "start() while already running — tearing the previous run down first")
            stopSession()
        }
        inputReleased = false
        pendingFinish.removeAll()
        self.onServerRecovered = onServerRecovered
        self.onSessionsExhausted = onSessionsExhausted
        self.onMicUnrecoverable = onMicUnrecoverable
        self.onConnectionQuality = onConnectionQuality
        self.onTurnUnresolved = onTurnUnresolved
        self.onEchoCancellation = onEchoCancellation
        startPathMonitorIfNeeded()
        self.onInputLevel = onInputLevel
        self.onDirection = onDirection
        lastReportedDirection = nil
        self.onPartialInput = onPartialInput
        self.onReaderDraft = onReaderDraft
        self.onUtterance = onUtterance
        self.onActivity = onActivity
        self.onError = onError
        anySessionReady = false
        setActivity(.connecting)
        turn = TurnLogic(home: home, partner: partner)
        turn.codesStraggle = engine != .soniox
        resetForNextUtterance()
        micLiveness.reset()
        resetEchoRecovery()
        // The mute-session watch is per run, like every other watchdog here.
        // All three used to outlive the run that filled them: the reconnect
        // budget was spent once per PROCESS, so after two mute episodes a
        // language was never watched again however many times the app was
        // muted and unmuted; and the content clocks carried the previous
        // run's last activity into the next one, so after a pause the first
        // transcript from one session could get the other judged mute on the
        // next beat and reconnected mid-turn.
        lastContentAt = [:]
        readyAt = [:]
        muteReconnects = [:]
        dead = []
        retryAttempts = [:]
        dropBackoff = [:]
        // A fresh start is a fresh verdict: without this, a warning frozen
        // at mute time (nothing publishes while muted) sits over
        // "Verbinde…" for seconds after unmuting on a healthy network.
        reportedQuality = .good
        goodBeats = 0
        isPlayingOutput = false

        // Audio first: if the engine can't start, we throw before any
        // session connects, so a failure leaks no live, billed WebSockets.
        // Mic stays closed until the sessions report setupComplete.
        isSendingAudio = false
        readySessions = []
        pendingAudio = []
        pendingReplacementAudio = [:]
        // Before the tap exists, so no buffer of this run is sized by the last
        // run's measurement.
        resetChunkMeasurement()
        #if DEBUG
        if !skipAudioIOForTesting { try startAudioIO() }
        #else
        try startAudioIO()
        #endif

        // One session per side of the selected pair, both fed the same mic
        // audio. The pair is explicit (settings), so exactly two sessions.
        activePair = [home, partner]
        audioGate = AudioGate()
        let apiKey = liveAPIKey
        for lang in [home, partner] {
            let session = makeSession(lang, apiKey: apiKey)
            sessions[lang] = session
            session.connect()
        }
        lastServerEventAt = clock.now
        reportedServerSilence = false
        isRunning = true
        diag("app", "listening started, pair \(home.rawValue)↔\(partner.rawValue)")
        startWatchdogs()
    }

    /// Send everything captured while connecting, then resume live streaming.
    private func flushPendingAudio() {
        guard !pendingAudio.isEmpty else { return }
        let queued = pendingAudio
        pendingAudio = []
        for chunk in queued { forward(chunk) }
    }

    /// Route one mic chunk to the pair. Ready sessions get it now; a live
    /// session that is mid-replacement gets it queued for delivery after ITS
    /// `.setupComplete` — never sent early. Dead sessions get nothing.
    /// Selecting on readiness rather than mere absence from `dead` is the
    /// GitHub #15 fix; internal so L1 can drive it without audio hardware.
    func forward(_ chunk: Data) {
        for (lang, session) in sessions {
            if readySessions.contains(lang) {
                session.sendAudio(chunk)
            } else if !dead.contains(lang) {
                queueForReplacement(lang, chunk)
            }
        }
    }

    /// A live mic chunk, through the silence gate on engines that bill for
    /// every second they receive (`AudioGate`). Gemini keeps the continuous
    /// stream it was measured on. Audio buffered while connecting is not
    /// gated: it goes out through `flushPendingAudio` exactly as before.
    private func forwardLive(_ chunk: Data, rms: Double) {
        guard engine != .gemini else { forward(chunk); return }
        let (send, transition) = audioGate.admit(chunk, rms: rms, at: clock.now)
        switch transition {
        case .opened(let preRoll)?:
            diag("audio", "gate OPEN — speech, sending with \(preRoll) pre-roll chunks")
        case .closed?:
            diag("audio", "gate CLOSED — \(Int(AudioGate.hangover))s quiet, holding audio on the phone")
        case nil:
            break
        }
        for c in send { forward(c) }
    }

    private func queueForReplacement(_ lang: Lang, _ chunk: Data) {
        var queue = pendingReplacementAudio[lang, default: []]
        queue.append(chunk)
        if queue.count > maxReplacementChunks {
            queue.removeFirst(queue.count - maxReplacementChunks)
        }
        pendingReplacementAudio[lang] = queue
    }

    /// The replacement finished its handshake: deliver what accumulated while
    /// it couldn't listen, oldest first, then live forwarding resumes on the
    /// next mic chunk. Chunks are sent exactly once — the queue is taken
    /// before sending. GitHub #15.
    private func flushReplacementAudio(_ lang: Lang) {
        guard let queued = pendingReplacementAudio[lang], !queued.isEmpty else { return }
        pendingReplacementAudio[lang] = nil
        guard isSendingAudio, let session = sessions[lang] else { return }
        diag("audio", "[\(lang.rawValue)] replacement ready — flushing \(queued.count) held chunks")
        for chunk in queued { session.sendAudio(chunk) }
    }

    private func resetForNextUtterance() {
        turn.endTurn(at: clock.now)
        turnCoordinator.reset()
        inputs = [:]
        outputs = [:]
        previewSource = nil
        onReaderDraft?(nil)
        pendingOutput = [:]
        speechHeardThisTurn = false
        stopDirectionRecheck()
        speechEndTimer?.invalidate()
        speechEndTimer = nil
    }

    private func setActivity(_ a: Activity) {
        guard a != currentActivity else { return }
        currentActivity = a
        onActivity?(a)
    }

    /// Mute button — tears everything down.
    /// Close the input synchronously. Do not wait for a network response,
    /// translation, speech-end timer or the next run-loop iteration.
    func releaseInput() {
        guard isRunning, !inputReleased else { return }
        inputReleased = true
        stopAudioIO()
        micWatchdog?.invalidate()
        micLivenessTimer?.invalidate()
        micLiveness.reset()
        resetEchoRecovery()
        audioGate = AudioGate()
        // The pre-handshake buffer contains only audio from the hold. Its
        // boundary must follow it, including on a slow connection.
        pendingFinish = activePair
        if isSendingAudio { finishReadyInputs() }
    }

    private func finishReadyInputs() {
        for lang in pendingFinish.intersection(readySessions) {
            sessions[lang]?.finishInput()
            pendingFinish.remove(lang)
        }
    }

    /// Only the owner pressing again may enter this path. Reuse the
    /// translation stream and keep late responses from the previous press.
    func resumeInput() throws {
        guard isRunning, inputReleased else { return }
        tailPlayer?.stop()
        tailPlayer = nil
        inputReleased = false
        do {
            try startAudioIO()
            startWatchdogs()
        } catch {
            stopSession()
            throw error
        }
    }

    func stopSession() {
        tailPlayer?.stop()
        tailPlayer = nil
        pendingFinish.removeAll()
        pendingAudio.removeAll()
        diag("app", "listening stopped; mic buffers this run=\(micBufferCount) peakRMS=\(Int(peakMicRMS))")
        if engine != .gemini, audioGate.offeredBytes > 0 { diag("audio", audioGate.summary) }
        DiagnosticLog.shared.flush()
        isSendingAudio = false
        anySessionReady = false
        readySessions = []
        pendingReplacementAudio = [:]
        inputIdleTimer?.invalidate()
        inputIdleTimer = nil
        deferralTimer?.invalidate()
        deferralTimer = nil
        finalizePolicy.reset()
        startupWatchdog?.invalidate()
        startupWatchdog = nil
        micWatchdog?.invalidate()
        micWatchdog = nil
        micLivenessTimer?.invalidate()
        micLivenessTimer = nil
        micLiveness.reset()
        resetEchoRecovery()
        speechEndTimer?.invalidate()
        speechEndTimer = nil
        turnCoordinator.reset()
        lastLoudMicAt = nil
        pendingOutput = [:]
        stopDirectionRecheck()
        lingeringTranslator = nil
        isPlayingOutput = false
        outputActivityTimer?.invalidate()
        outputActivityTimer = nil
        if !inputReleased { stopAudioIO() }
        inputReleased = false
        for s in sessions.values { s.close() }
        sessions = [:]
        // Clearing the tokens is what actually seals this run: every session
        // callback and reconnect timer created during it captured one of
        // these values and checks it before acting. GitHub #20.
        registry.clear()
        activePair = []
        setActivity(.idle)
        isRunning = false
    }

    // MARK: - Audio I/O

    private func startAudioIO() throws {
        // Transactional: any throw below unwinds through the same teardown a
        // normal stop uses, so a failed start leaves no installed tap, no
        // half-running engine and no activated audio session behind — the
        // next attempt starts from zero instead of inheriting a partial
        // graph. GitHub #16.
        var succeeded = false
        defer { if !succeeded { stopAudioIO() } }

        try audioGraph.activateSession()

        // Engage the hardware voice-processing I/O unit — real acoustic echo
        // cancellation. `.voiceChat` mode alone does NOT turn this on for an
        // AVAudioEngine; with it we can run full-duplex (listen while
        // speaking) like the native voice agents, instead of muting the mic
        // during playback.
        //
        // Still not fatal (L1.68d): full-duplex without cancellation beats not
        // running. But no longer invisible either — the warning goes up and a
        // background retry keeps trying until it works. GitHub #130.
        //
        // The outcome is reported only once the whole path is up (below): a
        // start or rebuild that enables echo cancellation and then fails a
        // later step must not report it recovered over a dead audio path, and
        // a start that never ran must not put a warning up at all.
        var echoCancellationUp = false
        do {
            try audioGraph.enableVoiceProcessing()
            echoCancellationUp = true
        } catch {
            diag("audio", "AEC could NOT be enabled: \(error)")
        }

        // Attach and connect exactly once for the engine's lifetime. Every
        // start used to repeat the pair — nothing documents re-attaching an
        // attached node as safe, and the watchdog's rebuild plus every
        // mute/unmute did it. The node stays wired across stop/start; only
        // the engine's running state and the tap cycle. GitHub #16.
        if !playerWired {
            audioGraph.wirePlayer()
            playerWired = true
        }

        // Start the engine BEFORE reading the input format or installing the
        // tap. Enabling voice processing re-negotiates the input hardware, and
        // on a cold launch the node reports a placeholder format until the
        // engine is actually running — a tap installed against that format
        // receives nothing, which is the "had to mute and unmute" symptom.
        try audioGraph.startEngine()

        let inputFormat = audioGraph.inputFormat()
        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        guard inputFormat.sampleRate > 0, let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "GeminiLiveTranslationService", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create audio converter (input format \(inputFormat))"])
        }
        micConverters.set(converter, inputFormat: inputFormat)
        diag("audio", "converter built for \(inputFormat)")
        // A new tap is a new audio path, like a converter rebuild below: its
        // first buffer measures the chunk again. A rebuild can land on a new
        // route. GitHub #158.
        measuredChunkDuration = nil

        // Passing `format: nil` makes the tap adopt the node's ACTUAL format at
        // install time. At cold launch the session/route is still settling, so
        // a format captured a moment earlier can be wrong — and every buffer
        // then fails conversion, which is exactly the "spoke at launch, nothing
        // happened until I muted and unmuted" bug (R4). The converter is
        // rebuilt below whenever a buffer's real format doesn't match it.
        tapGeneration &+= 1
        let generation = tapGeneration
        audioGraph.installTap { [weak self] buffer, _ in
            guard let self else { return }
            // This block runs on the real-time audio render thread, NOT the
            // main actor — `installTap` stores it and AVAudioEngine calls it
            // directly, a path that never goes through Swift's actor
            // executor. So it must not touch this type's stored properties.
            // The box owns the converter behind a lock, and does the
            // compare-and-rebuild as one atomic step. GitHub #2.
            guard let resolved = self.micConverters.converter(for: buffer.format, target: targetFormat),
                  let pcmData = Self.convert(buffer: buffer, using: resolved.converter, targetFormat: targetFormat)
            else { return }
            // Formatting the description is an allocation, so only pay for it
            // on the rare rebuild — and log it from the main-actor hop below
            // rather than from the render thread.
            let rebuiltFormat = resolved.didRebuild ? "\(buffer.format)" : nil
            // What a chunk is, in the tap's own terms — read here, applied
            // on the main actor below. GitHub #131.
            let chunkFrames = Int(buffer.frameLength)
            let chunkRate = buffer.format.sampleRate

            // Loudness for the UI, before any network round trip.
            let rms = Self.rms(of: pcmData)
            let level = min(1.0, rms / 4000.0)
            Task { @MainActor in
                // Before any state is touched: a buffer from a superseded tap
                // is not this tap's evidence, speech or measurement. #160.
                guard self.isRunning, self.tapGeneration == generation else { return }
                if let rebuiltFormat {
                    diag("audio", "format changed to \(rebuiltFormat) — converter rebuilt")
                    self.measuredChunkDuration = nil   // a new route may deliver a new chunk
                }
                self.noteMicBuffer()
                self.noteMicChunkShape(frames: chunkFrames, sampleRate: chunkRate)
                self.peakMicRMS = max(self.peakMicRMS, rms)
                self.secondPeakRMS = max(self.secondPeakRMS, rms)
                if rms > Self.micSpeechRMSFloor {
                    self.noteLoudMicSample()
                }
                // One line a second, so "the room was quiet" is always
                // distinguishable from "the microphone was dead".
                if self.clock.now.timeIntervalSince(self.lastMicHeartbeat) >= 1.0 {
                    diag("audio", "mic alive: \(self.micBufferCount) buffers, peak this second \(Int(self.secondPeakRMS))")
                    self.lastMicHeartbeat = self.clock.now
                    self.secondPeakRMS = 0
                    self.checkServerSilence()
                    self.checkForMuteSession()
                }
                self.onInputLevel?(level)
            }

            Task { @MainActor in
                // Full-duplex: keep forwarding the mic even while a translation
                // plays — the AEC cancels our own output, so we don't loop.
                guard self.isRunning, self.tapGeneration == generation else { return }
                guard self.isSendingAudio else {
                    // Not connected yet — hold the audio, don't drop it.
                    if self.pendingAudio.count < self.maxPendingChunks {
                        self.pendingAudio.append(pcmData)
                    }
                    return
                }
                self.forwardLive(pcmData, rms: rms)
            }
        }
        tapInstalled = true
        audioGraph.startPlayback()
        diag("audio", "engine started, input format \(inputFormat)")
        succeeded = true
        noteEchoCancellation(active: echoCancellationUp)
    }

    // MARK: - Watchdogs
    //
    // Two independent things have to come up for the app to hear anything:
    // the audio engine must deliver microphone buffers, and both sessions of
    // the pair must finish their handshake. On device, one of them
    // intermittently doesn't — and the app just sat there looking alive,
    // which is why a manual mute/unmute became the ritual. Each has a
    // watchdog that logs precisely what stalled and then performs the same
    // recovery by itself. The microphone is also watched for the rest of the
    // run, not only at startup (#129).

    private func startWatchdogs() {
        #if DEBUG
        // The watchdogs exist to rebuild the audio path and rescue stalled
        // handshakes; a test that stubbed both (GitHub #15) must not have a
        // timer reach for the real AVAudioEngine mid-case.
        if skipAudioIOForTesting { return }
        #endif
        micBufferCount = 0
        peakMicRMS = 0
        audioRebuilds = 0
        startupWatchdog?.invalidate()
        // The tap should deliver its first buffer within ~20ms (1024 frames
        // at 48kHz). Measured on device: when the first start comes up dead
        // it stays dead, so half a second is plenty to tell the two apart —
        // and it shrinks the window where speech is lost from 3.4s to ~0.6s.
        micWatchdog?.invalidate()
        micWatchdog = clock.schedule(after: 0.5) { [weak self] in self?.checkMicAlive() }
        startupWatchdog = clock.schedule(after: 3.0) { [weak self] in self?.checkStartupHealth() }
        micLivenessTimer?.invalidate()
        micLivenessTimer = clock.schedule(after: MicLiveness.checkInterval, repeats: true) { [weak self] in
            self?.checkMicLiveness()
        }
    }

    /// One buffer from the tap, on the main actor. The count the startup
    /// watchdog reads and the liveness clock the mid-run check reads are fed
    /// from this one place, so the tap and the test seam cannot diverge.
    private func noteMicBuffer() {
        micBufferCount += 1
        micLiveness.noteBuffer(at: clock.now)
    }

    /// GitHub #129: the startup watchdog's first buffer ends its chain, so a
    /// tap that dies later was never noticed. Rebuild through the same shared
    /// teardown, and give up loudly through the same path (#87) when the
    /// rebuilds do not bring buffers back — no new user-facing copy.
    private func checkMicLiveness() {
        guard isRunning, !inputReleased else { return }
        let stalledFor = micLiveness.lastBufferAt.map { clock.now.timeIntervalSince($0) } ?? 0
        switch micLiveness.check(at: clock.now) {
        case .healthy, .notArmed:
            return
        case .recovered:
            diag("watchdog", "mic recovered — healthy for \(Int(MicLiveness.recoveryWindow))s after a mid-run rebuild (#129)")
        case .rebuild(let attempt):
            diag("watchdog", "mic STALLED mid-run — no buffers for \(String(format: "%.1f", stalledFor))s — rebuilding audio I/O (attempt \(attempt)/\(MicLiveness.maxRebuilds), #129)")
            rebuildAudioIO()
        case .giveUp:
            diag("watchdog", "mic still stalled after \(MicLiveness.maxRebuilds) mid-run rebuilds — giving up and stopping (R8, #129)")
            let notify = onMicUnrecoverable
            stopSession()
            notify?()
        }
    }

    // MARK: - Echo cancellation recovery (#130)

    /// Every `startAudioIO()` reports here — the first start, both watchdogs'
    /// rebuilds, and the recovery's own retries — so the warning cannot
    /// disagree with the audio path that is actually running.
    private func noteEchoCancellation(active: Bool) {
        if active {
            guard !echoCancellationActive else { return }
            echoCancellationActive = true
            echoRecoveryTimer?.invalidate()
            echoRecoveryTimer = nil
            diag("audio", "echo cancellation RECOVERED after \(echoRecovery.attempts) background retr\(echoRecovery.attempts == 1 ? "y" : "ies") (#130)")
            echoRecovery.reset()
            onEchoCancellation?(true)
        } else {
            if echoCancellationActive {
                echoCancellationActive = false
                onEchoCancellation?(false)
            }
            scheduleEchoRecovery(after: echoRecovery.nextDelay)
        }
    }

    /// One pending retry at a time. A failing retry comes back through
    /// `noteEchoCancellation(active: false)`, which arms the next one with the
    /// next delay. Deliberately no `isRunning` guard here: the first start
    /// enables echo cancellation before the run is marked running, and the
    /// retry itself checks — a timer outliving its run does nothing, and
    /// `stopSession()` and every `start()` cancel it anyway.
    private func scheduleEchoRecovery(after delay: TimeInterval) {
        guard echoRecoveryTimer == nil else { return }
        echoRecoveryTimer = clock.schedule(after: delay) { [weak self] in
            self?.retryEchoCancellation()
        }
    }

    private func retryEchoCancellation() {
        echoRecoveryTimer = nil
        guard isRunning, !echoCancellationActive else { return }
        let recentSpeech = lastLoudMicAt.map {
            clock.now.timeIntervalSince($0) < EchoCancellationRecovery.speechQuietWindow
        } ?? false
        switch EchoCancellationRecovery.decide(turnInProgress: turnCoordinator.currentID != nil,
                                               playingOutput: isPlayingOutput,
                                               recentSpeech: recentSpeech) {
        case .waitForIdle:
            scheduleEchoRecovery(after: EchoCancellationRecovery.busyRecheck)
        case .retryNow:
            echoRecovery.noteAttempt()
            diag("audio", "retrying echo cancellation between turns (attempt \(echoRecovery.attempts), #130)")
            rebuildAudioIO()
            // A rebuild that threw reported nothing, so nothing armed the next
            // attempt: arm it here, or the retry chain ends while the warning
            // stays up.
            if !echoCancellationActive {
                scheduleEchoRecovery(after: echoRecovery.nextDelay)
            }
        }
    }

    private func resetEchoRecovery() {
        echoRecoveryTimer?.invalidate()
        echoRecoveryTimer = nil
        echoRecovery.reset()
        echoCancellationActive = true
    }

    /// Tear the audio path down through the shared teardown and bring it back
    /// up. Shared by the startup and mid-run watchdogs, so the two rebuild the
    /// same way (#16's once-only wiring included).
    private func rebuildAudioIO() {
        guard isRunning, !inputReleased else { return }
        stopAudioIO()
        do { try startAudioIO() } catch {
            diag("watchdog", "audio rebuild FAILED: \(error.localizedDescription)")
            onError?("audio restart failed: \(error.localizedDescription)")
        }
    }

    /// Device evidence (2026-07-27): on the first start of a process the
    /// input tap can deliver *zero* buffers while both sessions connect
    /// perfectly — enabling voice processing reconfigures the input hardware
    /// out from under the freshly installed tap. Rebuilding the audio path
    /// fixes it instantly, which is exactly what the manual mute/unmute was
    /// doing by hand.
    private func checkMicAlive() {
        guard isRunning, !inputReleased, micBufferCount == 0 else { return }
        // Both rebuilds spent and the tap is still silent: give up LOUDLY.
        // This used to be a silent no-op — isRunning stayed true, the button
        // read as listening, and speaking did nothing, the exact state R8
        // forbids. Same shape as failIfPairIsDead(): tear down through the
        // one shared path, then tell the UI, which shows the stopped state
        // and the existing reviewed sentence. A fresh tap is a fresh start()
        // with a fresh watchdog and two fresh rebuilds. GitHub #87.
        guard audioRebuilds < 2 else {
            diag("watchdog", "mic still dead after \(audioRebuilds) rebuilds — giving up and stopping (R8)")
            let notify = onMicUnrecoverable
            stopSession()
            notify?()
            return
        }
        audioRebuilds += 1
        diag("watchdog", "@0.5s NO mic buffers — rebuilding audio I/O (attempt \(audioRebuilds))")
        rebuildAudioIO()
        micWatchdog?.invalidate()
        micWatchdog = clock.schedule(after: 0.5) { [weak self] in self?.checkMicAlive() }
    }

    private func checkStartupHealth() {
        guard isRunning else { return }
        let missing = activePair.subtracting(readySessions)
        diag("watchdog", "@3s micBuffers=\(micBufferCount) peakRMS=\(Int(peakMicRMS)) ready=\(readySessions.map(\.rawValue).sorted()) missing=\(missing.map(\.rawValue).sorted()) sendingAudio=\(isSendingAudio)")

        // Backstop for the fast check above.
        if micBufferCount == 0 { checkMicAlive() }

        // A session is still not through its handshake, with no error. Don't
        // hold the whole app hostage to it: reconnect the laggard and open
        // the mic with whoever is ready.
        if !missing.isEmpty {
            diag("watchdog", "reconnecting stalled session(s) \(missing.map(\.rawValue).sorted())")
            for lang in missing {
                sessions[lang]?.close()
                reconnect(lang)
            }
            if !readySessions.isEmpty, !anySessionReady {
                diag("watchdog", "opening mic with PARTIAL readiness \(readySessions.map(\.rawValue).sorted())")
                anySessionReady = true
                isSendingAudio = true
                setActivity(.idle)
                flushPendingAudio()
                finishReadyInputs()
            }
        }
    }

    /// The one teardown, shared by the normal stop, the watchdog rebuild and
    /// a failed start's rollback. It never assumes every setup stage ran: the
    /// tap is removed only if installed, and stopping an engine that never
    /// started is harmless. The player node deliberately stays wired —
    /// `playerWired` is per engine lifetime, not per start. GitHub #16.
    private func stopAudioIO() {
        // Every buffer the removed tap already handed over is stale from here
        // on, including when the rebuild that follows fails before a new tap
        // is installed. GitHub #160.
        tapGeneration &+= 1
        if tapInstalled {
            audioGraph.removeTap()
            tapInstalled = false
        }
        audioGraph.stopPlaybackAndEngine()
        audioGraph.deactivateSession()
    }

    /// The one buffer the converter's input block may hand over, exactly once.
    ///
    /// The SDK marks `AVAudioConverterInputBlock` `@Sendable`, so under strict
    /// concurrency a captured `AVAudioPCMBuffer` and a captured `var delivered`
    /// both warn — but `convert(to:error:withInputFrom:)` runs the block
    /// synchronously on the calling thread before it returns, so the capture
    /// is safe in fact. This box states that deliberately, and ONLY for this
    /// call — a file-wide `@preconcurrency import` would blanket every
    /// AVFoundation Sendable diagnostic in the service, hiding real ones.
    /// Taking the buffer out is also the delivered-once latch. Same idiom as
    /// `MicConverterBox`. GitHub #1.
    private final class SingleShotInput: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }

    private static func convert(buffer: AVAudioPCMBuffer, using converter: AVAudioConverter, targetFormat: AVAudioFormat) -> Data? {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }

        let input = SingleShotInput(buffer)
        var conversionError: NSError?
        converter.convert(to: outBuffer, error: &conversionError) { _, inputStatus in
            guard let next = input.take() else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            inputStatus.pointee = .haveData
            return next
        }
        guard conversionError == nil, let channelData = outBuffer.int16ChannelData else { return nil }
        let frameLength = Int(outBuffer.frameLength)
        return Data(bytes: channelData[0], count: frameLength * MemoryLayout<Int16>.size)
    }

    // MARK: - Session events

    private func handle(_ lang: Lang, _ event: GeminiLiveSession.Event) {
        // A session outside the current pair is a leftover from a pair
        // change that hasn't finished closing. Its output must not reach the
        // turn logic — that is how a de↔en turn ended up holding Korean and
        // Chinese translations. The old `activePair.isEmpty ||` clause is
        // gone: stopSession() sets activePair = [], so the clause waved
        // through every late event in exactly the post-stop window this guard
        // exists for. The token check in makeSession's callback already drops
        // those; this guard now states only its documented intent. GitHub #20.
        // Usage frames are recorded in that callback, ahead of the token
        // check, so there is nothing left for this guard to count — the old
        // else-branch here was dead code reading as live protection, while
        // the frames it promised to keep were dropped upstream. GitHub #4.
        guard activePair.contains(lang) else { return }
        switch event {
        case .opened:
            // Handshake only — the session can't process audio until the
            // server acknowledges setup. Gating readiness on .opened (an old
            // bug) opened the mic early and silently lost the first
            // utterance into sessions that weren't listening yet.
            break
        case .setupComplete:
            lastServerEventAt = clock.now
            readySessions.insert(lang)
            readyAt[lang] = clock.now
            retryAttempts[lang] = 0
            // A clean handshake means the network recovered — start the drop
            // cooldown over, so one bad tunnel doesn't leave this language on
            // a 10s delay for the rest of the trip. GitHub #3.
            dropBackoff[lang] = 0
            flushReplacementAudio(lang)
            openMicIfReady()
            if isSendingAudio { finishReadyInputs() }
        case .audioChunk(let data):
            lastServerEventAt = clock.now
            lastContentAt[lang] = clock.now
            handleAudioChunk(data, from: lang)
        case .inputLanguage(let code):
            noteInputLanguage(code, from: lang)
            // Codes are crossed-direction evidence now, so a
            // code event must re-derive like an output event does — a late
            // foreign settle has to clear a provisional homeSpoken BEFORE
            // the release flushes audio for it, and late crossed votes have
            // to be able to correct the translator (#84 review).
            turn.noteOutputs(outputs, inputs: inputs, at: clock.now)
            reportDirectionIfChanged()
        case .captionPreview(let preview):
            guard engine == .soniox, speechHeardThisTurn, !turn.hasCommitted else { return }
            if let code = preview.source, let source = Lang(rawValue: code), activePair.contains(source) {
                previewSource = source
            }
            // Provisional direction follows labelled speech. A translation
            // may arrive later in a frame without any new source words.
            guard let source = previewSource else { return }
            let target = source == turn.home ? turn.partner : turn.home
            let original = turn.bestTranscript(from: inputs) + preview.spoken
            let translated = (outputs[target] ?? "") + (preview.translations[target.rawValue] ?? "")
            onReaderDraft?(ReaderDraft(
                original: original.trimmingCharacters(in: .whitespacesAndNewlines),
                translation: translated.trimmingCharacters(in: .whitespacesAndNewlines),
                fromHome: source == turn.home))
        case .outputLanguage:
            break
        case .inputTranscript(let text):
            lastServerEventAt = clock.now
            lastContentAt[lang] = clock.now
            noteServerRecovered()
            // The straggler rule the codes gate has had since 2026-07-29,
            // extended to the transcript itself: a fragment arriving while
            // the mic has heard NO speech this turn cannot be new speech —
            // it is the previous turn still echoing out of the server.
            // These used to rebuild per-turn state after the commit's reset,
            // and the idle timers finalized them into a second, partial
            // bubble: same side, strict prefixes of the committed turn
            // (GitHub #39). NOT a post-commit cooldown — a genuine instant
            // reply arrives with mic energy, sets the flag, and passes.
            guard speechHeardThisTurn else {
                diag("turn", "[\(lang.rawValue)] input transcript ignored (no speech this turn): \(text.prefix(40))")
                return
            }
            inputs[lang, default: ""] += text
            let id = noteInputActivity()
            onPartialInput?(turn.bestTranscript(from: inputs))
            resetInputIdleTimer(for: id)
        case .outputTranscript(let text):
            // Same gate, output side: a model with no speech to translate
            // this turn is repeating the LAST turn (the #39 repro's second
            // bubble carried the previous translation verbatim). The
            // committed translator's late AUDIO still plays through the
            // linger window — that path is release-gated and unaffected.
            guard speechHeardThisTurn else {
                diag("turn", "[\(lang.rawValue)] output transcript ignored (no speech this turn): \(text.prefix(40))")
                return
            }
            lastContentAt[lang] = clock.now
            outputs[lang, default: ""] += text
            turnCoordinator.noteOutput(at: clock.now)
            // A session translating is the authoritative direction signal —
            // the German session really translates only non-German input.
            turn.noteOutputs(outputs, inputs: inputs, at: clock.now)
            reportDirectionIfChanged()
        case .turnComplete:
            break
        case .interrupted:
            // Diagnostic only, deliberately: this changes no behaviour yet.
            // The count is the whole point — it says how much superseded
            // audio is sitting in the queue at the moment the server says
            // it is superseded, which is what will be heard as a false
            // start when the turn commits. A line with a non-zero count is
            // #112 caught in the act; no lines at all means this model does
            // not send the signal and the fix must come from somewhere
            // else. GitHub #112.
            diag("turn", "[\(lang.rawValue)] server INTERRUPTED its response — \(pendingOutput[lang]?.count ?? 0) held chunks now superseded")
        case .heartbeat:
            // A pong: the engine is reachable even though nobody is talking.
            // Liveness only — not content, so the mute watch (#139) still
            // judges a session by what it transcribes.
            lastServerEventAt = clock.now
            noteServerRecovered()
        case .usage:
            // Recorded upstream in makeSession's callback (the one recording
            // point — GitHub #4); here a usage frame only proves liveness.
            lastServerEventAt = clock.now
            noteServerRecovered()
        case .raw(let text):
            diag("session", "[\(lang.rawValue)] raw: \(text.prefix(300))")
        case .closed(let expected):
            // Whatever replaces this session cannot listen until its own
            // setupComplete. Leaving the language in `readySessions` was the
            // GitHub #15 bug: the fresh WebSocket received realtimeInput
            // mid-handshake on every goAway renewal.
            readySessions.remove(lang)
            if expected {
                // A goAway: the server announced the duration limit and we
                // closed on cue. Nothing is wrong, so reconnect immediately —
                // any delay here is dead air mid-conversation.
                dropBackoff[lang] = 0
                reconnect(lang)
            } else {
                // An abrupt post-handshake drop. Previously this took the same
                // immediate path, so a connection that kept completing its
                // handshake and then dying — a cell handoff, a train, a lift —
                // reconnected with no cooldown for as long as the flakiness
                // lasted. Back off instead. GitHub #3.
                scheduleDropReconnect(lang)
            }
        case .error(let message):
            diag("session", "[\(lang.rawValue)] ERROR: \(message)")
            dead.insert(lang)
            readySessions.remove(lang)
            // A retry lands seconds later at the earliest; audio held from
            // before the error would arrive stale into a turn whose timers
            // have moved on. Dropping it is the lesser loss. GitHub #15.
            pendingReplacementAudio[lang] = nil
            onError?("\(lang): \(message)")
            scheduleSessionRetry(lang)
            // One failed session must not hold the mic shut for the two
            // that work — open (degraded) rather than spin forever (R8).
            openMicIfReady()
        case .debug(let message):
            diag("session", "[\(lang.rawValue)] \(message)")
        }
    }

    /// Open the mic once every session that is still alive has completed
    /// setup. Dead sessions don't count toward the requirement — one failed
    /// handshake in the pair must not leave the app connecting forever while
    /// speech silently overflows the pending buffer.
    private func openMicIfReady() {
        let required = sessions.count - dead.count
        guard !anySessionReady, required > 0,
              readySessions.subtracting(dead).count >= required else { return }
        anySessionReady = true
        isSendingAudio = true
        diag("audio", "mic OPEN (all ready); flushing \(pendingAudio.count) buffered chunks")
        setActivity(.idle)
        flushPendingAudio()
    }

    /// After a session error, try to bring that language back with backoff
    /// (R7). Attempts reset on a successful setup, so only persistently
    /// failing sessions stay dead — and their error stays on screen.
    /// Every session in the pair is dead and nothing is left to retry, so stop
    /// claiming to be connecting.
    ///
    /// Without this the app sat with the spinner up forever while showing a
    /// connection error at the same time — two contradictory signals, and no
    /// hint that the fix was to tap the (still "connecting") button. The
    /// realistic trigger is no network at launch, which for this app means the
    /// moment Heiko lands. SPEC R8: never sit in a state where speaking does
    /// nothing; recover, or say so. GitHub #4.
    private func failIfPairIsDead() {
        guard isRunning, !activePair.isEmpty, activePair.isSubset(of: dead) else { return }
        guard activePair.allSatisfy({ retryAttempts[$0, default: 0] >= sessionRetryDelays.count }) else { return }
        diag("session", "pair is dead and retries are exhausted — stopping rather than showing 'Verbinde…' forever")
        let notify = onSessionsExhausted
        stopSession()
        notify?()
    }

    private func scheduleSessionRetry(_ lang: Lang) {
        let attempts = retryAttempts[lang, default: 0]
        guard attempts < sessionRetryDelays.count else {
            failIfPairIsDead()
            return
        }
        retryAttempts[lang] = attempts + 1
        let token = registry.token(for: lang)
        clock.schedule(after: sessionRetryDelays[attempts]) { [weak self] in
            guard let self, self.isRunning, self.dead.contains(lang),
                  self.registry.isCurrent(token, for: lang) else { return }
            self.dead.remove(lang)
            self.reconnect(lang)
        }
    }

    /// Reconnect after an abrupt post-handshake drop, with an escalating
    /// cooldown.
    ///
    /// Deliberately NOT capped the way `scheduleSessionRetry` is. That path
    /// gives up after three attempts because a pre-handshake failure usually
    /// means something permanently wrong (bad key, no route). A socket that
    /// completes its handshake and then drops is the opposite: the network is
    /// there and intermittent. The person holding this phone is abroad,
    /// relying on it to order lunch, and a translator that permanently stopped
    /// trying after 17 seconds in a lift would be useless. So the delay
    /// escalates and then holds — slow enough never to storm, persistent
    /// enough to recover whenever the network does. GitHub #3.
    private func scheduleDropReconnect(_ lang: Lang) {
        let step = dropBackoff[lang, default: 0]
        let delay = dropReconnectDelays[min(step, dropReconnectDelays.count - 1)]
        dropBackoff[lang] = step + 1
        diag("session", "[\(lang.rawValue)] abrupt drop — reconnecting in \(delay)s (attempt \(step + 1))")
        // The token pins this timer to the session it was armed FOR. Guarding
        // on isRunning alone was a real bug (GitHub #20): mute during the
        // delay, then unmute, and isRunning is true again — the stale timer
        // fired into the fresh run and REPLACED a healthy session, because
        // start() had also reset `dead`, so every guard passed. The retry path
        // above was safe only by accident (its dead-guard fails after a
        // restart); this one had no such accident.
        let token = registry.token(for: lang)
        clock.schedule(after: delay) { [weak self] in
            guard let self, self.isRunning,
                  self.registry.isCurrent(token, for: lang) else { return }
            self.reconnect(lang)
        }
    }

    private func reconnect(_ lang: Lang) {
        guard isRunning, !dead.contains(lang), activePair.contains(lang) else { return }
        // Belt to the .closed handler's braces: whatever path reached here,
        // the replacement is not ready until it says so. GitHub #15.
        readySessions.remove(lang)
        // Close the instance being replaced. On the .error path the old
        // transport is not necessarily dead (an error frame is not a closed
        // socket), and close() is also what invalidates its URLSession —
        // without this, the orphan stayed retained forever with whatever
        // socket state it still had. Same one-line discipline the #1 fix
        // added to start(). GitHub #19.
        sessions[lang]?.close()
        let session = makeSession(lang, apiKey: liveAPIKey)
        sessions[lang] = session
        session.connect()
        diag("session", "[\(lang.rawValue)] reconnected")
    }

    private func noteInputLanguage(_ code: String, from session: Lang) {
        // Codes that arrive while the mic has heard nothing this turn are
        // stragglers from the previous turn by construction — one device
        // run showed them settling the NEXT turn's language during 8s of
        // silence, vetoing the German that followed (2026-07-29 15:03).
        guard speechHeardThisTurn else {
            diag("turn", "language code \(code) [\(session.rawValue)] (ignored: no speech this turn)")
            return
        }
        // The reporting session is in the log line because it is now part of
        // the decision (the per-session crossed evidence) — a device log that
        // shows only the code cannot distinguish the crossed mis-hearing
        // pattern from an ordinary settle (#83, and #81's spirit).
        diag("turn", "language code \(code) [\(session.rawValue)]")
        if turn.noteInputLanguage(code, from: session, at: clock.now) != nil {
            setActivity(.understanding)
        }
    }

    /// Publish the turn's direction the moment it's known — and only then.
    private func reportDirectionIfChanged() {
        let current: Bool? = turn.direction.map { $0 == .homeSpoken }
        guard lastReportedDirection == nil || lastReportedDirection! != current else { return }
        lastReportedDirection = current
        diag("turn", "direction → \(current.map { $0 ? "home" : "foreign" } ?? "undecided")")
        onDirection?(current)
    }

    private func handleAudioChunk(_ data: Data, from lang: Lang) {
        let rms = Self.rms(of: data)
        // Audio IS output. The finalize gate (output quiet ≥ outputQuietPause) used to
        // watch only transcript events, so a turn could finalize while its
        // translation audio was still streaming in — and the reset dropped
        // the rest of the sentence.
        if rms > speechRMSThreshold { turnCoordinator.noteOutput(at: clock.now) }

        // Home-session audio corroborates the transcript signal, but only
        // once the transcript itself is substantial — a false start must not
        // flip the turn's direction. (`turn.home`, not `.de` — the hardcode
        // predated configurable pairs and silently disabled this
        // corroboration for any non-German home; latent until now because
        // Heiko's home is German, same class as #38.)
        if lang == turn.home, rms > speechRMSThreshold {
            turn.noteOutputs(outputs, inputs: inputs, at: clock.now)
            reportDirectionIfChanged()
        }

        // The straggling tail of the JUST-committed turn's translation:
        // play it through, and drop the other session's stale audio —
        // buffering either would misfile last turn's sound into this one.
        if let lingering = lingeringTranslator {
            if clock.now >= lingerUntil
                || clock.now.timeIntervalSince(turnCoordinator.lastInputAt) < 1.0 {
                lingeringTranslator = nil   // window over, or new speech owns the buffers again
            } else if lang == lingering {
                if rms > speechRMSThreshold { play(pcm24kChunk: data) }
                return
            } else {
                return
            }
        }

        // Every current-turn chunk stays recoverable until commit. A
        // provisional translator is not permission to speak: late language
        // evidence can still clear or change it, and PCM handed to `play()`
        // cannot be recalled. `finalizeTurn` releases only
        // `turn.committedTranslator`.
        if pendingOutput[lang, default: []].count < maxPendingOutputChunks {
            pendingOutput[lang, default: []].append(data)
        }
    }

    /// Release queued PCM only after `TurnLogic.commit` has made the side
    /// immutable. This is intentionally the sole current-turn path to
    /// `play()`: the linger path above belongs to an already committed turn.
    private func releaseCommittedOutput(for translator: Lang) {
        guard turn.committedTranslator == translator else { return }
        let queued = pendingOutput[translator] ?? []
        pendingOutput = [:]
        guard !queued.isEmpty else { return }
        diag("turn", "releasing \(queued.count) held translation chunks at commit")
        for chunk in queued where Self.rms(of: chunk) > speechRMSThreshold {
            play(pcm24kChunk: chunk)
        }
    }

    /// Called whenever the person's speech progresses. Restarts the clock
    /// that decides when they've finished.
    private var pathMonitorStarted = false
    private func startPathMonitorIfNeeded() {
        guard !pathMonitorStarted else { return }
        pathMonitorStarted = true
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                self.pathIsOnline = path.status == .satisfied
                diag("session", "network path: \(path.status == .satisfied ? "online" : "OFFLINE") (\(path.isExpensive ? "cellular/expensive" : "unmetered")\(path.isConstrained ? ", low-data-mode" : ""))")
                self.publishQuality()
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    /// The uplink can starve without a single local error: sockets connect,
    /// sends buffer into TCP, and the server simply never answers. Grade the
    /// connection every heartbeat and keep the UI's banner truthful.
    private func checkServerSilence() {
        guard isRunning, isSendingAudio, anySessionReady else { return }
        let silence = clock.now.timeIntervalSince(lastServerEventAt)
        if silence > serverSilenceLimit, !reportedServerSilence {
            reportedServerSilence = true
            diag("session", "server SILENT for \(Int(silence))s while streaming (peak mic \(Int(peakMicRMS))) — starved uplink or server issue")
        }
        publishQuality()
    }

    /// A session that connected and then never spoke, while its partner did.
    ///
    /// **Measured on device 2026-08-17 (build 2.4.65).** The `de` session
    /// completed its handshake and `setupComplete`, then produced ZERO
    /// transcripts and zero audio for the whole run. Every turn therefore
    /// lacked a home translation, the codes-veto fired correctly on each one,
    /// and 20 of 21 turns were rejected over four minutes. Nothing detected
    /// it: the startup watchdog only checks that sessions become READY, and
    /// `checkServerSilence` watches the newest event from ANY session, so a
    /// healthy partner kept that clock fresh the entire time. The one signal
    /// that would have caught it — one side empty while the other talks — was
    /// visible in every log line and consulted by nothing.
    ///
    /// The discriminator is the partner's liveness, not a bare timeout. Both
    /// sessions transcribe the same microphone, so in a healthy run both
    /// report input transcripts for every turn; only OUTPUT is legitimately
    /// one-sided. Requiring positive evidence that another session is
    /// currently producing is what separates "this one is broken" from
    /// "nobody has said anything yet", and it is why this can run on a plain
    /// 1Hz beat without a special case for silence, startup, or a long pause.
    private func checkForMuteSession() {
        guard isRunning, isSendingAudio else { return }
        let mute = SessionLiveness.muteSessions(ready: readySessions,
                                                lastContentAt: lastContentAt,
                                                readyAt: readyAt,
                                                reconnects: muteReconnects,
                                                now: clock.now)
        for lang in mute {
            let attempts = muteReconnects[lang, default: 0] + 1
            muteReconnects[lang] = attempts
            diag("session", "[\(lang.rawValue)] MUTE while its partner kept talking "
                 + "— reconnecting (\(attempts)/\(SessionLiveness.maxReconnects))")
            // Clear both clocks so the replacement is judged from scratch
            // rather than inheriting the dead instance's silence and being
            // torn down again on the next beat.
            lastContentAt[lang] = nil
            readyAt[lang] = nil
            reconnect(lang)
        }
    }

    /// Hysteresis so the banner doesn't flap: degrading is immediate,
    /// recovering needs three consecutive healthy beats.
    private func publishQuality() {
        let silence = clock.now.timeIntervalSince(lastServerEventAt)
        let current: ConnectionQuality
        if !pathIsOnline {
            current = .offline
        } else if isRunning, isSendingAudio, anySessionReady, silence > serverSilenceLimit {
            current = .silent
        } else if isRunning, isSendingAudio, anySessionReady, silence > 3.0 {
            current = .degraded
        } else {
            current = .good
        }
        if current == .good, reportedQuality != .good {
            goodBeats += 1
            guard goodBeats >= 3 else { return }
        } else {
            goodBeats = 0
        }
        guard current != reportedQuality else { return }
        reportedQuality = current
        diag("session", "connection quality → \(current)")
        onConnectionQuality?(current)
    }

    private func noteServerRecovered() {
        guard reportedServerSilence else { return }
        reportedServerSilence = false
        diag("session", "server responding again")
        onServerRecovered?()
    }

    private func noteInputActivity() -> TurnCoordinator.ID {
        let id = turnCoordinator.noteInput(at: clock.now)
        lingeringTranslator = nil   // new speech owns the buffers again
        armSpeechEndClock(for: id)
        return id
    }

    /// The turn is (still) live: clear the stop and restart the idle clock.
    /// Shared by transcript activity and the #83 mic-resume path, so the two
    /// cannot drift. The clock is armed *for a turn*, so a timer that
    /// survives a reset finds itself stale rather than acting on whatever
    /// turn happens to be current when it fires.
    private func armSpeechEndClock(for id: TurnCoordinator.ID) {
        turnCoordinator.reopenSpeech(for: id)
        speechEndTimer?.invalidate()
        speechEndTimer = clock.schedule(after: SpeechEndPolicy.transcriptIdleThreshold) { [weak self] in
            self?.speakerStopped(for: id)
        }
    }

    /// GitHub #83: a loud mic between "speaker stopped" and the commit means
    /// the stop was premature — the person is still talking. Un-stop and let
    /// the normal clock re-decide; deliberately NOT noteInputActivity, whose
    /// `lastInputAt` is server-transcript timing and feeds the linger and
    /// finalize decisions. If the resumed speech never transcribes, the
    /// clock re-runs the stop one transcriptIdleThreshold later and commits what
    /// than today, and the deferral now sees the ongoing loudness.
    /// One loud mic buffer (above `micSpeechRMSFloor`), wherever it lands
    /// in the turn's life. Named so the tap and the test seam share it.
    private func noteLoudMicSample() {
        speechHeardThisTurn = true
        lastLoudMicAt = clock.now
        if SpeechEndPolicy.speechResumesTurn(speakerHasStopped: turnCoordinator.speakerHasStopped,
                                             isPlayingOutput: isPlayingOutput) {
            resumeStoppedTurn()
        }
    }

    /// Only the turn that is actually current can be resumed. Without a
    /// current turn there is nothing to un-stop, and the loud buffer is just
    /// room noise between turns.
    private func resumeStoppedTurn() {
        guard let id = turnCoordinator.currentID else { return }
        diag("turn", "speaker resumed during the commit window — un-stopping (GitHub #83)")
        armSpeechEndClock(for: id)
    }

    private func speakerStopped(for id: TurnCoordinator.ID, deferredSince: Date? = nil) {
        guard isRunning, turnCoordinator.isCurrent(id), !turnCoordinator.speakerHasStopped else { return }
        if !SpeechEndPolicy.mayRelease(
            now: clock.now,
            lastLoudMicAt: lastLoudMicAt,
            deferredSince: deferredSince
        ) {
            let since = deferredSince ?? clock.now
            if deferredSince == nil {
                diag("turn", "speaker-stop deferred — mic still hears speech")
            }
            speechEndTimer?.invalidate()
            speechEndTimer = clock.schedule(after: SpeechEndPolicy.recheckInterval) { [weak self] in
                self?.speakerStopped(for: id, deferredSince: since)
            }
            return
        }
        guard turnCoordinator.confirmSpeakerStopped(for: id) else { return }
        diag("turn", "speaker stopped — waiting for committed translation audio")
        // Re-evaluate first: the home-silence confirm is time-based, and on a
        // laggy connection the whole translation can arrive in one burst
        // shorter than the confirm window — no later event ever re-checks,
        // and the held audio never plays (measured 2026-07-29, turn 1).
        turn.noteOutputs(outputs, inputs: inputs, at: clock.now)
        reportDirectionIfChanged()
        startDirectionRecheck(for: id)
    }

    /// While translated audio sits in `pendingOutput` waiting for a
    /// direction, keep re-evaluating on a clock — the confirm window can
    /// elapse without any new server event to trigger it.
    private func startDirectionRecheck(for id: TurnCoordinator.ID) {
        directionRecheckTimer?.invalidate()
        directionRecheckTimer = clock.schedule(after: 0.25, repeats: true) { [weak self] in
            guard let self else { return }
            guard self.isRunning, self.turnCoordinator.isCurrent(id),
                  self.turnCoordinator.speakerHasStopped else {
                self.stopDirectionRecheck()
                return
            }
            self.turn.noteOutputs(self.outputs, inputs: self.inputs, at: self.clock.now)
            self.reportDirectionIfChanged()
            if self.turn.direction != nil {
                self.stopDirectionRecheck()
            }
        }
    }

    private func stopDirectionRecheck() {
        directionRecheckTimer?.invalidate()
        directionRecheckTimer = nil
    }

    private static func rms(of pcm16: Data) -> Double {
        let count = pcm16.count / MemoryLayout<Int16>.size
        guard count > 0 else { return 0 }
        var sumSquares = 0.0
        pcm16.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let s = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)))
                sumSquares += s * s
            }
        }
        return (sumSquares / Double(count)).squareRoot()
    }

    /// Mark that a translation is playing; when it's been quiet for the tail
    /// timeout, that's the end of the turn — report it and get ready for the
    /// next one.
    /// If speech stops and no translated audio ever arrives (e.g. we picked
    /// a session that stays silent), still finalize the turn so `translator`
    /// can't go stale and swallow the next utterance.
    private func resetInputIdleTimer(for id: TurnCoordinator.ID) {
        inputIdleTimer?.invalidate()
        inputIdleTimer = clock.schedule(after: inputIdleTimeout) { [weak self] in
            guard let self, self.turnCoordinator.isCurrent(id), !self.isPlayingOutput else { return }
            // Same rule as the output-tail path: a translation still
            // arriving means the turn isn't over.
            guard self.turnMayFinalize(id) else {
                self.resetInputIdleTimer(for: id)
                return
            }
            self.finalizeTurn(for: id)
        }
    }

    private func finalizeTurn(for requestedID: TurnCoordinator.ID? = nil) {
        // A timer Task already on the main queue can land here after the
        // mute tore everything down — no late bubbles, no late audio.
        guard isRunning,
              let id = requestedID ?? turnCoordinator.currentID,
              turnCoordinator.isCurrent(id)
        else { return }
        inputIdleTimer?.invalidate()
        inputIdleTimer = nil
        deferralTimer?.invalidate()
        deferralTimer = nil
        // A committed turn stays alive until its output tail is quiet. The
        // timer below comes back through here to perform the actual reset;
        // calling `commit` a second time would turn a successful turn into an
        // "already committed" rejection and lose its state.
        if turn.hasCommitted {
            resetForNextUtterance()
            onPartialInput?("")
            reportDirectionIfChanged()
            setActivity(.idle)
            return
        }
        emitUtterance()
        // The commit itself can be what resolves the direction (its home
        // branch needs no confirm window). Any audio still held for that
        // turn may play NOW — but only through the committed-translator
        // gate, never a provisional direction.
        if let t = turn.committedTranslator {
            reportDirectionIfChanged()
            releaseCommittedOutput(for: t)
            // On a starved uplink the translation TEXT can commit whole
            // seconds before its audio arrives. Let the translator's late
            // chunks play straight through for a grace window instead of
            // misfiling them into the next turn's buffers.
            lingeringTranslator = t
            lingerUntil = clock.now.addingTimeInterval(2.5)
            markOutputActive(for: id)
            return
        }
        // The decision itself lives in FinalizePolicy so the L3 harness runs
        // THIS rule rather than its own copy — the harness had no deferral at
        // all, which made the release gate report swallowed turns the app
        // would have recovered. GitHub #21.
        let outcome = finalizePolicy.decide(committed: turn.hasCommitted,
                                            rejectReason: turn.lastRejectReason)
        if outcome == .waitForTranslation {
            let reason = turn.lastRejectReason ?? "?"
            diag("turn", "finalize DEFERRED (\(reason)) — waiting for the missing translation, attempt \(finalizePolicy.deferrals)/\(FinalizePolicy.maxDeferrals)")
            deferralTimer = clock.schedule(after: FinalizePolicy.deferralInterval) { [weak self] in
                guard let self, self.isRunning, self.turnCoordinator.isCurrent(id) else { return }
                // If new speech started meanwhile, the normal timers own
                // the turn again — don't force-finalize mid-sentence. The
                // rule and its clock live in FinalizePolicy so the harness
                // runs THIS one. GitHub #21.
                guard FinalizePolicy.deferredRetryIsDue(now: self.clock.now,
                                                        lastInputAt: self.turnCoordinator.lastInputAt),
                      self.turnMayFinalize(id)
                else { return }
                self.finalizeTurn(for: id)
            }
            return
        }
        // The turn is being abandoned. Everything that could still have
        // arrived has been waited for, so this is the last moment anyone can
        // be told — and the one place BOTH ways of losing a turn arrive:
        //
        //   - the evidence contradicted itself (`turn.abstained`), and
        //   - the deferral ladder ran out with nothing to show.
        //
        // Told in one place rather than at each rejection, because the user
        // outcome is identical and the difference is diagnostic. Notifying at
        // the rejection site instead would have fired three extra times per
        // turn, once per deferral, for a translation still on its way.
        //
        // Measured 2026-08-19 (#139): the home session went mute, so every
        // turn the other person spoke deferred three times and vanished. The
        // app showed nothing for a minute — which is the failure #152 is
        // about, reached by the route the first slice did not cover.
        //
        // Gated on having actually heard something. A turn with no transcript
        // at all was never a turn anyone took, and asking a quiet room to
        // repeat itself is worse than saying nothing.
        if Self.turnHeardSpeech(inputs) {
            diag("turn", "turn unresolved — asking for a repeat (\(turn.abstained ? "abstained" : "nothing arrived"))")
            onTurnUnresolved?()
        }
        resetForNextUtterance()
        // Clear the live provisional line even when the turn produced no
        // bubble (e.g. no translation ever arrived) — otherwise the faded
        // "still working" text lingers on screen forever (SPEC §5.1).
        onPartialInput?("")
        reportDirectionIfChanged()   // back to "undecided" for the next turn
        setActivity(.idle)
    }

    /// A committed translation may finish playing only after both the input
    /// and output streams are quiet. This timer never releases PCM; it merely
    /// preserves the committed turn long enough for its tail, then returns to
    /// `finalizeTurn` for cleanup.
    private func markOutputActive(for id: TurnCoordinator.ID) {
        guard turnCoordinator.isCurrent(id) else { return }
        isPlayingOutput = true
        setActivity(.translating)
        outputActivityTimer?.invalidate()
        outputActivityTimer = clock.schedule(after: outputTailTimeout) { [weak self] in
            guard let self, self.turnCoordinator.isCurrent(id) else { return }
            if !self.turnMayFinalize(id) {
                self.markOutputActive(for: id)
                return
            }
            self.isPlayingOutput = false
            self.finalizeTurn(for: id)
        }
    }

    /// Commit the turn to a bubble. `TurnLogic.commit` enforces SPEC §5.1's
    /// four conditions: language known, something said, translation present,
    /// and not already committed.
    private func emitUtterance() {
        let outputSummary = outputs.keys.sorted { $0.rawValue < $1.rawValue }.map { "\($0.rawValue)=\((outputs[$0] ?? "").count)" }.joined(separator: " ")
        // #32: which of several mutually exclusive reasons produced this
        // direction. On device the log showed only that `direction → home`
        // never fired, which cannot tell a partner settle barring home from
        // the home session producing a real translation from no plurality
        // inside the settle window — and those want opposite fixes. The
        // ratio is the one `homeIsRealTranslation` actually weighs, printed
        // beside the floor it is compared against, so the log says whether
        // that branch decided rather than leaving it to be inferred.
        let homeLen = (outputs[turn.home] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count
        let partnerLen = (outputs[turn.partner] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count
        let ratio = partnerLen > 0 ? Double(homeLen) / Double(partnerLen) : Double.infinity
        let floor = TurnLogic.floors(for: turn.home).ratio
        // Read AFTER `commit`, not before: commit is what resolves the
        // direction, so a summary taken beforehand would describe the state
        // going in rather than the one that produced the outcome — and on a
        // rejection the two differ.
        func why() -> String {
            "  why: \(turn.decisionSummary) "
                + "outLen[home=\(homeLen) partner=\(partnerLen)] "
                + "ratio=\(partnerLen > 0 ? String(format: "%.2f", ratio) : "n/a") floor=\(String(format: "%.2f", floor))"
                + " echoShare=\(String(format: "%.3f", TurnLogic.echoShare(of: outputs[turn.home] ?? "", inputs: inputs)))"
        }
        // What each session SAID, beside what each HEARD. The heard[] line
        // has existed for a while; the outputs were only ever logged as
        // lengths, and length is the one thing that cannot answer #32.
        //
        // The open question there is not how MUCH the home output overlaps
        // its input but WHICH tokens do: a half-translation shares the home
        // function words it left alone (ist, mein), a genuine translation
        // shares the names that survived it (Sue, Johnny, Cash). Both score
        // in the same band — 0.429 against 0.300 — which is why the 2026-08-14
        // threshold attempt failed and had to be reverted. Deciding between
        // them needs the words, so the words are logged.
        //
        // Same escaping and quoting as the heard[] line, so an empty or
        // multi-line output stays one entry.
        func said() -> String {
            let parts = activePair.sorted { $0.rawValue < $1.rawValue }.map { lang in
                "said[\(lang.rawValue)] \"\(Self.escapedDiagnosticTranscript(outputs[lang] ?? ""))\""
            }.joined(separator: "   ")
            return "  \(parts)"
        }
        guard let bubble = turn.commit(inputs: inputs, outputs: outputs) else {
            diag("turn", "commit REJECTED: \(turn.lastRejectReason ?? "?") (outputs \(outputSummary), direction \(String(describing: turn.direction)))")
            diag("turn", Self.inputTranscriptDiagnosticLine(inputs: inputs, sessions: activePair))
            diag("turn", said())
            diag("turn", why())
            return
        }
        diag("turn", "commit \(bubble.isHome ? "RIGHT/home" : "LEFT/foreign") via \(turn.translator?.rawValue ?? "?") | \(bubble.original.prefix(60)) → \(bubble.translation.prefix(60))")
        diag("turn", Self.inputTranscriptDiagnosticLine(inputs: inputs, sessions: activePair))
        diag("turn", said())
        diag("turn", why())
        onUtterance?(bubble.original, bubble.translation, bubble.isHome)  // R2: side from spoken language
    }

    private func play(pcm24kChunk data: Data) {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(sampleCount)),
              let floatChannel = buffer.floatChannelData?[0]
        else { return }
        buffer.frameLength = AVAudioFrameCount(sampleCount)

        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<sampleCount {
                let sample = raw.loadUnaligned(fromByteOffset: i * MemoryLayout<Int16>.size, as: Int16.self)
                floatChannel[i] = Float(Int16(littleEndian: sample)) / 32768.0
            }
        }
        if inputReleased {
            // Never restart the voice-processing engine to play a late reply.
            do {
                if tailPlayer == nil {
                    #if DEBUG
                    let muted = audioGraphForTesting != nil
                    #else
                    let muted = false
                    #endif
                    tailPlayer = try CaptionPlayback(format: playbackFormat, muted: muted)
                }
                tailPlayer?.enqueue(buffer)
            } catch {
                diag("audio", "output-only playback unavailable")
            }
        } else {
            playerNode.scheduleBuffer(buffer)
        }
    }
}

/// The mic converter and the format it was built for, owned outside any actor.
///
/// These two values are read and written from the AVAudioEngine tap block,
/// which runs on the real-time audio render thread — `installTap` stores the
/// block and the engine invokes it directly, a path that never goes through
/// Swift's actor executor. They used to be stored properties of the
/// `@MainActor` service, so the render thread mutated them while the main
/// actor rebuilt the audio path from `startAudioIO()`/`stopAudioIO()` — which
/// the mic watchdog does on real hardware, by design, whenever the first tap
/// delivers zero buffers. Nothing forced those accesses onto one thread, and
/// "minimal" concurrency checking does not flag a closure handed to a C
/// callback API, so it compiled clean. GitHub #2.
///
/// The compare-and-rebuild is one atomic step under the lock, which also
/// closes the check-then-act window the old inline code had.
final class MicConverterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    func set(_ converter: AVAudioConverter?, inputFormat: AVAudioFormat?) {
        lock.lock()
        defer { lock.unlock() }
        self.converter = converter
        self.inputFormat = inputFormat
    }

    /// A converter matching `format`, rebuilt if the incoming buffer's format
    /// has changed out from under us (a mid-flight route change would
    /// otherwise silently kill capture). `nil` only if one cannot be built.
    func converter(for format: AVAudioFormat,
                   target: AVAudioFormat) -> (converter: AVAudioConverter, didRebuild: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        if let converter, format == inputFormat {
            return (converter, false)
        }
        guard let rebuilt = AVAudioConverter(from: format, to: target) else { return nil }
        converter = rebuilt
        inputFormat = format
        return (rebuilt, true)
    }
}
