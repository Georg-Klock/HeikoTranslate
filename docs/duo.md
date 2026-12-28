# Face-to-face interpreting

## Foundation

The worktree starts at engine-picker commit `cc65b4493b54e768fd148b10b06bdefc1c741572`. It contains main at `72441d5` plus 17 commits. [PR 180](https://github.com/Georg-Klock/HeikoTranslate/pull/180) passed the L0, lint and L1 checks. Duo retains its engine picker and shared routing. Build 97 opens in horizontal-hinge Live captions and defaults to OpenAI Realtime. The back control opens the original single-reader view.

## Display feasibility

Apple provides an inner app scene and a system-managed outer camera accessory. The app registers the accessory on its visible capture interface. Eligibility depends on an open device, a foreground full-screen inner scene and an active capture session. SwiftUI reports availability separately from user enablement. Closing the phone, ending capture or leaving the foreground can remove the content. The external-display accessory serves a connected external display. It does not grant access to the built-in cover. [Apple capture guide](https://developer.apple.com/documentation/avfoundation/registering-a-camera-capture-accessory-on-iphone-duo) · [SwiftUI API](https://developer.apple.com/documentation/swiftui/cameracaptureaccessory)

Tabletop mode and the design gallery run without a camera. The separate **Sprechlupe mit Kamera** mode is a visible rear-camera magnifier for reading lips and gestures across the table. The user selects it in the Duo menu. A local preview layer receives the video. A zoom control enlarges it. The capture session has one video input, no audio input and no image or movie outputs. It leaves audio-session configuration to the interpreter. Leaving the view or losing active scene status stops capture. No camera image is saved, logged, processed by a translation vendor or transmitted.

In the iOS 27.1 SDK path SwiftUI registers the partner caption view on that visible capture interface, observes accessory availability and offers a switch when eligible. The installed SDK compiles the local magnifier and single-screen fallback. The newer conditional scene-accessory code still requires compilation on the 27.1+ SDK and testing on Duo hardware.

Closed use has one system-selected main screen. Open, partially open and tabletop poses can change the scene geometry. The hinge API on newer SDKs describes geometry and angle. It does not authorize an accessory. Layout follows available bounds. The user chooses face-to-face seating explicitly. Rotation, the active panel, lock/unlock and authentication must be tested on a Duo. The camera-accessory reference provides no app-controlled unlock or orientation override. [Apple display and hinge talk](https://developer.apple.com/videos/play/tech-talks/111464/) · [Duo design guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo)

The development host has Xcode 26.6 (17F113), the iOS 26.5 SDK and macOS 26.5.2. The installed SwiftUI interface lacks CameraCaptureAccessory. Xcode 27.1 supplies the iOS 27.1 SDK and requires macOS 26.6 or later. A side-by-side installation on a compatible host can use a per-command DEVELOPER_DIR. The current toolchain remains selected. Simulator can check content but Apple requires hardware for camera capture. [Xcode requirements](https://developer.apple.com/xcode/system-requirements)

## Using the prototype

Launch the app to enter Live captions. The language pill opens settings and its **Duo** menu. **Tischmodus** places the partner at the far end of an ordinary phone and rotates that reader by half a turn. Heiko controls interpretation with one microphone button. Returning to the original view keeps the same model. **Sprechlupe mit Kamera** opens the camera aid and owner captions. **Demo ansehen** opens a fictional, looping German–English conversation with a design picker, pause, next utterance and presentation controls. Demo is available when interpretation is stopped.

The preferred open posture has a horizontal hinge. Heiko reads the large inner panel in broad portrait. The partner reads the cover in landscape. The gallery preserves the rectangular screen proportions and physical width relationship from Apple's resolution and PPI figures. Its dimensions are a design reference. Live layouts take their size and safe areas from the actual scene. [Apple technical specifications](https://support.apple.com/en-us/148588)

## Three views of the same exchange

| Proposal | Inner display | Outer display |
| --- | --- | --- |
| [Conversation](duo/conversation.png) | Bilingual chat with right/left speaker placement | Latest two shared turns with the partner language first |
| [Live captions](duo/captions.png) | Current turn and one quieter preceding sentence | Current subtitle, with the original below at ordinary text sizes |
| [Minimal interpreter](duo/minimal.png) | One utterance and a listening indicator | One partner-language utterance and a speaker cue |

**Live captions is the default.** The short context on the inner screen helps someone catch a missed sentence. A single prominent translation on the panoramic cover gives the partner one place to glance before looking up. Conversation supports rereading. Minimal uses the fewest words but removes context immediately. The recommendation is a design judgment pending face-to-face trials.

[Watch the synchronized, fictional conversation](duo/heiko-duo-loop.mp4). The movie is an actual recording of the SwiftUI gallery on a large simulator canvas with system chrome cropped away. Script timing is fixed. It is not a recording of vendor inference or physical accessory activation.

## Visual identity

The original and Duo owner views share HeikoFlagPill and HeikoMicFace, including the original MicIcon asset, muted state, glass fallback and live microphone rings. Duo uses ChatBubbleShape, ChatMetrics and Palette for the indigo home turn, charcoal partner turn, hairline strokes and bilingual typography. The owner's listening state sits above the circular microphone. The cover has a compact reader-language capsule and a single large caption. Settings and microphone controls belong to the owner.

## Shared state and privacy

ContentView owns the sole ConversationViewModel. The service submits a completed utterance through acceptUtterance. A DuoFrame borrows the shared messages by identity, carries the current provisional transcript and direction, and exposes localized status. Both readers project the same source/translation pair in the appropriate order. Turn arbitration, socket cardinality, audio capture, AEC, playback and reconnection stay in the existing pipeline. The gallery drives the same reader code from a separate clock and fictional data.

Selecting a sharing mode records the current message count. Only subsequent commits and the current draft can reach shared readers. Manual stop advances that boundary. The owner can still return to the original history. Display appearance, rotation, accessory enablement and reattachment perform no session or microphone operations. The partner view accepts presentation values and has no navigation into owner settings or logs. Camera permission, capture interruptions and display availability are independent of microphone ownership.

## Verification

The separate application identifier allows this prototype to coexist with the original app. Build 96 installed alongside the original app and launched through its normal entry point on an iPhone 14 Pro running iOS 27.2.1. Full physical two-person interpreting, magnifier permission and rotation, audio routes, sustained thermals and energy, as well as native Duo folds, lock/unlock, accessory availability and optical display synchronization require device verification. See [the test record](../TESTING.md#duo-prototype).
