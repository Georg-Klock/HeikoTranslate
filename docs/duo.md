# Face-to-face interpreting

## Foundation

The worktree starts at engine-picker commit `cc65b4493b54e768fd148b10b06bdefc1c741572`. It contains main at `72441d5` plus 17 commits. [PR 180](https://github.com/Georg-Klock/HeikoTranslate/pull/180) passed the L0, lint and L1 checks. Duo retains its engine picker and shared routing. Build 97 opens in horizontal-hinge Live captions and defaults to OpenAI Realtime. The back control opens the original single-reader view.

## Display feasibility

Apple provides an inner app scene and a system-managed outer camera accessory. The app registers the accessory on its visible capture interface. Eligibility depends on an open device, a foreground full-screen inner scene and an active capture session. SwiftUI reports availability separately from user enablement. Closing the phone, ending capture or leaving the foreground can remove the content. The external-display accessory serves a connected external display. It does not grant access to the built-in cover. [Apple capture guide](https://developer.apple.com/documentation/avfoundation/registering-a-camera-capture-accessory-on-iphone-duo) · [SwiftUI API](https://developer.apple.com/documentation/swiftui/cameracaptureaccessory)

Tabletop mode and the design gallery run without a camera. **Beide Displays mit Kamera** starts a rear-camera light meter for the cover. The camera permission prompt and owner settings explain the meter. The app leaves system privacy indicators intact. The caption readers show no camera imagery, icons or status banners. SwiftUI registers `CameraCaptureAccessory` on the visible owner reader on iOS 27.1 or later. The language pill exposes the lighting range to VoiceOver and opens settings, which suspends capture.

The capture session uses a rear video input and a video output with no sample-buffer delegate. There is no preview layer, photo output, movie output or audio input. The app reads lens aperture, exposure duration and ISO once per second to estimate the lighting facing the partner. Bright light increases text weight and secondary contrast. Dim light softens white text. Separate thresholds for entering and leaving each range reduce flicker. The app neither saves nor transmits camera imagery. It leaves audio configuration to the interpreter and stops capture when the view disappears or the scene becomes inactive.

Closed use has one system-selected main screen. Open, partially open and tabletop poses can change the scene geometry. On iOS 27.1 and later, `onHingeChange` distinguishes closed, partially open and fully open states. Hinge state alone never starts capture. Holding the microphone on an open Duo arms cover sharing. Folding closed cancels the hold. Reopening never starts capture. Layout follows available bounds. Rotation, the active panel, lock/unlock and authentication must be tested on a Duo. The camera-accessory reference provides no app-controlled unlock or orientation override. [Apple display and hinge talk](https://developer.apple.com/videos/play/tech-talks/111464/) · [Duo design guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo)

The iOS 26.5 SDK lacks the cover accessory API. For Duo hardware, build 98 used Xcode 27.3 (27C47) on macOS 27.3.1. A per-command `DEVELOPER_DIR` selected that installation while preserving Xcode 26.6 as the system default. Simulator can check content but Apple requires hardware for camera capture. [Xcode requirements](https://developer.apple.com/xcode/system-requirements)

## Using the prototype

Launch the app to enter Live captions. On an open Duo the language pill touches the top center of the inner screen. The cover, tabletop and ordinary iPhone layouts keep their own insets. Hold the microphone for either person and release between turns. Sliding out of the button also stops recording. The automatic cover stays visible for up to 30 seconds after release so both readers can finish the sentence. Explicit camera mode remains available independently. Owner settings cancel capture. The language pill opens settings and its **Duo** menu. **Tischmodus** places the partner at the far end of an ordinary phone and rotates that reader by half a turn. Heiko controls interpretation with one microphone button. Returning to the original view keeps the same model. **Beide Displays mit Kamera** explicitly requests the accessory, including when the microphone is off. Choose **Duo → Tischmodus** to turn off the light meter and use one screen. **Demo ansehen** opens a fictional, looping German–English conversation with a design picker, pause, next utterance and presentation controls. Demo is available when interpretation is stopped.

The preferred open posture has a horizontal hinge. Heiko reads the large inner panel in broad portrait. The partner reads the cover in landscape. The gallery preserves the rectangular screen proportions and physical width relationship from Apple's resolution and PPI figures. Its dimensions are a design reference. Live layouts take their size and safe areas from the actual scene. [Apple technical specifications](https://support.apple.com/en-us/148588)

### Demo on both physical displays

Open the phone and choose **Duo → Demo ansehen → Beide Displays mit Kamera**. Allow camera access for automatic contrast. The German reader occupies the inner screen, and iOS presents the English reader on the cover when eligible. The close button ends capture and returns to the gallery. The ordinary gallery and tabletop mode do not activate the camera.

The demo and live interpreter both use `DuoCaptureInterface`. The demo supplies the two readers with a single observable `DuoDemoPlayback` clock. Only the owner advances it. The cover reads the current turn even when attached mid-sentence. Pause and next-sentence controls affect both readers. No microphone, translation client or live history participates in the demo.

## Three views of the same exchange

| Proposal | Inner display | Outer display |
| --- | --- | --- |
| [Conversation](duo/conversation.png) | Bilingual chat with right/left speaker placement | Latest two shared turns with the partner language first |
| [Live captions](duo/captions.png) | Current turn and one quieter preceding sentence | Current subtitle, with the original below at ordinary text sizes |
| [Minimal interpreter](duo/minimal.png) | One utterance and a listening indicator | One partner-language utterance and a speaker cue |

**Live captions is the default.** The short context on the inner screen helps someone catch a missed sentence. A single prominent translation on the panoramic cover gives the partner one place to glance before looking up. Conversation supports rereading. Minimal uses the fewest words but removes context immediately. The recommendation is a design judgment pending face-to-face trials.

[Watch the synchronized, fictional conversation](duo/heiko-duo-loop.mp4). The loop uses SwiftUI gallery frames rendered by the device test host at scripted intervals. Both sides follow the same four fictional turns. The timings illustrate the design and do not measure Soniox or either display’s refresh rate.

## Visual identity

Build 105 places the centered language pill flush with the top of the open inner display. These [inner](duo/inner.png) and [cover](duo/cover.png) reader images use the same fictional reply rendered by SwiftUI at the measured window sizes. They omit system chrome. The gallery movie above illustrates the earlier spacing.

The original and Duo owner views share HeikoFlagPill and HeikoMicFace, including the original MicIcon asset, muted state, glass fallback and live microphone rings. Duo uses ChatBubbleShape, ChatMetrics and Palette for the indigo home turn, charcoal partner turn, hairline strokes and bilingual typography. The owner sees the current sentence near the top, one quieter preceding line where it fits and a circular microphone below. The cover has a compact reader-language capsule and a single large caption. Settings and microphone controls belong to the owner.

## Shared state and privacy

### Device-specific engine choice

The owner can select Soniox in the existing engine picker and use the same local credential as the original app. Both readers share one bidirectional translation stream. The separate Soniox speech synthesis connection supplies playback. The partner screen never opens its own connection.

On a paired development device, the Debug launch arguments `-DuoLive -DuoLiveEngine soniox` save that choice through the picker’s normal preference and open the two readers with the microphone off. Later launches retain the selected engine. Fresh installs still default to OpenAI Realtime. Changing providers requires an explicit selection.

### Personal OpenAI credentials

The iOS Debug build offers **Duo → OpenAI-Schlüssel** while interpreting is stopped. Key entry is confined to the owner screen. Before saving, an ephemeral WebSocket uses the interpreter's actual configuration and waits for `session.updated`. It sends no speech and closes after verification. A failed check leaves any existing Keychain entry intact. Both OpenAI engines look up the device entry when opening a connection. With no entry, the previous local plist lookup remains available. Removing a device entry does not revoke a key at OpenAI.

The item uses `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` without synchronization. This is a personal prototype workflow. A distributed app should use a backend with short-lived client credentials. See [OpenAI key safety](https://help.openai.com/en/articles/5112595-best-practices-for-api-key-safety). The setup and test launch paths are excluded from Release.

### Reader isolation

ContentView owns the sole ConversationViewModel. The service submits a completed utterance through acceptUtterance. A DuoFrame borrows the shared messages by identity, carries the current provisional transcript and direction, and exposes localized status. Both readers project the same source/translation pair in the appropriate order. Turn arbitration, socket cardinality, audio capture, AEC, playback and reconnection stay in the existing pipeline. The gallery drives the same reader code from a separate clock and fictional data.

Soniox sends provisional revisions through `InterpreterHub` to one model callback. Each frame replaces the non-final suffix of the original and translated text. These drafts never feed turn arbitration or playback. Both readers keep their latest complete line until words arrive in their own language. The draft shares a visual position with its eventual committed turn. The cover shows only the current caption. Larger accessibility sizes omit secondary text, and long captions advance through measured pages. VoiceOver receives the full primary sentence.

Selecting a sharing mode records the current message count. Only subsequent commits and the current draft can reach shared readers. Releasing the microphone lets the current translation finish on both displays. The owner can still return to the original history. Display appearance, rotation, accessory enablement and reattachment perform no session or microphone operations. The partner view accepts presentation values and has no navigation into owner settings or logs. Camera permission, capture interruptions and display availability are independent of microphone ownership.

## Verification

The separate application identifier allows this prototype to coexist with the original app. Build 96 launched normally on an iPhone 14 Pro. Build 98 ran the single-screen gallery on a physical Duo. Builds 99 and 100 displayed the fictional conversation on both physical panels on iOS 27.2.1. Build 100 removed the video preview. The app reported two foreground-active windows, 669 × 951 points inside and 678 × 466 points on the cover. The German and English views advanced through the same four scripted turns.

Build 104 tested two distinct microphone holds with a muted synthetic source, two releases and one Soniox service start. Build 103 verified translated drafts and commits in both directions through Soniox on both physical readers, with one service start. Live two-person interpreting, audio routes, sustained thermals and energy, folding and locking during capture, contrast behavior across real lighting conditions, and optical display synchronization still require device verification. See [the test record](../TESTING.md#duo-prototype).
