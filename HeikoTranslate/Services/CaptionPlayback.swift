import AVFoundation

/// Playback for the translated response after the user has released the mic.
/// This engine has no input node connection and uses a play-only session.
@MainActor
final class CaptionPlayback {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()

    init(format: AVAudioFormat, muted: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        if muted { engine.mainMixerNode.outputVolume = 0 }
        do {
            try engine.start()
            player.play()
        } catch {
            stop()
            throw error
        }
    }

    func enqueue(_ buffer: AVAudioPCMBuffer) { player.scheduleBuffer(buffer) }

    func stop() {
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
