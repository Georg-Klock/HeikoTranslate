import SwiftUI
import UIKit

/// One touch owns the microphone until lift, slide-out or cancellation.
/// UIKit supplies a synchronous cancellation path even when iOS takes the
/// gesture. Re-entering the circle never begins another hold.
struct HoldToTalkControl: UIViewRepresentable {
    let label: String
    let press: () -> Void
    let release: () -> Void

    func makeUIView(context: Context) -> Contact {
        let control = Contact()
        control.isAccessibilityElement = true
        control.accessibilityIdentifier = "heiko.holdToTalk"
        control.accessibilityTraits = [.button, .allowsDirectInteraction]
        return control
    }

    func updateUIView(_ control: Contact, context: Context) {
        control.accessibilityLabel = label
        control.press = press
        control.release = release
    }

    static func dismantleUIView(_ uiView: Contact, coordinator: ()) {
        uiView.finish()
    }

    final class Contact: UIControl {
        var press: (() -> Void)?
        var release: (() -> Void)?
        private var held = false

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            hypot(point.x - bounds.midX, point.y - bounds.midY) <= min(bounds.width, bounds.height) / 2
        }

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard !held, window != nil, point(inside: touch.location(in: self), with: event) else { return false }
            held = true
            press?()
            return true
        }

        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard held, point(inside: touch.location(in: self), with: event) else {
                finish()
                return false
            }
            return true
        }

        override func endTracking(_ touch: UITouch?, with event: UIEvent?) { finish() }

        override func cancelTracking(with event: UIEvent?) {
            finish()
            super.cancelTracking(with: event)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { finish() }
        }

        func finish() {
            guard held else { return }
            held = false
            release?()
        }
    }
}
