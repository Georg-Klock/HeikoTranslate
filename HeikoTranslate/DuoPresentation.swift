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
    let home: TurnLogic.Lang
    let partner: TurnLogic.Lang
    let listening: Bool
    let hearing: Bool
    var partnerNotice: String?

    @MainActor
    init(model: ConversationViewModel, sharingFrom index: Int) {
        turns = model.messages.dropFirst(index)
        draft = model.liveTranscript
        draftFromHome = model.liveIsHome
        home = model.homeLang
        partner = model.partnerLang
        listening = model.isListening
        hearing = model.activity == .understanding || model.micLevel > 0.08
        let strings = UIStrings.of(partner)
        if model.isConnecting || model.isLaunching { partnerNotice = strings.connecting }
        if model.connectionWarning != nil || model.errorMessage != nil { partnerNotice = strings.connectionError }
        if model.repeatRequest != nil { partnerNotice = strings.didNotCatch }
    }

    init(turns: ArraySlice<Message>, draft: String, draftFromHome: Bool?, hearing: Bool) {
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
    @Environment(\.dynamicTypeSize) private var typeSize
    private var lang: TurnLogic.Lang { frame.language(reader) }
    private var other: TurnLogic.Lang { reader == .home ? frame.partner : frame.home }
    private var status: String {
        if reader == .partner, let notice = frame.partnerNotice { return notice }
        if !frame.listening { return UIStrings.of(lang).micPaused }
        if frame.hearing { return UIStrings.of(lang).hearing }
        return lang.duoText("Hört zu", "Listening", "Escuchando", "듣는 중")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(lang.endonym).font(.headline)
                Spacer(minLength: 4)
                Label(status, systemImage: frame.hearing ? "waveform" : (frame.listening ? "mic" : "mic.slash"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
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
                        if !frame.draft.isEmpty {
                            Text(frame.draft)
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: frame.draftFromHome == true ? .trailing : .leading)
                        }
                        Color.clear.frame(height: 1).id("end").accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(design == .conversation ? .bottom : .center)
                .onChange(of: frame.turns.last?.id) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: frame.draft) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .padding(.horizontal, reader == .home ? 22 : 18)
        .padding(.vertical, reader == .home ? 20 : 12)
        .background(Color.black)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(reader == .home ? "duo.home" : "duo.partner")
    }

    private func row(_ turn: DuoFrame.Message) -> some View {
        let lines = frame.lines(turn, for: reader)
        let current = turn.id == frame.turns.last?.id && frame.draft.isEmpty
        let alignment: HorizontalAlignment = turn.fromHome ? .trailing : .leading
        return VStack(alignment: alignment, spacing: 5) {
            if current && design != .conversation {
                Text(UIStrings.of(lang).languageNames[turn.fromHome ? frame.home : frame.partner] ?? "")
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityLabel(UIStrings.of(lang).languageNames[turn.fromHome ? frame.home : frame.partner] ?? "")
            }
            Text(lines.primary)
                .font(current ? (reader == .partner ? .largeTitle.weight(.semibold) : .title.weight(.semibold)) : .title3)
                .foregroundStyle(current ? Color.white : Color.secondary)
                .environment(\.locale, Locale(identifier: lang.rawValue))
            if design == .conversation || (current && !typeSize.isAccessibilitySize && design == .captions) {
                Text(lines.secondary).font(.subheadline).foregroundStyle(.secondary)
                    .environment(\.locale, Locale(identifier: other.rawValue))
            }
        }
        .multilineTextAlignment(turn.fromHome ? .trailing : .leading)
        .padding(design == .conversation ? 10 : 0)
        .background {
            if design == .conversation {
                RoundedRectangle(cornerRadius: 16)
                    .fill(turn.fromHome ? Palette.homeBubble : Palette.foreignBubble)
            }
        }
        .frame(maxWidth: .infinity, alignment: turn.fromHome ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The far reader faces the other end of the phone in the flat fallback.
struct DuoTabletop: View {
    let frame: DuoFrame

    var body: some View {
        VStack(spacing: 0) {
            DuoReaderView(frame: frame, reader: .partner, design: .captions)
                .rotationEffect(.degrees(180))
            Divider()
            DuoReaderView(frame: frame, reader: .home, design: .captions)
        }
        .foregroundStyle(.white)
        .background(Color.black)
        .preferredColorScheme(.dark)
    }
}
