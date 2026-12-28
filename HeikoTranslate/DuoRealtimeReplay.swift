#if DEBUG
import AVFoundation
import SwiftUI

/// The output node stays wired so server audio traverses the real playback path.
/// Input comes exclusively from PCM supplied by the runner. No input node is accessed.
final class DuoReplayAudioGraph: AudioGraphControlling {
    private let output: RealAudioGraph
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private var receive: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?

    init(output: RealAudioGraph) { self.output = output }

    func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback)
        try session.setActive(true)
    }
    func enableVoiceProcessing() throws {}
    func wirePlayer() { output.wirePlayer() }
    func startEngine() throws { try output.startEngine() }
    func inputFormat() -> AVAudioFormat { format }
    func installTap(_ block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) { receive = block }
    func removeTap() { receive = nil }
    func startPlayback() { output.startPlayback() }
    func stopPlaybackAndEngine() { output.stopPlaybackAndEngine() }
    func deactivateSession() { output.deactivateSession() }
    func feed(_ buffer: AVAudioPCMBuffer) {
        receive?(buffer, AVAudioTime(hostTime: mach_absolute_time()))
    }
}

struct DuoReplayLauncher: View {
    @State private var needsKey = ProcessInfo.processInfo.arguments.contains("-DuoRequireKey")

    // A replay must explicitly name its provider. Never send fixtures to a
    // stored preference when the command is missing or misspells its engine.
    static func engine(arguments: [String]) -> TranslationEngine? {
        guard let index = arguments.firstIndex(of: "-" + TranslationEngine.defaultsKey),
              arguments.indices.contains(index + 1),
              let selection = TranslationEngine(rawValue: arguments[index + 1]),
              selection == .openAIRealtime || selection == .soniox,
              !arguments.contains("-DuoRequireKey") || selection == .openAIRealtime
        else { return nil }
        return selection
    }

    var body: some View {
        if let engine = Self.engine(arguments: ProcessInfo.processInfo.arguments) {
            if needsKey {
                DuoOpenAISetup(lang: .de) { needsKey = false }
            } else {
                DuoRealtimeReplay(expectedEngine: engine)
            }
        } else {
            Text("Gerätetest · Konfiguration prüfen")
        }
    }
}

struct DuoRealtimeReplay: View {
    let expectedEngine: TranslationEngine
    @StateObject private var model = ConversationViewModel()
    @State private var status = "Gerätetest · synthetische Sprache"
    @Environment(\.scenePhase) private var phase
    @State private var started = false
    @State private var bothDisplays = ProcessInfo.processInfo.arguments.contains("-DuoBothDisplays")
    @State private var innerCounts = Set<Int>()
    @State private var coverCounts = Set<Int>()

    var body: some View {
        VStack {
            if bothDisplays {
                DuoCaptureInterface(lang: .de, stop: { bothDisplays = false },
                                    partner: DuoPartnerDisplay(model: model, sharingFrom: 0,
                                                               reportCount: { coverCounts.insert($0) }))
                DuoReaderView(frame: DuoFrame(model: model, sharingFrom: 0), reader: .home, design: .captions)
                    .onChange(of: model.messages.count, initial: true) { _, count in innerCounts.insert(count) }
            } else {
                DuoTabletop(frame: DuoFrame(model: model, sharingFrom: 0))
            }
            Text(status).font(.footnote)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .task(id: phase) {
            guard phase == .active, !started else { return }
            started = true
            await run()
        }
    }

    @MainActor private func run() async {
        let documents = URL.documentsDirectory
        let resultURL = documents.appending(path: "duo-replay-result.json")
        let graph = model.configureSyntheticReplay()
        let previousIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            model.finishSyntheticReplay()
            UIApplication.shared.isIdleTimerDisabled = previousIdle
        }
        var result = "timeout"
        var completedInputs = 0
        var sawHandshake = false
        var sentAt: [ContinuousClock.Instant] = []
        var commitDelayMS: [Int] = []
        do {
            guard model.homeLang == .de, model.partnerLang == .en,
                  model.engine == expectedEngine,
                  model.messages.isEmpty else { throw ReplayError.configuration }
            let files = try ["de", "en"].map {
                let file = try AVAudioFile(forReading: documents.appending(path: "duo-replay-\($0).wav"))
                guard file.processingFormat == graph.format, file.length > 0 else { throw ReplayError.format }
                return file
            }
            // 20 ms frames, including silence during setup, turn boundaries and the final drain.
            let frames: AVAudioFrameCount = 320
            guard let silence = AVAudioPCMBuffer(pcmFormat: graph.format, frameCapacity: frames),
                  let pcm = AVAudioPCMBuffer(pcmFormat: graph.format, frameCapacity: frames)
            else { throw ReplayError.format }
            silence.frameLength = frames
            silence.floatChannelData![0].initialize(repeating: 0, count: Int(frames))
            await model.beginListening()
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(55)
            var quietUntil = clock.now + .seconds(1)
            var drainUntil: ContinuousClock.Instant?
            while clock.now < deadline {
                try Task.checkCancellation()
                if model.replayCredentialExpired { result = "expired_secret_key"; break }
                if !model.isListening || model.errorMessage != nil { result = "connection_or_start_error"; break }
                sawHandshake = sawHandshake || model.replayHandshakeReady
                if commitDelayMS.count < min(model.messages.count, sentAt.count) {
                    let delay = sentAt[commitDelayMS.count].duration(to: clock.now).components
                    commitDelayMS.append(Int(delay.seconds * 1000 + delay.attoseconds / 1_000_000_000_000_000))
                }
                let eligible = model.replayHandshakeReady && clock.now >= quietUntil
                    && completedInputs < files.count && model.messages.count >= completedInputs
                if eligible {
                    let file = files[completedInputs]
                    try file.read(into: pcm, frameCount: frames)
                    graph.feed(pcm)
                    if file.framePosition >= file.length {
                        sentAt.append(clock.now)
                        completedInputs += 1
                        quietUntil = clock.now + .seconds(2)
                    }
                } else {
                    graph.feed(silence)
                }
                if completedInputs == 2 && model.messages.count >= 2 {
                    if drainUntil == nil { drainUntil = clock.now + .seconds(3) }
                    if let drainUntil, clock.now >= drainUntil { result = "finished"; break }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        } catch is CancellationError {
            result = "interrupted"
        } catch {
            result = "fixture_or_configuration_error"
        }
        let frame = DuoFrame(model: model, sharingFrom: 0)
        let turns = frame.turns.map { turn in
            ["speaker": turn.fromHome ? "de" : "en", "de": frame.lines(turn, for: .home).primary,
             "en": frame.lines(turn, for: .partner).primary]
        }
        let report: [String: Any] = [
            "run": UserDefaults.standard.string(forKey: "DuoReplayID") ?? "",
            "result": result, "engine": model.engine.rawValue, "handshake": sawHandshake,
            "innerCounts": innerCounts.sorted(), "coverCounts": coverCounts.sorted(),
            "lastInputToCommitMS": commitDelayMS,
            "completedInputs": completedInputs, "serviceStarts": model.serviceStartCount, "turns": turns
        ]
        do {
            try JSONSerialization.data(withJSONObject: report).write(to: resultURL, options: .atomic)
            status = "Gerätetest · " + result
        } catch { status = "Gerätetest · Ergebnis konnte nicht gespeichert werden" }
    }

    private enum ReplayError: Error { case configuration, format }
}
#endif
