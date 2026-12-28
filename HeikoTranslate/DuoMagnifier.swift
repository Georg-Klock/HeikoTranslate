import AVFoundation
import SwiftUI

/// A visible optical aid for lip-reading across a table. Only a preview layer
/// receives video. There are no photo, movie, sample-buffer or audio outputs.
private final class MagnifierCamera {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "duo.magnifier")
    private var device: AVCaptureDevice?

    @MainActor func start() async -> AVCaptureDevice? {
        await withCheckedContinuation { result in
            queue.async {
                if self.device == nil {
                    guard let rear = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                          let input = try? AVCaptureDeviceInput(device: rear),
                          self.session.canAddInput(input) else {
                        result.resume(returning: nil)
                        return
                    }
                    self.session.beginConfiguration()
                    self.session.automaticallyConfiguresApplicationAudioSession = false
                    if self.session.canSetSessionPreset(.vga640x480) { self.session.sessionPreset = .vga640x480 }
                    self.session.addInput(input)
                    self.session.commitConfiguration()
                    self.device = rear
                }
                self.session.startRunning()
                result.resume(returning: self.session.isRunning ? self.device : nil)
            }
        }
    }

    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }
}

private struct MagnifierPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let camera: AVCaptureDevice?

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var coordinator: AVCaptureDevice.RotationCoordinator?
        var rotation: NSKeyValueObservation?

        func orient(for device: AVCaptureDevice) {
            guard coordinator?.device != device else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
            self.coordinator = coordinator
            rotation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] value, _ in
                let angle = value.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async {
                    guard let connection = self?.preview.connection, connection.isVideoRotationAngleSupported(angle) else { return }
                    connection.videoRotationAngle = angle
                }
            }
        }
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.preview.videoGravity = .resizeAspectFill
        surface.preview.session = session
        return surface
    }

    func updateUIView(_ surface: Surface, context: Context) {
        if let camera { surface.orient(for: camera) }
    }
}

struct DuoMagnifier: View {
    @ObservedObject var model: ConversationViewModel
    let sharingFrom: Int
    let openOwnerSettings: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            DuoCaptureInterface(lang: model.homeLang,
                                partner: DuoPartnerDisplay(model: model, sharingFrom: sharingFrom))
            DuoReaderView(frame: DuoFrame(model: model, sharingFrom: sharingFrom),
                          reader: .home, design: .captions, openOwnerSettings: openOwnerSettings)
        }
    }
}

/// The only owner of the rear camera. The accessory gets a reader, never a
/// capture session. A fictional reader and a live reader use the same path.
struct DuoCaptureInterface<Partner: View>: View {
    let lang: TurnLogic.Lang
    let partner: Partner
    @Environment(\.scenePhase) private var phase
    @State private var camera = MagnifierCamera()
    @State private var device: AVCaptureDevice?
    @State private var unavailable = false
    @State private var enlarged = false
    @State private var accessoryAvailable = false
    @State private var shareCaptions = true

    var body: some View {
        captureInterface
            .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.wasInterruptedNotification, object: camera.session)) { _ in
                unavailable = true
            }
            .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.didStartRunningNotification, object: camera.session)) { _ in
                unavailable = false
            }
            .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.runtimeErrorNotification, object: camera.session)) { _ in
                unavailable = true
            }
            .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.interruptionEndedNotification, object: camera.session)) { _ in
                unavailable = !camera.session.isRunning
            }
            .task(id: phase) {
                guard phase == .active else {
                    device = nil
                    camera.stop()
                    return
                }
                guard await AVCaptureDevice.requestAccess(for: .video), !Task.isCancelled else {
                    if !Task.isCancelled { unavailable = true }
                    return
                }
                let activeCamera = await camera.start()
                guard !Task.isCancelled else { return }
                device = activeCamera
                unavailable = activeCamera == nil
            }
            .onDisappear {
                device = nil
                camera.stop()
            }
    }

    @ViewBuilder private var captureInterface: some View {
        // Xcode 27.1 supplies the newer SwiftUI module. The ordinary phone
        // build still compiles and exercises the preview on the 26.x SDK.
        #if compiler(>=6.4) && !DUO_SDK_27_0
        if #available(iOS 27.1, *) {
            preview.sceneAccessory {
                CameraCaptureAccessory(isEnabled: $shareCaptions) {
                    partner
                }
                .onAvailabilityChange { available in accessoryAvailable = available }
            }
        } else { preview }
        #else
        preview
        #endif
    }

    private var preview: some View {
        ZStack {
            Color.black
            if phase == .active {
                MagnifierPreview(session: camera.session, camera: device)
                    .scaleEffect(enlarged ? 1.8 : 1)
                    .clipped().accessibilityHidden(true)
            }
            if unavailable {
                Text(lang.duoText("Kamera nicht verfügbar", "Camera unavailable", "Cámara no disponible", "카메라를 사용할 수 없습니다"))
                    .padding().background(.black)
            }
            VStack {
                HStack {
                    Label(lang.duoText("Sprechlupe", "Speech magnifier", "Lupa de conversación", "입 모양 확대"), systemImage: "video")
                        .padding(8).background(.black.opacity(0.75), in: Capsule())
                    Spacer()
                    if device != nil && !unavailable {
                        Button { enlarged.toggle() } label: { Text(enlarged ? "1.8×" : "1×").monospacedDigit() }
                            .frame(minWidth: 48, minHeight: 44).background(.black.opacity(0.75), in: Capsule())
                            .accessibilityLabel(lang.duoText("Vergrößerung", "Magnification", "Aumento", "확대"))
                            .accessibilityValue(enlarged ? "1.8×" : "1×")
                    }
                }
                Spacer()
                if accessoryAvailable {
                    Toggle(lang.duoText("Untertitel außen", "Partner captions", "Subtítulos externos", "외부 자막"), isOn: $shareCaptions)
                        .padding(8).background(.black.opacity(0.75))
                }
            }.font(.subheadline.weight(.medium)).padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}


/// Each accessory attachment subscribes to the same owner's conversation.
/// A loss of eligibility destroys only this subscriber.
private struct DuoPartnerDisplay: View {
    @ObservedObject var model: ConversationViewModel
    let sharingFrom: Int

    var body: some View {
        DuoReaderView(frame: DuoFrame(model: model, sharingFrom: sharingFrom), reader: .partner, design: .captions)
            .foregroundStyle(.white).preferredColorScheme(.dark)
    }
}
