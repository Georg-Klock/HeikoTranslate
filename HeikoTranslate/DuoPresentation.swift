import SwiftUI

enum DuoDesign: String, CaseIterable {
    case conversation, captions, minimal

    func title(_ lang: TurnLogic.Lang) -> String {
        switch self {
        case .conversation: return lang.duoText("Gespräch", "Conversation", "Conversación", "대화")
        case .captions: return lang.duoText("Untertitel", "Live captions", "Subtítulos", "자막")
        case .minimal: return lang.duoText("Minimal", "Minimal", "Mínimo", "간결하게")
        }
    }
}

extension TurnLogic.Lang {
    func duoText(_ de: String, _ en: String, _ es: String, _ ko: String) -> String {
        switch self {
        case .de: return de
        case .en: return en
        case .es: return es
        case .ko: return ko
        }
    }
}

enum DuoReader { case home, partner }

/// Value-only input to both readers. A view cannot start audio or contact a vendor.
struct DuoFrame {
    typealias Message = ConversationViewModel.Message
    let turns: ArraySlice<Message>
    let draft: String
    let draftFromHome: Bool?
    let translatedDraft: String
    let home: TurnLogic.Lang
    let partner: TurnLogic.Lang
    let listening: Bool
    let hearing: Bool
    var partnerNotice: String?

    @MainActor
    init(model: ConversationViewModel, sharingFrom index: Int) {
        turns = model.messages.dropFirst(index)
        let streaming = model.readerDraft
        draft = streaming?.original ?? model.liveTranscript
        translatedDraft = streaming?.translation ?? ""
        draftFromHome = streaming?.fromHome ?? model.liveIsHome
        home = model.homeLang
        partner = model.partnerLang
        listening = model.isListening
        hearing = model.activity == .understanding || model.micLevel > 0.08
        let strings = UIStrings.of(partner)
        if model.isConnecting || model.isLaunching { partnerNotice = strings.connecting }
        if model.connectionWarning != nil || model.errorMessage != nil { partnerNotice = strings.connectionError }
        if model.repeatRequest != nil { partnerNotice = strings.didNotCatch }
    }

    init(turns: ArraySlice<Message>, draft: String, draftFromHome: Bool?, hearing: Bool, translatedDraft: String = "") {
        self.translatedDraft = translatedDraft
        self.turns = turns
        self.draft = draft
        self.draftFromHome = draftFromHome
        self.hearing = hearing
        home = .de
        partner = .en
        listening = true
    }

    func language(_ reader: DuoReader) -> TurnLogic.Lang { reader == .home ? home : partner }

    func lines(_ turn: Message, for reader: DuoReader) -> (primary: String, secondary: String) {
        turn.fromHome == (reader == .home)
            ? (turn.original, turn.translation)
            : (turn.translation, turn.original)
    }

    /// A listener never gets a foreign transcript in the primary position.
    /// Keep their last complete caption readable until their own words arrive.
    func provisional(_ reader: DuoReader) -> String {
        guard let draftFromHome else { return "" }
        return draftFromHome == (reader == .home) ? draft : translatedDraft
    }

    func caption(_ reader: DuoReader) -> DuoCaption? {
        let partial = provisional(reader)
        if !partial.isEmpty, let draftFromHome {
            return DuoCaption(primary: partial, secondary: "", fromHome: draftFromHome,
                              provisional: true, ordinal: turns.count)
        }
        guard let last = turns.last else { return nil }
        let pair = lines(last, for: reader)
        return DuoCaption(primary: pair.primary, secondary: pair.secondary, fromHome: last.fromHome,
                          provisional: false, ordinal: turns.count - 1)
    }

    func visibleTurns(_ design: DuoDesign, reader: DuoReader) -> ArraySlice<Message> {
        switch design {
        case .conversation: return reader == .partner ? turns.suffix(2) : turns
        case .captions: return turns.suffix(draft.isEmpty ? (reader == .home ? 2 : 1) : 1)
        case .minimal: return turns.suffix(draft.isEmpty ? 1 : 0)
        }
    }
}

struct DuoReaderView: View {
    let frame: DuoFrame
    let reader: DuoReader
    let design: DuoDesign
    var openOwnerSettings: (() -> Void)? = nil
    var isDemo = false
    @Environment(\.duoContrast) private var contrast
    @Environment(\.duoCameraActive) private var cameraActive
    private var secondaryInk: Color { contrast == .bright ? Color(white: 0.8) : .secondary }
    private var primaryInk: Color { contrast == .dim ? Color(white: 0.90) : .white }
    private var lang: TurnLogic.Lang { frame.language(reader) }
    private var other: TurnLogic.Lang { reader == .home ? frame.partner : frame.home }
    private var status: String {
        if isDemo {
            if !frame.hearing { return "Demo" }
            return frame.draftFromHome == true ? "Demo · DE" : "Demo · EN"
        }
        if reader == .partner, let notice = frame.partnerNotice { return notice }
        if !frame.listening { return UIStrings.of(lang).micPaused }
        if frame.hearing { return UIStrings.of(lang).hearing }
        return lang.duoText("Hört zu", "Listening", "Escuchando", "듣는 중")
    }

    var body: some View {
        Group {
            if design == .captions {
                DuoLiveCaptions(frame: frame, reader: reader, status: status,
                                openOwnerSettings: openOwnerSettings)
            } else {
                alternateDesign
            }
        }
        .background(Color.black)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(reader == .home ? "duo.home" : "duo.partner")
    }

