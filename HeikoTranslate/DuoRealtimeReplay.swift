#if DEBUG
import AVFoundation
import SwiftUI

/// The output node stays wired so server audio traverses the real playback path.
/// Input comes exclusively from PCM supplied by the runner. No input node is accessed.
final class DuoReplayAudioGraph: AudioGraphControlling {
    private let output: RealAudioGraph
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private var receive: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    private(set) var holds = 0
    private(set) var releases = 0
    var hasInput: Bool { receive != nil }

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
    func installTap(_ block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) { holds += 1; receive = block }
    func removeTap() { releases += 1; receive = nil }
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

/// Timestamp each SwiftUI reader independently. Only synthetic replay uses
/// this observer. No camera images, microphone samples or device clocks leave it.
private struct ReaderSamples {
    var counts = Set<Int>()
    var firstDraft = [Int: Double]()
    var changes = [Int: Int]()
    var commits = [Int: Double]()

    mutating func record(_ caption: DuoCaption?) {
        guard let caption else { counts.insert(0); return }
        let index = caption.ordinal
        let now = ProcessInfo.processInfo.systemUptime
        if caption.provisional {
            if firstDraft[index] == nil { firstDraft[index] = now }
            changes[index, default: 0] += 1
        } else {
            counts.insert(index + 1)
            if commits[index] == nil { commits[index] = now }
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
    @State private var inner = ReaderSamples()
    @State private var outer = ReaderSamples()
    @State private var cover = DuoCoverPolicy()
    @State private var autoActivated = false
    @State private var ownerPillTop: CGFloat?

    var body: some View {
        VStack {
            if bothDisplays {
                if autoActivated || cover.presentsAccessory(explicit: false, listening: model.isListening,
                                                            privateSheet: false) {
                    DuoCameraCaptions(model: model, sharingFrom: 0, openOwnerSettings: {},
                                      stop: { bothDisplays = false }, observe: { reader, caption in
                        if reader == .home { inner.record(caption) } else { outer.record(caption) }
                    })
                    .onAppear { autoActivated = true }
                } else {
                    Text("Gerätetest · Warte auf geöffnetes Gerät")
                }
            } else {
                DuoTabletop(frame: DuoFrame(model: model, sharingFrom: 0))
            }
            Text(status).font(.footnote)
        }
        .duoOwnerAtTop(bothDisplays && cover.posture == .open)
        .environment(\.measureDuoPill, { ownerPillTop = $0.minY })
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .observeDuoPosture { cover.posture = $0 }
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
            if bothDisplays {
                // Substitute only the owner's start gesture. The same hinge
                // policy and production accessory drive the two real views.
                for _ in 0..<100 where !cover.offersStart { try await Task.sleep(for: .milliseconds(50)) }
                guard cover.offersStart else { throw ReplayError.posture }
                cover.armed = true
            }
            func startHold() async throws {
                model.pressMic()
                for _ in 0..<100 where !model.isListening { try await Task.sleep(for: .milliseconds(10)) }
                guard model.isListening, graph.hasInput else { throw ReplayError.capture }
            }
            try await startHold()
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(55)
            if bothDisplays {
                for _ in 0..<160 where outer.counts.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
                guard !outer.counts.isEmpty else { throw ReplayError.cover }
            }
            var quietUntil = clock.now + .seconds(1)
            var drainUntil: ContinuousClock.Instant?
            while clock.now < deadline {
                try Task.checkCancellation()
                if model.replayCredentialExpired { result = "expired_secret_key"; break }
                if !model.presentingCaptions || model.errorMessage != nil { result = "connection_or_start_error"; break }
                sawHandshake = sawHandshake || model.replayHandshakeReady
                if commitDelayMS.count < min(model.messages.count, sentAt.count) {
                    let delay = sentAt[commitDelayMS.count].duration(to: clock.now).components
                    commitDelayMS.append(Int(delay.seconds * 1000 + delay.attoseconds / 1_000_000_000_000_000))
                }
                let eligible = model.replayHandshakeReady && clock.now >= quietUntil
                    && completedInputs < files.count && model.messages.count >= completedInputs
                if eligible {
                    if !model.isListening { try await startHold() }
                    let file = files[completedInputs]
                    try file.read(into: pcm, frameCount: frames)
                    graph.feed(pcm)
                    if file.framePosition >= file.length {
                        sentAt.append(clock.now)
                        // Deliver the last 20 ms block, then lift before any
                        // translation arrives. No room sound fills the gap.
                        try await Task.sleep(for: .milliseconds(20))
                        model.releaseMic()
                        guard !model.isListening, !graph.hasInput else { throw ReplayError.capture }
                        completedInputs += 1
                        quietUntil = clock.now + .seconds(2)
                    }
                } else if model.isListening {
                    graph.feed(silence)
                } else if graph.hasInput {
                    throw ReplayError.capture
                }
                if completedInputs == 2 && model.messages.count >= 2 {
                    if drainUntil == nil { drainUntil = clock.now + .seconds(3) }
                    if let drainUntil, clock.now >= drainUntil { result = "finished"; break }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        } catch ReplayError.capture {
            result = "capture_boundary_error"
        } catch ReplayError.posture {
            result = "no_open_hinge"
        } catch ReplayError.cover {
            result = "cover_unavailable"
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
        let indices = Array(turns.indices)
        func difference(_ end: Double?, _ start: Double?) -> Int {
            guard let end, let start else { return -1 }
            return Int(((end - start) * 1000).rounded())
        }
        let report: [String: Any] = [
            "run": UserDefaults.standard.string(forKey: "DuoReplayID") ?? "",
            "result": result, "engine": model.engine.rawValue, "handshake": sawHandshake,
            "innerCounts": inner.counts.sorted(), "coverCounts": outer.counts.sorted(),
            "autoActivated": autoActivated, "ownerPillTop": ownerPillTop ?? -1,
            "presses": graph.holds, "releases": graph.releases, "inputOff": !graph.hasInput,
            "innerDraftUpdates": indices.map { inner.changes[$0] ?? 0 },
            "coverDraftUpdates": indices.map { outer.changes[$0] ?? 0 },
            "translationLeadMS": indices.map { index in
                let listener = turns[index]["speaker"] == "de" ? outer : inner
                return difference(listener.commits[index], listener.firstDraft[index])
            },
            "readerCommitDeltaMS": indices.map { index in
                guard let a = inner.commits[index], let b = outer.commits[index] else { return -1 }
                return difference(max(a, b), min(a, b))
            },
            "lastInputToCommitMS": commitDelayMS,
            "completedInputs": completedInputs, "serviceStarts": model.serviceStartCount, "turns": turns
        ]
        do {
            try JSONSerialization.data(withJSONObject: report).write(to: resultURL, options: .atomic)
            status = "Gerätetest · " + result
        } catch { status = "Gerätetest · Ergebnis konnte nicht gespeichert werden" }
    }

    private enum ReplayError: Error { case configuration, format, posture, cover, capture }
}
#endif
