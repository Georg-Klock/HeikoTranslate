import SwiftUI
import UIKit

/// A draft and its committed replacement occupy one slot in each reader.
struct DuoCaption: Equatable {
    let primary: String
    let secondary: String
    let fromHome: Bool
    let provisional: Bool
    let ordinal: Int
}

/// Use the font's measured line breaks, including for scripts without spaces.
/// Each page is a slice of the original, so neither punctuation nor a long word
/// disappears when the phone turns or a reader chooses larger text.
enum CaptionPages {
    static func split(_ text: String, font: UIFont, width: CGFloat, height: CGFloat) -> [String] {
        guard width > 0, height > 0, !text.isEmpty else { return [text] }
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let perPage = max(1, Int(height / ceil(font.lineHeight + 1)))
        var lines = 0
        var boundaries = [text.startIndex]
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, range, _ in
            if lines > 0 && lines.isMultiple(of: perPage) {
                let utf16 = layout.characterIndexForGlyph(at: range.location)
                let index = String.Index(utf16Offset: utf16, in: text)
                if let next = index.samePosition(in: text), next > boundaries.last! {
                    boundaries.append(next)
                }
            }
            lines += 1
        }
        boundaries.append(text.endIndex)
        return zip(boundaries, boundaries.dropFirst()).map { String(text[$0..<$1]) }
    }
}

extension EnvironmentValues {
    @Entry var duoOwnerAtTop = false
    #if DEBUG
    @Entry var measureDuoPill: ((CGRect) -> Void)? = nil
    #endif
}

extension View {
    /// On the open inner display the center of the status bar is clear.
    /// Keep all other edges and the ordinary iPhone safe area intact.
    func duoOwnerAtTop(_ enabled: Bool = true) -> some View {
        environment(\.duoOwnerAtTop, enabled)
            .ignoresSafeArea(.container, edges: enabled ? .top : [])
    }
}

struct DuoLiveCaptions: View {
    let frame: DuoFrame
    let reader: DuoReader
    let status: String
    let openOwnerSettings: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.duoContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.duoOwnerAtTop) private var ownerAtTop
    @Environment(\.duoLightReading) private var lightReading
    @ScaledMetric(relativeTo: .title) private var scale: CGFloat = 1
    #if DEBUG
    @Environment(\.measureDuoPill) private var measurePill
    #endif
    private var home: Bool { reader == .home }
    private var lang: TurnLogic.Lang { frame.language(reader) }
    private var other: TurnLogic.Lang { home ? frame.partner : frame.home }
    private var secondary: Color { Color(white: contrast == .bright ? 0.82 : 0.67) }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 335
            let margin = min(home ? 34.0 : 32.0, max(14, geo.size.width * 0.048))
            VStack(spacing: 0) {
                header
                    #if DEBUG
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                        if home { measurePill?(rect) }
                    }
                    #endif
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .padding(.top, home && ownerAtTop ? 0 : (compact ? 4 : 12))
                GeometryReader { content in
                    let size = content.size
                    let context = home && !compact && !typeSize.isAccessibilitySize && size.height > 355
                    let inset = context ? min(144, size.height * 0.205)
                        : min(size.height * (compact ? 0.06 : 0.14), 64)
                    VStack(spacing: 0) {
                        previous(context, inset: inset)
                        if let caption = frame.caption(reader) {
                            let base = home ? min(41, max(26, geo.size.width * 0.066))
                                            : min(52, max(29, geo.size.width * 0.078))
                            let pointSize = min(base * scale, max(26, (size.height - inset - 18) * 0.64),
                                                max(29, size.width * 0.165))
                            CaptionBlock(caption: caption, home: home,
                                         primary: lang, other: other, pointSize: pointSize,
                                         bounds: CGSize(width: size.width, height: max(1, size.height - inset)),
                                         secondary: secondary)
                                .id(caption.ordinal)
                                .transition(reduceMotion ? .identity : .opacity)
                        } else {
                            empty
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                                .padding(.bottom, inset)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: frame.caption(reader)?.ordinal)
                }
            }
            .padding(.horizontal, margin)
            .padding(.bottom, compact ? 4 : 12)
        }
        .background(Color.black)
    }

    @ViewBuilder private var header: some View {
        if home {
            if let openOwnerSettings {
                Button(action: openOwnerSettings) { HeikoFlagPill(home: lang, partner: other) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(UIStrings.of(lang).settingsLabel)
                    .accessibilityValue(lightReading ?? "")
            } else {
                HeikoFlagPill(home: lang, partner: other).accessibilityLabel(lang.endonym)
            }
        } else {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    Text(lang.flag + "  " + lang.endonym).fixedSize()
                    Text(lang.flag).accessibilityLabel(lang.endonym)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Palette.pill, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                Spacer(minLength: 2)
                Label(status, systemImage: frame.hearing ? "waveform" : (frame.listening ? "mic" : "mic.slash"))
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(secondary)
        }
    }

    private func previous(_ show: Bool, inset: CGFloat) -> some View {
        let previous = frame.provisional(reader).isEmpty ? frame.turns.dropLast().last : frame.turns.last
        return Group {
            if show, let previous {
                Text(frame.lines(previous, for: reader).primary)
                    .font(.title3)
                    .lineLimit(2)
                    .multilineTextAlignment(previous.fromHome ? .trailing : .leading)
                    .foregroundStyle(secondary)
                    .frame(maxWidth: .infinity, alignment: previous.fromHome ? .trailing : .leading)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 18)
                    .id(previous.id)
                    .transition(.opacity)
            } else { Color.clear.accessibilityHidden(true) }
        }
        .frame(height: inset, alignment: .bottom)
    }

    private var empty: some View {
        let waiting = home
            ? lang.duoText("Gespräch beginnen", "Start a conversation", "Iniciar conversación", "대화 시작")
            : lang.duoText("Gespräch beginnen", "Waiting for conversation", "Esperando la conversación", "대화 대기 중")
        let text = frame.listening ? (frame.hearing ? UIStrings.of(lang).hearing :
            lang.duoText("Bereit", "Ready", "Listo", "준비됨")) : waiting
        return Text(text)
            .font(.title2.weight(.medium))
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .multilineTextAlignment(.center)
            .foregroundStyle(secondary)
            .minimumScaleFactor(0.75)
    }
}

