import XCTest
@testable import HeikoTranslate

@MainActor
final class DuoPresentationTests: XCTestCase {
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
