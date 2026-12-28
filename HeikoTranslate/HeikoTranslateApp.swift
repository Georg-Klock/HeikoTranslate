import SwiftUI

@main
struct HeikoTranslateApp: App {
    init() {
        // Touch the logger immediately so every launch is recorded, even one
        // where the user opens the app and does nothing — "it did nothing" is
        // exactly the report we need evidence for.
        diag("app", "process start")
    }

    /// The in-app text-size setting, applied HERE rather than inside
    /// `ContentView`.
    ///
    /// This is the whole reason the slider only appeared to work: a
    /// `.dynamicTypeSize(…)` written inside a view's own `body` applies to
    /// that view's DESCENDANTS, not to the view itself — so `ContentView`'s
    /// own `@ScaledMetric` properties, which is where the transcript's point
    /// sizes live, kept reading the unmodified environment. Semantic fonts
    /// further down the tree scaled; the bubbles did not, which looked like
    /// "it only works inside settings".
    ///
    /// Applied one level up, `ContentView` inherits it and every size in the
    /// app moves together.
    @AppStorage(TextSize.key) private var textSizeStep = TextSize.defaultStep

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-DuoRealtimeReplay") {
                    DuoReplayLauncher()
                } else if ProcessInfo.processInfo.arguments.contains("-DuoDeviceDemo") {
                    DuoDemo(onDevice: true)
                } else if ProcessInfo.processInfo.arguments.contains("-DuoDemo") {
                    DuoDemo(design: DuoDesign(rawValue: UserDefaults.standard.string(forKey: "DuoDesign") ?? "") ?? .captions,
                            stillAt: UserDefaults.standard.object(forKey: "DuoStill").map { _ in UserDefaults.standard.double(forKey: "DuoStill") })
                } else {
                    ContentView()
                }
                #else
                ContentView()
                #endif
            }
                .modifier(TextSizeOverride(step: textSizeStep))
        }
    }
}
