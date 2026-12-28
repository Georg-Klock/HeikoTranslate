import XCTest
@testable import HeikoTranslate

@MainActor
final class DuoPresentationTests: XCTestCase {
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
        await model.beginListening()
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