private struct CaptionBlock: View {
    let caption: DuoCaption
    let home: Bool
    let primary: TurnLogic.Lang
    let other: TurnLogic.Lang
    let pointSize: CGFloat
    let bounds: CGSize
    let secondary: Color
    @State private var page = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.duoContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let right = caption.fromHome
        let pad: CGFloat = home ? min(20, bounds.width * 0.05) : 0
        let vertical: CGFloat = home ? min(16, bounds.height * 0.07) : 0
        let gap: CGFloat = home ? 12 : 16
        let inset: CGFloat = home ? 14 : 0
        let available = max(1, bounds.width - pad * 2 - inset)
        let height = max(1, bounds.height - 2 * vertical - 8)
        let font = UIFont.systemFont(ofSize: pointSize, weight: contrast == .bright ? .semibold : .medium)
        let pages = CaptionPages.split(caption.primary, font: font, width: max(1, available - 4), height: height)
        let index = min(page, pages.count - 1)
        let line = pages[index].trimmingCharacters(in: .whitespacesAndNewlines)
        let shape = ChatBubbleShape(tailOnRight: right, hasTail: !caption.provisional)
        let fill = right ? Palette.homeBubble : Palette.foreignBubble
        let edge = right ? Palette.homeBubbleStroke : Palette.foreignBubbleStroke
        let anchor: Alignment = right ? .trailing : .leading
        VStack(alignment: right ? .trailing : .leading, spacing: gap) {
            Text(line)
                .font(Font(font))
                .foregroundStyle(caption.provisional ? secondary : Color(white: contrast == .dim ? 0.91 : 1))
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.locale, Locale(identifier: primary.rawValue))
                .accessibilityLabel(caption.primary)
                .accessibilityIdentifier(home ? "duo.primary.home" : "duo.primary.partner")
            if pages.count == 1, !caption.secondary.isEmpty, !typeSize.isAccessibilitySize {
                ViewThatFits(in: .vertical) {
                    Text(caption.secondary)
                        .font(home ? .body : .title3)
                        .foregroundStyle(secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.locale, Locale(identifier: other.rawValue))
                    Color.clear.frame(height: 0).accessibilityHidden(true)
                }
                .layoutPriority(-1)
            }
        }
        .multilineTextAlignment(right ? .trailing : .leading)
        .frame(maxWidth: available, alignment: anchor)
        .padding(.vertical, vertical).padding(.horizontal, pad)
        .background {
            if home {
                shape.fill(fill.opacity(caption.provisional ? 0.45 : 1))
                shape.stroke(edge.opacity(caption.provisional ? 0.45 : 1), lineWidth: 1)
            }
        }
        .padding(right ? .leading : .trailing, inset)
        .frame(width: bounds.width, height: bounds.height, alignment: right ? .topTrailing : .topLeading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: caption.provisional)
        .task(id: PageClock(index: index, more: index + 1 < pages.count, bounds: bounds)) {
            guard index + 1 < pages.count else { return }
            let delay = min(9.0, max(2.4, Double(line.split(whereSeparator: \.isWhitespace).count) * 0.36))
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { page = index + 1 }
        }
        .onChange(of: bounds) { _, _ in page = 0 }
    }

    private struct PageClock: Equatable {
        let index: Int
        let more: Bool
        let bounds: CGSize
    }
}
