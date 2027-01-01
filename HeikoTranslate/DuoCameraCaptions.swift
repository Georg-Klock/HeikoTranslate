import AVFoundation
import SwiftUI

/// A relative reading of light on the partner's side, not a calibrated lux value.
/// The dead band prevents small exposure changes from restyling a sentence.
enum DuoContrast: Equatable, Sendable {
    case dim, standard, bright

    func adjusted(aperture: Double, seconds: Double, iso: Double) -> Self {
        guard aperture > 0, seconds > 0, iso > 0 else { return self }
        let ev = log2(aperture * aperture * 100 / (seconds * iso))
        guard ev.isFinite else { return self }
        if ev < 3 || (self == .dim && ev < 4) { return .dim }
        if ev > 9 || (self == .bright && ev > 8) { return .bright }
        return .standard
    }

    func label(_ lang: TurnLogic.Lang) -> String {
        switch self {
        case .dim: return lang.duoText("Wenig Licht", "Low light", "Poca luz", "어두운 환경")
        case .standard: return lang.duoText("Normal", "Normal", "Normal", "보통")
        case .bright: return lang.duoText("Helles Licht", "Bright light", "Mucha luz", "밝은 환경")
        }
    }
}

extension EnvironmentValues {
    @Entry var duoContrast: DuoContrast = .standard
}

/// Only the serial queue touches the session and device. The app reads three
/// exposure properties. No preview layer, image callbacks, audio or recording.
private final class DuoLightMeter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "duo.exposure")
    private var session: AVCaptureSession?
    private var device: AVCaptureDevice?

    private func configure() -> Bool {
        guard let rear = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: rear) else { return false }
        let capture = AVCaptureSession()
        capture.automaticallyConfiguresApplicationAudioSession = false
        if capture.canSetSessionPreset(.vga640x480) { capture.sessionPreset = .vga640x480 }
        guard capture.canAddInput(input) else { return false }
        capture.addInput(input)
        // Keep autoexposure running without delivering any sample buffers to the app.
        let output = AVCaptureVideoDataOutput()
        guard capture.canAddOutput(output) else { return false }
        capture.addOutput(output)
        device = rear
        session = capture
        return true
    }

    func start() async -> Bool {
        await withCheckedContinuation { result in
            queue.async {
                guard self.session != nil || self.configure(), let session = self.session else {
                    result.resume(returning: false)
                    return
                }
                if !session.isRunning { session.startRunning() }
                result.resume(returning: session.isRunning)
            }
        }
    }

    func reading(after previous: DuoContrast) async -> DuoContrast? {
        await withCheckedContinuation { result in
            queue.async {
                guard let device = self.device, let session = self.session,
                      session.isRunning, !session.isInterrupted else {
                    result.resume(returning: nil)
                    return
                }
                let contrast = previous.adjusted(aperture: Double(device.lensAperture),
                                                 seconds: device.exposureDuration.seconds,
                                                 iso: Double(device.iso))
                result.resume(returning: contrast)
            }
        }
    }

    func stop() {
        queue.async {
            if self.session?.isRunning == true { self.session?.stopRunning() }
            self.session = nil
            self.device = nil
        }
    }
}

struct DuoCameraCaptions: View {
    @ObservedObject var model: ConversationViewModel
    let sharingFrom: Int
    let openOwnerSettings: () -> Void
    let stop: () -> Void
    var observe: ((DuoReader, DuoCaption?) -> Void)? = nil

    var body: some View {
        let frame = DuoFrame(model: model, sharingFrom: sharingFrom)
        VStack(spacing: 0) {
            DuoReaderView(frame: frame, reader: .home, design: .captions, openOwnerSettings: openOwnerSettings)
                .onChange(of: frame.caption(.home), initial: true) { _, caption in observe?(.home, caption) }
            DuoCaptureInterface(lang: model.homeLang, stop: stop,
                                partner: DuoPartnerDisplay(model: model, sharingFrom: sharingFrom, observe: observe))
        }
    }
}

@Observable private final class DuoLightState {
    var contrast: DuoContrast = .standard
    var unavailable = false
}

/// Both screens disclose camera use. Only the owner runs the meter, and the
/// stop control removes this entire interface and its scene accessory.
struct DuoCaptureInterface<Partner: View>: View {
    let lang: TurnLogic.Lang
    let stop: () -> Void
    let partner: Partner
    @Environment(\.scenePhase) private var phase
    @State private var meter = DuoLightMeter()
    @State private var light = DuoLightState()
    @State private var accessoryAvailable = false

    var body: some View {
        captureInterface
            .task(id: phase) {
                guard phase == .active else { meter.stop(); return }
                let allowed = await AVCaptureDevice.requestAccess(for: .video)
                guard !Task.isCancelled else { return }
                guard allowed, await meter.start() else {
                    if !Task.isCancelled { light.unavailable = true }
                    return
                }
                while !Task.isCancelled {
                    let reading = await meter.reading(after: light.contrast)
                    guard !Task.isCancelled else { return }
                    light.unavailable = reading == nil
                    if let reading { light.contrast = reading }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            .onDisappear { meter.stop() }
    }

    @ViewBuilder private var captureInterface: some View {
        #if compiler(>=6.4) && !DUO_SDK_27_0
        if #available(iOS 27.1, *) {
            meterControls.sceneAccessory {
                CameraCaptureAccessory {
                    DuoMeteredPartner(light: light, content: partner)
                }
                .onAvailabilityChange { available in accessoryAvailable = available }
            }
        } else { meterControls }
        #else
        meterControls
        #endif
    }

    private var meterControls: some View {
        let unavailable = lang.duoText("Kamera nicht verfügbar", "Camera unavailable", "Cámara no disponible", "카메라 사용 불가")
        let active = lang.duoText("Kamera an · Auto-Kontrast", "Camera on · Auto contrast", "Cámara activa · Contraste", "카메라 켜짐 · 자동 대비")
        let waiting = lang.duoText("Kamera · Warte auf Außendisplay", "Camera · Waiting for cover", "Cámara · Esperando pantalla", "카메라 · 외부 화면 대기 중")
        return HStack(spacing: 12) {
            Label(light.unavailable ? unavailable : (accessoryAvailable ? active : waiting),
                  systemImage: light.unavailable ? "camera.slash" : "camera")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityValue(accessoryAvailable ? light.contrast.label(lang) : "")
            Spacer(minLength: 0)
            Button(lang.duoText("Kamera aus", "Camera off", "Apagar cámara", "카메라 끄기"), action: stop)
                .frame(minHeight: 44).accessibilityIdentifier("duo.cameraOff")
        }
        .font(.footnote.weight(.medium))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 22)
        .background(Color.black)
    }
}

private struct DuoMeteredPartner<Content: View>: View {
    let light: DuoLightState
    let content: Content

    var body: some View {
        content.environment(\.duoContrast, light.contrast)
            .environment(\.duoCameraActive, true)
    }
}

extension EnvironmentValues {
    @Entry var duoCameraActive = false
}

struct DuoPartnerDisplay: View {
    @ObservedObject var model: ConversationViewModel
    let sharingFrom: Int
    var observe: ((DuoReader, DuoCaption?) -> Void)? = nil

    var body: some View {
        let frame = DuoFrame(model: model, sharingFrom: sharingFrom)
        DuoReaderView(frame: frame, reader: .partner, design: .captions)
            .foregroundStyle(.white).preferredColorScheme(.dark)
            .onChange(of: frame.caption(.partner), initial: true) { _, caption in observe?(.partner, caption) }
    }
}
