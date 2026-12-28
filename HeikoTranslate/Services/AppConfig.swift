import Foundation

/// Loads local secrets that must never be committed to git.
///
/// Setup: copy `HeikoTranslate/Resources/Secrets.plist.example` to
/// `HeikoTranslate/Resources/Secrets.plist` and fill in your Gemini API
/// key (console at aistudio.google.com). `Secrets.plist` is gitignored.
enum AppConfig {

    // One guard per failure, each named. These used to be a single guard
    // with a single "missing Secrets.plist" message — and under simulator
    // load a TRANSIENT read failure took that path and killed the app while
    // the file sat right there, its message sending the debugging the wrong
    // way (GitHub #68). A fatal error is still right for every one of these
    // (the app cannot run without the key); the message now says which
    // stage actually failed.
    static var geminiAPIKey: String = {
        guard let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist") else {
            fatalError("""
                Secrets.plist is not in the app bundle. Copy \
                HeikoTranslate/Resources/Secrets.plist.example and fill in a real key.
                """)
        }
        guard let data = try? Data(contentsOf: url) else {
            fatalError("""
                Secrets.plist is in the bundle but could not be READ — a \
                transient I/O failure, not a missing file (GitHub #68).
                """)
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            fatalError("Secrets.plist was read but does not parse as a plist dictionary.")
        }
        guard let key = plist["GEMINI_API_KEY"] as? String, !key.isEmpty else {
            fatalError("Secrets.plist parses but has no non-empty GEMINI_API_KEY entry.")
        }
        return key
    }()

    /// The key for the chosen engine. Gemini's stays the fatal read above:
    /// it is the default engine and the app cannot run without it. The
    /// others are read SOFTLY — a build without an OpenAI or xAI key still
    /// runs on Gemini, and choosing the missing engine surfaces as a session
    /// error that names the missing entry ("no API key for openai/de").
    static func apiKey(for engine: TranslationEngine) -> String {
        #if DEBUG && os(iOS)
        if engine == .openAIRealtime || engine == .openAI,
           let personalKey = DuoOpenAIKey.device.read() { return personalKey }
        #endif
        if engine == .gemini { return geminiAPIKey }
        guard let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let key = plist[engine.secretsKey] as? String, key != "REPLACE-ME"
        else { return "" }
        return key
    }

    /// Where "Zum Aktualisieren antippen" leads: this app's install page,
    /// read from `APP_UPDATE_URL` in Secrets.plist. Optional and read
    /// SOFTLY, unlike the key above — a build without it still shows the
    /// update sentence, the tap just has nowhere to go. It lives in
    /// Secrets.plist rather than the repo because the value is an unlisted
    /// App Store link: publishing it in a public repository would unlist it.
    /// GitHub #9.
    static var appUpdateURL: URL? = {
        guard let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let string = plist["APP_UPDATE_URL"] as? String, !string.isEmpty
        else { return nil }
        return URL(string: string)
    }()
}
