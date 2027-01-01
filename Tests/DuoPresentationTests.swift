import XCTest
import UIKit
import SwiftUI
@testable import HeikoTranslate

@MainActor
final class DuoPresentationTests: XCTestCase {
    /// The SwiftUI rings exceed the visible button. Verify UIKit delivers a
    /// touch to the circle itself without sending a real microphone event.
    func testLiveMicContactIsHittableOnlyOnTheVisibleCircle() async throws {
        func findControl(in view: UIView) -> HoldToTalkControl.Contact? {
            if let control = view as? HoldToTalkControl.Contact { return control }
            for child in view.subviews {
                if let control = findControl(in: child) { return control }
            }
            return nil
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: ContentView())
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        for _ in 0..<25 { await Task.yield() }
        let control = try XCTUnwrap(findControl(in: host.view))
        let center = CGPoint(x: control.bounds.midX, y: control.bounds.midY)
        XCTAssertTrue(window.hitTest(control.convert(center, to: window), with: nil) === control)
        XCTAssertFalse(control.point(inside: .zero, with: nil))
        XCTAssertFalse(control.point(inside: CGPoint(x: -5, y: center.y), with: nil))
        XCTAssertTrue(control.isAccessibilityElement)
    }

    func testInnerPillIsCenteredAtThePhysicalTopEdge() async throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        var pill: CGRect?
        let root = VStack(spacing: 0) {
            DuoReaderView(frame: DuoScript.frame(at: 11), reader: .home, design: .captions,
                          openOwnerSettings: {})
            Color.black.frame(height: 128)
        }
        .duoOwnerAtTop()
        .environment(\.measureDuoPill, { pill = $0 })
        let host = UIHostingController(rootView: root)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        for _ in 0..<25 { await Task.yield() }
        let bounds = try XCTUnwrap(pill)
        XCTAssertEqual(bounds.minY, 0, accuracy: 0.5)
        XCTAssertEqual(bounds.midX, window.bounds.midX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(bounds.height, 44)
    }

    func testDraftIsLocalToEachReaderAndSettlesIntoOneSlot() {
        let model = ConversationViewModel()
        for turn in DuoScript.turns {
            let count = model.messages.count
            model.updateReaderDraft(ReaderDraft(original: turn.original, translation: "", fromHome: turn.fromHome))
            let waiting = DuoFrame(model: model, sharingFrom: 0)
            let listener: DuoReader = turn.fromHome ? .partner : .home
            XCTAssertTrue(waiting.provisional(listener).isEmpty)
            XCTAssertEqual(waiting.caption(listener)?.ordinal, count > 0 ? count - 1 : nil)
            model.updateReaderDraft(ReaderDraft(original: turn.original, translation: turn.translation,
                                                fromHome: turn.fromHome))
            let draft = DuoFrame(model: model, sharingFrom: 0)
            XCTAssertEqual(draft.turns.count, count)
            model.acceptUtterance(original: turn.original, translation: turn.translation, fromHome: turn.fromHome)
            let final = DuoFrame(model: model, sharingFrom: 0)
            for reader in [DuoReader.home, .partner] {
                XCTAssertEqual(draft.caption(reader)?.primary, final.caption(reader)?.primary)
                XCTAssertEqual(draft.caption(reader)?.ordinal, count)
                XCTAssertEqual(final.caption(reader)?.ordinal, count)
                XCTAssertEqual(final.caption(reader)?.provisional, false)
                XCTAssertEqual(draft.caption(reader)?.provisional, true)
            }
            XCTAssertEqual(final.turns.count, count + 1)
            XCTAssertNil(model.readerDraft)
        }
    }

