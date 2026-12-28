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
        return DuoFrame(turns: turns.prefix(index + (committed ? 1 : 0)),
                        draft: committed ? "" : words.prefix(count).joined(separator: " "),
                        draftFromHome: committed ? nil : turn.fromHome,
                        hearing: !committed)
    }
}

struct DuoDemo: View {
    var onClose: (() -> Void)?
    @State private var design: DuoDesign
    @State private var elapsed: TimeInterval
    @State private var playing: Bool
    @State private var presenting = ProcessInfo.processInfo.arguments.contains("-DuoPortfolio")
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var phase

    init(design: DuoDesign = .captions, stillAt: Double? = nil, onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        _design = State(initialValue: design)
        _elapsed = State(initialValue: stillAt ?? 0)
        _playing = State(initialValue: stillAt == nil)
    }

    var body: some View {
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
            DuoStage(frame: DuoScript.frame(at: elapsed), design: design)
            if !presenting {
                HStack(spacing: 18) {
                    Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                        .accessibilityLabel(playing ? "Pause" : "Abspielen")
                    Button {
                        elapsed = (floor(elapsed / DuoScript.secondsPerTurn) + 1) * DuoScript.secondsPerTurn + 3.1
                    } label: { Image(systemName: "forward.end.fill") }
                        .accessibilityLabel("Nächster Satz")
                }
                .buttonStyle(.bordered).padding(8)
            }
        }
        .tint(.white)
        .foregroundStyle(.white)
        .background(Color(white: 0.075).ignoresSafeArea()).preferredColorScheme(.dark)
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-DuoWideCanvas"),
               let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeLeft))
            }
        }
        #endif
        .task(id: playing && phase == .active) {
            guard playing, phase == .active else { return }
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                let now = clock.now
                let delta = last.duration(to: now).components
                elapsed += Double(delta.seconds) + Double(delta.attoseconds) / 1e18
                last = now
            }
        }
    }
}

#Preview("Duo · beide Perspektiven") { DuoDemo(stillAt: 11) }
