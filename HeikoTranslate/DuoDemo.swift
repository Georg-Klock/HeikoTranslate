import SwiftUI

/// A fictional loop. Neither this clock nor its text enters the conversation model.
enum DuoScript {
    static let turns: [DuoFrame.Message] = [
        .init(original: "Guten Morgen. Kann ich hier mit der Karte bezahlen?",
              translation: "Good morning. Can I pay by card here?", fromHome: true),
        .init(original: "Of course. Would you like a receipt?",
              translation: "Natürlich. Möchten Sie einen Beleg?", fromHome: false),
        .init(original: "Ja, bitte. Vielen Dank!", translation: "Yes, please. Thank you!", fromHome: true),
        .init(original: "Here you go. Have a lovely day!",
              translation: "Bitte schön. Einen schönen Tag noch!", fromHome: false)
    ]
    static let secondsPerTurn = 7.0

    static func frame(at elapsed: TimeInterval) -> DuoFrame {
        let phase = max(0, elapsed).truncatingRemainder(dividingBy: secondsPerTurn * Double(turns.count))
        let index = Int(phase / secondsPerTurn)
        let offset = phase.truncatingRemainder(dividingBy: secondsPerTurn)
        let turn = turns[index]
        let words = turn.original.split(separator: " ")
        let committed = offset >= 3
        let count = min(words.count, Int(offset / 2.7 * Double(words.count)) + 1)
        // Illustrative timings only. Both languages follow the same fictional clock.
        let translated = turn.translation.split(separator: " ")
        let translatedCount = min(translated.count, Int(max(0, offset - 0.32) / 2.4 * Double(translated.count)))
        return DuoFrame(turns: turns.prefix(index + (committed ? 1 : 0)),
                        draft: committed ? "" : words.prefix(count).joined(separator: " "),
                        draftFromHome: committed ? nil : turn.fromHome,
                        hearing: !committed,
                        translatedDraft: committed ? "" : translated.prefix(translatedCount).joined(separator: " "))
    }
}

/// Independent SwiftUI scenes observe this one clock. Only the owner advances it.
@Observable
final class DuoDemoPlayback {
    var elapsed: TimeInterval
    var frame: DuoFrame { DuoScript.frame(at: elapsed) }

    init(elapsed: TimeInterval = 0) { self.elapsed = elapsed }

    func nextTurn() {
        elapsed = (floor(elapsed / DuoScript.secondsPerTurn) + 1) * DuoScript.secondsPerTurn + 3.1
    }
}

struct DuoDemoReader: View {
    let playback: DuoDemoPlayback
    let reader: DuoReader

    var body: some View {
        let frame = playback.frame
        DuoReaderView(frame: frame, reader: reader, design: .captions, isDemo: true)
            .foregroundStyle(.white)
            .background(Palette.backgroundTop.ignoresSafeArea())
            .preferredColorScheme(.dark)
            #if DEBUG
            .onChange(of: frame.turns.count, initial: true) { _, count in
                // Hardware smoke test only. No transcript, camera or device data.
                guard ProcessInfo.processInfo.arguments.contains("-DuoPanelCheck") else { return }
                let name = reader == .home ? "duo-inner" : "duo-cover"
                try? Data(String(count).utf8).write(to: URL.cachesDirectory.appending(path: name),
                                                   options: .atomic)
            }
            #endif
    }
}

struct DuoDemo: View {
    var onClose: (() -> Void)?
    @State private var design: DuoDesign
    @State private var playback: DuoDemoPlayback
    @State private var onDevice: Bool
    @State private var playing: Bool
    @State private var presenting = ProcessInfo.processInfo.arguments.contains("-DuoPortfolio")
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var phase

    init(design: DuoDesign = .captions, stillAt: Double? = nil, onDevice: Bool = false, onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        _design = State(initialValue: design)
        _playback = State(initialValue: DuoDemoPlayback(elapsed: stillAt ?? 0))
        _onDevice = State(initialValue: onDevice)
        _playing = State(initialValue: stillAt == nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            if onDevice {
                DuoDemoReader(playback: playback, reader: .home)
                    .modifier(DuoCaptureInterface(lang: .de, stop: { onDevice = false },
                                                   partner: DuoDemoReader(playback: playback, reader: .partner)))
            } else {
                gallery
            }
            if !presenting || onDevice { controls }
        }
        .duoOwnerAtTop(onDevice)
        .tint(.white)
        .foregroundStyle(.white)
        .background((onDevice ? Color.black : Color(white: 0.075)).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task(id: playing && phase == .active) {
            guard playing, phase == .active else { return }
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                let now = clock.now
                let delta = last.duration(to: now).components
                playback.elapsed += Double(delta.seconds) + Double(delta.attoseconds) / 1e18
                last = now
            }
        }
    }

    private var gallery: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Heiko Translate Duo").font(widthClass == .regular ? .title2.weight(.semibold) : .headline)
                Spacer()
                Text("Demo · DE / EN").font(.caption.monospaced()).foregroundStyle(.secondary)
                Button { presenting.toggle() } label: {
                    Image(systemName: presenting ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(presenting ? "Steuerung einblenden" : "Präsentieren")
                if let onClose {
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .frame(minWidth: 44, minHeight: 44).accessibilityLabel("Schließen")
                }
            }.padding(.horizontal, 18)
            if !presenting {
                Picker("Entwurf", selection: $design) {
                    ForEach(DuoDesign.allCases, id: \.self) { Text($0.title(.de)).tag($0) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 480).padding(.horizontal, 16).padding(.vertical, 8)
            }
            DuoStage(frame: playback.frame, design: design)
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-DuoWideCanvas"),
               let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeLeft))
            }
        }
        #endif
    }

    private var controls: some View {
        HStack(spacing: 12) {
            #if compiler(>=6.4) && !DUO_SDK_27_0
            if #available(iOS 27.1, *), !onDevice {
                Button {
                    onDevice = true
                } label: {
                    Text("Beide Displays mit Kamera")
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 34)
                }
                .accessibilityIdentifier("duo.cameraDemo")
            }
            #endif
            if onDevice {
                Button { onDevice = false } label: {
                    Image(systemName: "xmark").frame(minWidth: 24, minHeight: 34)
                }
                .accessibilityLabel("Zurück zur Vorschau")
            }
            Button { playing.toggle() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").frame(minWidth: 24, minHeight: 34)
            }
            .accessibilityLabel(playing ? "Pause" : "Abspielen")
            Button { playback.nextTurn() } label: {
                Image(systemName: "forward.end.fill").frame(minWidth: 24, minHeight: 34)
            }
            .accessibilityLabel("Nächster Satz")
        }
        .buttonStyle(.bordered).padding(8)
    }
}

#Preview("Duo · beide Perspektiven") { DuoDemo(stillAt: 11) }
