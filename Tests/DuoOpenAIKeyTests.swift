#if DEBUG
import XCTest
@testable import HeikoTranslate

final class DuoOpenAIKeyTests: XCTestCase {
    func testInvalidInputStaysLocal() {
        for entry in ["", "REPLACE-ME", "sk-short", "sk-admin-" + UUID().uuidString,
                      "sk-" + UUID().uuidString + "\r\nInjected: true"] {
            XCTAssertNil(DuoOpenAIKey.normalize(entry))
        }
        let synthetic = "sk-" + UUID().uuidString
        XCTAssertEqual(DuoOpenAIKey.normalize("  \(synthetic)\n"), synthetic)
    }

    func testKeychainRotationIsScopedToOneService() {
        // Never use the personal item's service, even on a connected phone.
        let store = DuoOpenAIKey(service: "DuoKeyTest." + UUID().uuidString)
        defer { _ = store.remove() }
        XCTAssertNil(store.read())
        let first = "sk-" + UUID().uuidString
        let replacement = "sk-" + UUID().uuidString
        XCTAssertTrue(store.save(first))
        XCTAssertFalse(store.save(""))
        XCTAssertEqual(store.read(), first)
        XCTAssertTrue(store.save(replacement))
        XCTAssertEqual(store.read(), replacement)
        XCTAssertTrue(store.remove())
        XCTAssertNil(store.read())
    }

    func testConnectionAndBillingFailuresAreNotKeyRevocations() {
        XCTAssertEqual(DuoOpenAIKey.Verdict.failure(code: "expired_secret_key"), .rejected)
        XCTAssertEqual(DuoOpenAIKey.Verdict.failure(code: nil, status: 401), .rejected)
        XCTAssertEqual(DuoOpenAIKey.Verdict.failure(code: "model_not_found"), .unavailable)
        XCTAssertEqual(DuoOpenAIKey.Verdict.failure(code: "insufficient_quota"), .quota)
        XCTAssertEqual(DuoOpenAIKey.Verdict.failure(code: nil, status: 429), .quota)
        XCTAssertEqual(DuoOpenAIKey.Verdict.failure(code: nil, status: 503), .network)
    }

    func testServerEchoNeverPassesThroughAsAKey() {
        let marker = "sk-" + UUID().uuidString
        var failure: String?
        let socket = RealtimeSocketSession(dialect: OpenAIInterpreterDialect(pair: ["de", "en"], languageSet: ["de", "en"]),
                                           apiKey: marker) { event in
            if case .error(let message) = event { failure = message }
        }
        defer { socket.close() }
        socket.handleServerMessageForTesting(#"{"type":"error","error":{"code":"invalid_api_key","message":"\#(marker) or sk-masked***sample"}}"#)
        XCTAssertTrue(failure?.contains("invalid_api_key") == true)
        XCTAssertFalse(failure?.contains(marker) ?? true)
        XCTAssertFalse(failure?.contains("masked") ?? true)
    }
}
#endif
