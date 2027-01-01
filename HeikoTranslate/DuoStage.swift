import SwiftUI

/// The inner display's short edge and the cover's long edge face the reader.
/// Preview dimensions preserve the panel aspect ratios and their physical widths.
enum DuoPanelGeometry {
    static let homeWidth: CGFloat = 440
    static let homeHeight = homeWidth * 2670 / 1878
    static let partnerWidth = homeWidth * (2034 / 460.0) / (1878 / 430.0)
    static let partnerHeight = partnerWidth * 1398 / 2034
}

struct DuoStage: View {
    let frame: DuoFrame
    let design: DuoDesign

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let gap: CGFloat = wide ? 26 : 12
            let inner = CGSize(width: DuoPanelGeometry.homeWidth, height: DuoPanelGeometry.homeHeight)
            let outer = CGSize(width: DuoPanelGeometry.partnerWidth, height: DuoPanelGeometry.partnerHeight)
            let width = geo.size.width - 24
            let height = geo.size.height - 16
            let scale = max(0.01, wide
                ? min((width - gap) / (inner.width + outer.width), (height - 24) / inner.height)
                : min(width / outer.width, (height - gap - 48) / (inner.height + outer.height)))
            let layout = wide ? AnyLayout(HStackLayout(spacing: gap)) : AnyLayout(VStackLayout(spacing: gap))
            layout {
                panel(.home, size: inner, scale: scale)
                panel(.partner, size: outer, scale: scale)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func panel(_ reader: DuoReader, size: CGSize, scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(reader == .home ? "Innendisplay" : "Außendisplay")
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .dynamicTypeSize(...DynamicTypeSize.large)
            VStack(spacing: 0) {
                DuoReaderView(frame: frame, reader: reader, design: design)
                    .environment(\.duoOwnerAtTop, reader == .home)
                if reader == .home {
                    HeikoMicFace(listening: true, speaking: false, level: frame.hearing ? 0.45 : 0,
                                 muted: false, slashProgress: 0, micScale: frame.hearing ? 1.08 : 1,
                                 connectingNow: false, showConnectingSpinner: false, animatesRings: false)
                        .scaleEffect(0.75)
                        .frame(width: 90, height: 90)
                        .padding(.bottom, 8)
                        .accessibilityHidden(true)
                }
            }
            .background(Palette.backgroundTop)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Color(white: 0.30), lineWidth: 1) }
                .overlay {
                    if reader == .home {
                        HStack {
                            Capsule().frame(width: 8, height: 2)
                            Spacer()
                            Capsule().frame(width: 8, height: 2)
                        }.foregroundStyle(Color(white: 0.38)).accessibilityHidden(true)
                    }
                }
                .scaleEffect(scale)
                .frame(width: size.width * scale, height: size.height * scale)
        }
    }
}