    private var alternateDesign: some View {
        VStack(spacing: 8) {
            if reader == .home {
                if let openOwnerSettings {
                    Button(action: openOwnerSettings) { HeikoFlagPill(home: lang, partner: other) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(UIStrings.of(lang).settingsLabel)
                } else {
                    HeikoFlagPill(home: lang, partner: other)
                        .accessibilityLabel(lang.endonym)
                }
            }
            if reader == .partner {
                HStack {
                    Text(lang.flag + "  " + lang.endonym)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Palette.pill, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                    Spacer(minLength: 4)
                    if cameraActive {
                        Text(lang.duoText("Kamera an · Kontrast", "Camera on · Auto contrast", "Cámara activa · Contraste", "카메라 켜짐 · 자동 대비"))
                            .font(.footnote.weight(.medium)).foregroundStyle(secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    listeningStatus
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: design == .conversation ? 8 : 16) {
                        if frame.turns.isEmpty && frame.draft.isEmpty {
                            Text(frame.listening ? lang.duoText("Bereit", "Ready", "Listo", "준비됨")
                                 : lang.duoText("Gespräch beginnen", "Waiting for conversation", "Esperando la conversación", "대화 대기 중"))
                                .font(.title2).foregroundStyle(.secondary)
                        }
                        ForEach(frame.visibleTurns(design, reader: reader)) { turn in
                            row(turn)
                        }
                        if !frame.provisional(reader).isEmpty {
                            Text(frame.provisional(reader))
                                .font(.title3)
                                .foregroundStyle(secondaryInk)
                                .padding(.horizontal, ChatMetrics.textHorizontal).padding(.vertical, 8)
                                .background(Palette.foreignBubble.opacity(0.55), in: RoundedRectangle(cornerRadius: ChatMetrics.radius))
                                .frame(maxWidth: .infinity, alignment: frame.draftFromHome.map { $0 ? .trailing : .leading } ?? .center)
                        }
                        Color.clear.frame(height: 1).id("end").accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(design == .conversation ? .bottom : .center)
                .onChange(of: frame.turns.last?.id) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: frame.draft) { proxy.scrollTo("end", anchor: .bottom) }
            }
            if reader == .home { listeningStatus }
        }
        .padding(.horizontal, reader == .home ? 22 : 18)
        .padding(.vertical, reader == .home ? 20 : 12)
        .background(Palette.backgroundTop)
    }

    private var listeningStatus: some View {
        Label(status, systemImage: isDemo ? "captions.bubble" : (frame.hearing ? "waveform" : (frame.listening ? "mic" : "mic.slash")))
            .font(.footnote.weight(.medium))
            .foregroundStyle(frame.listening ? Color.secondary : Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ turn: DuoFrame.Message) -> some View {
        let lines = frame.lines(turn, for: reader)
        let current = turn.id == frame.turns.last?.id && frame.draft.isEmpty
        let alignment: HorizontalAlignment = turn.fromHome ? .trailing : .leading
        let weight: Font.Weight = contrast == .bright ? .bold : .medium
        let bubble = design == .conversation
        let shape = ChatBubbleShape(tailOnRight: turn.fromHome, hasTail: current)
        return VStack(alignment: alignment, spacing: ChatMetrics.lineGap) {
            if current && design == .minimal {
                Text(UIStrings.of(lang).languageNames[turn.fromHome ? frame.home : frame.partner] ?? "")
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityLabel(UIStrings.of(lang).languageNames[turn.fromHome ? frame.home : frame.partner] ?? "")
            }
            Text(lines.primary)
                .font(current ? (reader == .partner ? .largeTitle.weight(weight) : .title.weight(weight)) : .title3)
                .tracking(ChatMetrics.primaryTracking)
                .foregroundStyle(current ? primaryInk : secondaryInk)
                .environment(\.locale, Locale(identifier: lang.rawValue))
            if design == .conversation {
                Text(lines.secondary).font(.subheadline).foregroundStyle(secondaryInk)
                    .environment(\.locale, Locale(identifier: other.rawValue))
            }
        }
        .multilineTextAlignment(turn.fromHome ? .trailing : .leading)
        .padding(.horizontal, bubble ? ChatMetrics.textHorizontal : 0)
        .padding(.vertical, bubble ? ChatMetrics.textVertical : 0)
        .background {
            if bubble { shape.fill(turn.fromHome ? Palette.homeBubble : Palette.foreignBubble) }
        }
        .overlay {
            if bubble {
                shape.stroke(turn.fromHome ? Palette.homeBubbleStroke : Palette.foreignBubbleStroke, lineWidth: 1)
            }
        }
        .padding(.bottom, bubble ? ChatBubbleShape.overhang : 0)
        .padding(turn.fromHome ? .leading : .trailing, reader == .home ? 28 : 10)
        .frame(maxWidth: .infinity, alignment: turn.fromHome ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The far reader faces the other end of the phone in the flat fallback.
struct DuoTabletop: View {
    let frame: DuoFrame
    var openOwnerSettings: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            DuoReaderView(frame: frame, reader: .partner, design: .captions)
                .rotationEffect(.degrees(180))
            Divider()
            DuoReaderView(frame: frame, reader: .home, design: .captions, openOwnerSettings: openOwnerSettings)
        }
        .foregroundStyle(.white)
        .background(Color.black)
        .preferredColorScheme(.dark)
    }
}