    func testCoverRequiresAnOpenDeviceAndAUserStart() {
        var policy = DuoCoverPolicy()
        func active() -> Bool { policy.presentsAccessory(explicit: false, listening: true, privateSheet: false) }
        XCTAssertFalse(active())
        policy.posture = .open
        XCTAssertFalse(active())
        policy.armed = policy.offersStart
        XCTAssertFalse(policy.presentsAccessory(explicit: false, listening: false, privateSheet: false))
        XCTAssertTrue(active())
        XCTAssertFalse(policy.presentsAccessory(explicit: true, listening: true, privateSheet: true))
        policy.posture = .closed
        XCTAssertFalse(active())
        XCTAssertFalse(policy.presentsAccessory(explicit: true, listening: true, privateSheet: false))
        policy.posture = .open
        XCTAssertTrue(active())
        policy.automatic = false
        XCTAssertFalse(active())
    }

    func testCaptionPaginationPreservesLongTextAndGraphemesAcrossLayouts() {
        let sentence = String(repeating: "Wo ist der Bahnhof? Können Sie mir bitte helfen? 👋🏽 안녕하세요! ", count: 9)
        for (width, height, size): (CGFloat, CGFloat, CGFloat) in [(600, 270, 48), (278, 94, 42), (534, 205, 92)] {
            let pages = CaptionPages.split(sentence, font: .systemFont(ofSize: size), width: width, height: height)
            XCTAssertGreaterThan(pages.count, 1)
            XCTAssertTrue(pages.allSatisfy { !$0.isEmpty && !$0.contains("�") })
            XCTAssertEqual(pages.joined(), sentence)
        }
    }

    func testManualSonioxFinalizationClosesSpeechWithoutAddingControlText() {
        var parser = SonioxTokenParser(pair: ["de", "en"])
        let actions = parser.consume([
            ["language": "en", "text": "Thank you", "translation_status": "translation", "is_final": true],
            ["text": "<fin>", "is_final": true]
        ])
        XCTAssertEqual(Array(actions.suffix(2)), [.endSpeech(streamID: "u0-en"), .utteranceEnded])
        XCTAssertFalse(actions.contains(.spoken(text: "<fin>")))
    }

    func testSonioxReplacementsNeverBecomeSpokenOrCommittedText() {
        let pair = ["de", "en"]
        let first: [[String: Any]] = [
            ["language": "de", "text": "Kann", "is_final": true],
            ["language": "de", "text": " er", "is_final": false],
            ["language": "en", "text": "Can he", "translation_status": "translation", "is_final": false]
        ]
        let second: [[String: Any]] = [
            ["language": "de", "text": " ich", "is_final": false],
            ["language": "en", "text": "Can I", "translation_status": "translation", "is_final": false],
            ["language": "es", "text": "fuera", "translation_status": "translation", "is_final": false]
        ]
        XCTAssertEqual(SonioxPreview(tokens: first, pair: pair).spoken, " er")
        XCTAssertEqual(SonioxPreview(tokens: second, pair: pair).translations, ["en": "Can I"])
        var parser = SonioxTokenParser(pair: pair)
        XCTAssertEqual(parser.consume(first), [.vote(language: "de"), .spoken(text: "Kann")])
        XCTAssertEqual(parser.consume(second), [.vote(language: "de")])
    }

