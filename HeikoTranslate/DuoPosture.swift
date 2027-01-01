import SwiftUI

/// Only a deliberate start on an open Duo can arm automatic sharing.
/// Display changes never own or restart audio. A manual stop overrides a fold.
struct DuoCoverPolicy {
    enum Posture { case unknown, closed, open }
    var posture: Posture = .unknown
    var automatic = true
    var armed = false

    var offersStart: Bool { automatic && posture == .open }
    var ownerOnly: Bool { posture == .closed || offersStart }

    func presentsAccessory(explicit: Bool, listening: Bool, privateSheet: Bool) -> Bool {
        guard !privateSheet, posture != .closed else { return false }
        return explicit || (offersStart && armed && listening)
    }
}

extension View {
    @ViewBuilder
    func observeDuoPosture(_ update: @escaping (DuoCoverPolicy.Posture) -> Void) -> some View {
        #if compiler(>=6.4) && !DUO_SDK_27_0
        if #available(iOS 27.1, *) {
            onHingeChange { _, context in
                guard let hinge = context.hinge else { update(.unknown); return }
                if hinge.status == .closed { update(.closed) }
                else if hinge.status == .partiallyOpen || hinge.status == .fullyOpen { update(.open) }
                else { update(.unknown) }
            }
        } else { self }
        #else
        self
        #endif
    }
}
