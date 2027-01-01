import XCTest

/// Read the same source on either test destination. Device test resources
/// are copied individually and kept out of the application target.
private final class TestBundleMarker: NSObject {}

func testSourceURL(_ path: String) -> URL {
    #if targetEnvironment(simulator)
    return URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(path)
    #else
    return Bundle(for: TestBundleMarker.self).bundleURL
        .appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent + ".txt")
    #endif
}