    /// Render synthetic views only, without touching any device screen or live model.
    func testNativeCaptionLayoutsAtMeasuredPanelSizes() throws {
        for (label, time, type): (String, Double, DynamicTypeSize) in [
            ("draft", 2.2, .large), ("question", 4, .large), ("reply", 11, .large),
            ("accessible", 11, .accessibility5)
        ] {
            for reader in [DuoReader.home, .partner] {
                let owner = reader == .home
                let size = owner ? CGSize(width: 669, height: 951) : CGSize(width: 678, height: 466)
                let preview = VStack(spacing: 0) {
                    DuoReaderView(frame: DuoScript.frame(at: time), reader: reader, design: .captions)
                        .environment(\.duoOwnerAtTop, owner)
                    if owner {
                        HeikoMicFace(listening: true, speaking: false, level: 0, muted: false,
                                     slashProgress: 0, micScale: 1, connectingNow: false,
                                     showConnectingSpinner: false, animatesRings: false)
                            .frame(width: 108, height: 108)
                    }
                }
                .foregroundStyle(.white)
                .padding(.top, owner ? 0 : 18)
                .padding(.bottom, owner ? 44 : 18)
                .frame(width: size.width, height: size.height)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, type)
                let renderer = ImageRenderer(content: preview)
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, size)
                let attachment = XCTAttachment(image: image)
                attachment.name = label + (owner ? "-inner" : "-cover")
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testPartnerContrastFollowsExposureWithoutFlicker() {
        func metered(_ previous: DuoContrast, _ ev: Double) -> DuoContrast {
            previous.adjusted(aperture: 2, seconds: 4 / exp2(ev), iso: 100)
        }
        XCTAssertEqual(metered(.standard, 2), .dim)
        XCTAssertEqual(metered(.dim, 3.5), .dim)
        XCTAssertEqual(metered(.dim, 5), .standard)
        XCTAssertEqual(metered(.standard, 8.5), .standard)
        XCTAssertEqual(metered(.standard, 11), .bright)
        XCTAssertEqual(metered(.bright, 8.5), .bright)
        XCTAssertEqual(metered(.bright, 6), .standard)
        XCTAssertEqual(DuoContrast.dim.adjusted(aperture: 0, seconds: 1, iso: 100), .dim)
        XCTAssertEqual(DuoContrast.bright.adjusted(aperture: 2, seconds: .nan, iso: 50), .bright)
    }

    func testPhysicalDemoReattachesAtCurrentTurnAndWrapsOnOneClock() throws {
        let playback = DuoDemoPlayback(elapsed: 4)
        let home = DuoDemoReader(playback: playback, reader: .home)
        let cover = DuoDemoReader(playback: playback, reader: .partner)
        XCTAssertTrue(home.playback === cover.playback)
        let question = try XCTUnwrap(cover.playback.frame.turns.last)
        XCTAssertEqual(cover.playback.frame.lines(question, for: .partner).primary, DuoScript.turns[0].translation)
        playback.nextTurn()
        let reattached = DuoDemoReader(playback: playback, reader: .partner)
        let reply = try XCTUnwrap(reattached.playback.frame.turns.last)
        XCTAssertEqual(reply.id, home.playback.frame.turns.last?.id)
        XCTAssertEqual(home.playback.frame.lines(reply, for: .home).primary, DuoScript.turns[1].translation)
        XCTAssertEqual(reattached.playback.frame.lines(reply, for: .partner).primary, DuoScript.turns[1].original)
        for _ in 1..<DuoScript.turns.count { playback.nextTurn() }
        XCTAssertEqual(home.playback.frame.turns.last?.id, question.id)
        XCTAssertEqual(reattached.playback.frame.turns.count, 1)
    }

    func testBothReadersShareIDsAndAlwaysReadTheirLanguageFirst() {
        for index in DuoScript.turns.indices {
            let frame = DuoScript.frame(at: Double(index) * 7 + 4)
            let turn = DuoScript.turns[index]
            for design in DuoDesign.allCases {
                let home = frame.visibleTurns(design, reader: .home).last!
                let partner = frame.visibleTurns(design, reader: .partner).last!
                XCTAssertEqual(home.id, turn.id)
                XCTAssertEqual(partner.id, home.id)
                XCTAssertEqual(frame.lines(home, for: .home).primary, turn.fromHome ? turn.original : turn.translation)
                XCTAssertEqual(frame.lines(partner, for: .partner).primary, turn.fromHome ? turn.translation : turn.original)
            }
        }
    }

    func testDraftCanChangeWithoutInventingACompletedTranslation() {
        let start = DuoScript.frame(at: 7.1)
        let end = DuoScript.frame(at: 9.8)
        XCTAssertLessThan(start.draft.count, end.draft.count)
        XCTAssertEqual(start.turns.map(\.id), end.turns.map(\.id))
        XCTAssertEqual(end.draftFromHome, false)
        XCTAssertTrue(end.visibleTurns(.minimal, reader: .partner).isEmpty)
        let committed = DuoScript.frame(at: 10.1)
        XCTAssertTrue(committed.draft.isEmpty)
        XCTAssertEqual(committed.turns.count, 2)
        XCTAssertEqual(committed.visibleTurns(.captions, reader: .partner).count, 1)
    }

    func testMountingReadersDuringOneRunHasNoServiceSideEffects() async {
        let model = ConversationViewModel()
        model.permissionRequestForTesting = { true }
        model.serviceStartForTesting = { true }
        model.pressMic()
        for _ in 0..<20 { await Task.yield() }
        defer { model.releaseMic() }
        let starts = model.serviceStartCount
        XCTAssertEqual(starts, 1)
        for _ in 0..<3 {
            let frame = DuoFrame(model: model, sharingFrom: model.messages.count)
            _ = DuoTabletop(frame: frame).body
            _ = DuoStage(frame: frame, design: .captions).body
            _ = DuoCameraCaptions(model: model, sharingFrom: model.messages.count, openOwnerSettings: {}, stop: {}).body
            XCTAssertTrue(frame.turns.isEmpty)
        }
        XCTAssertEqual(model.serviceStartCount, starts)
        XCTAssertTrue(model.isListening)
    }

    func testShareBoundaryExcludesOlderTurnsDuringDetachAndReconnect() {
        let model = ConversationViewModel()
        model.acceptUtterance(original: "Früher", translation: "Earlier", fromHome: true)
        let boundary = model.messages.count
        let first = DuoScript.turns[0]
        model.acceptUtterance(original: first.original, translation: first.translation, fromHome: true)
        model.handleConnectionQuality(.offline)
        let offline = DuoFrame(model: model, sharingFrom: boundary)
        XCTAssertNotNil(offline.partnerNotice)
        model.handleConnectionQuality(.good)
        let reply = DuoScript.turns[1]
        model.acceptUtterance(original: reply.original, translation: reply.translation, fromHome: false)
        let attached = DuoFrame(model: model, sharingFrom: boundary)
        XCTAssertNil(attached.partnerNotice)
        for reader in [DuoReader.home, .partner] {
            XCTAssertEqual(attached.visibleTurns(.conversation, reader: reader).map(\.id),
                           Array(model.messages.suffix(2)).map(\.id))
        }
        XCTAssertEqual(offline.turns.first?.id, attached.turns.first?.id)
        XCTAssertEqual(model.serviceStartCount, 0)
    }

    func testHorizontalHingeProducesBroadPortraitAndPanoramicCover() {
        XCTAssertGreaterThan(DuoPanelGeometry.homeHeight, DuoPanelGeometry.homeWidth)
        XCTAssertLessThan(DuoPanelGeometry.partnerHeight, DuoPanelGeometry.partnerWidth)
        XCTAssertEqual(DuoPanelGeometry.homeHeight / DuoPanelGeometry.homeWidth, 2670.0 / 1878, accuracy: 0.001)
        XCTAssertEqual(DuoPanelGeometry.partnerWidth / DuoPanelGeometry.partnerHeight, 2034.0 / 1398, accuracy: 0.001)
        XCTAssertEqual(DuoPanelGeometry.homeWidth / DuoPanelGeometry.partnerWidth, 1, accuracy: 0.02)
    }

    func testUnknownSpeakerAndLongSentenceStayProvisionalAndUnabridged() {
        let text = Array(repeating: "Wort", count: 60).joined(separator: " ")
        let frame = DuoFrame(turns: [], draft: text, draftFromHome: nil, hearing: true)
        XCTAssertNil(frame.draftFromHome)
        XCTAssertEqual(frame.draft, text)
        for design in DuoDesign.allCases {
            XCTAssertTrue(frame.visibleTurns(design, reader: .partner).isEmpty)
        }
    }
}
