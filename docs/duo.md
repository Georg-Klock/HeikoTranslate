# Face-to-face interpreting

## Foundation

The worktree starts at engine-picker commit `cc65b4493b54e768fd148b10b06bdefc1c741572`. It contains main at `72441d5` plus 17 commits. [PR 180](https://github.com/Georg-Klock/HeikoTranslate/pull/180) passed the L0, lint and L1 checks. Its Soniox default, engine picker and shared routing code are part of this prototype.

## Display feasibility

Apple provides an inner app scene and a system-managed outer camera accessory. The app registers the accessory on its visible capture interface. Eligibility depends on an open device, a foreground full-screen inner scene and an active capture session. SwiftUI reports availability separately from user enablement. Closing the phone, ending capture or leaving the foreground can remove the content. The external-display accessory serves a connected external display. It does not grant access to the built-in cover. [Apple capture guide](https://developer.apple.com/documentation/avfoundation/registering-a-camera-capture-accessory-on-iphone-duo) · [SwiftUI API](https://developer.apple.com/documentation/swiftui/cameracaptureaccessory)

An audio-only conversation offers no camera feature that requires images. A visible preview solely to enable subtitles would still activate the camera for display access. The prototype requests only the existing microphone permission and uses the existing playAndRecord / voiceChat session. A separately justified camera workflow would need consent, a visible purpose and on-device testing of audio ownership, interruptions and routing.

Closed use has one system-selected main screen. Open, partially open and tabletop poses can change the scene geometry. The hinge API on newer SDKs describes geometry and angle. It does not authorize an accessory. Layout follows available bounds. The user chooses face-to-face seating explicitly. Rotation, the active panel, lock/unlock and authentication must be tested on a Duo. The camera-accessory reference provides no app-controlled unlock or orientation override. [Apple display and hinge talk](https://developer.apple.com/videos/play/tech-talks/111464/) · [Duo design guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo)

The development host has Xcode 26.6 (17F113), the iOS 26.5 SDK and macOS 26.5.2. The installed SwiftUI interface lacks CameraCaptureAccessory. Xcode 27.1 supplies the iOS 27.1 SDK and requires macOS 26.6 or later. A side-by-side installation on a compatible host can use a per-command DEVELOPER_DIR. The current toolchain remains selected. Simulator can check content but Apple requires hardware for camera capture. [Xcode requirements](https://developer.apple.com/xcode/system-requirements)
