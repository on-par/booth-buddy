// Full-screen QR scanner (AVCaptureMetadataOutput, .qr only). A Booth Buddy code (boothbuddy://pair?...) turns the
// corners green, taps a light haptic, closes and connects with the code in hello. Any other QR code shows an amber
// toast and keeps scanning. No camera (denied, or the Simulator): "Camera access is off" with Open Settings and
// Enter code manually.
import SwiftUI
import BoothDesign
import BoothProtocol
import BoothSupport
#if os(iOS)
import AVFoundation
import UIKit

struct QRScannerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Called when the operator picks "Enter code manually".
    let enterManually: () -> Void

    @State private var camera = QRCamera()
    @State private var matched = false
    @State private var toast: String?
    @State private var toastToken = 0

    private let reticle: CGFloat = 250

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch camera.state {
            case .running, .starting:
                QRPreview(session: camera.session).ignoresSafeArea()
                scrim
                VStack(spacing: Theme.Space.m) {
                    Spacer()
                    ReticleCorners(color: matched ? Theme.Palette.ready : Theme.Palette.accent)
                        .frame(width: reticle, height: reticle)
                        .animation(.easeOut(duration: 0.15), value: matched)
                    Text("Point at the QR code on Booth Brain")
                        .font(Theme.Font.callout.weight(.semibold)).foregroundStyle(.white)
                    if camera.hasTorch { torchPill }
                    Spacer()
                    manualLink
                }
                .padding(.bottom, Theme.Space.l)
            case .unavailable:
                unavailable
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: Theme.Size.minTouch, height: Theme.Size.minTouch)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(Theme.Space.gutter)
            .accessibilityLabel("Close scanner")
        }
        .overlay(alignment: .top) {
            if let toast {
                Label(toast, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Font.callout.weight(.semibold))
                    .foregroundStyle(Theme.Palette.canvas)
                    .padding(.horizontal, Theme.Space.s).padding(.vertical, 10)
                    .background(Theme.Palette.warning, in: Capsule())
                    .padding(.top, 72)
                    .transition(.opacity)
            }
        }
        .onAppear {
            camera.onCode = { handle($0) }
            camera.start()
        }
        .onDisappear { camera.stop() }
        .statusBarHidden()
    }

    private var scrim: some View {
        Rectangle().fill(Color.black.opacity(0.45))
            .mask {
                Rectangle()
                    .overlay(RoundedRectangle(cornerRadius: 24).frame(width: reticle, height: reticle).blendMode(.destinationOut))
                    .compositingGroup()
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    private var torchPill: some View {
        Button { camera.toggleTorch() } label: {
            Label(camera.torchOn ? "Torch On" : "Torch", systemImage: camera.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                .font(Theme.Font.callout.weight(.semibold))
                .foregroundStyle(camera.torchOn ? Theme.Palette.canvas : .white)
                .padding(.horizontal, Theme.Space.s)
                .frame(minHeight: Theme.Size.minTouch)
                .background(camera.torchOn ? AnyShapeStyle(Color.white) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var manualLink: some View {
        Button { dismiss(); enterManually() } label: {
            Text("Enter code manually").font(Theme.Font.callout.weight(.semibold)).underline()
                .foregroundStyle(.white).frame(minHeight: Theme.Size.minTouch)
        }
        .buttonStyle(.plain)
    }

    private var unavailable: some View {
        VStack(spacing: Theme.Space.s) {
            Image(systemName: "camera.fill").font(.system(size: 40)).foregroundStyle(Theme.Palette.text3)
            Text("Camera access is off").font(Theme.Font.title).foregroundStyle(Theme.Palette.text)
            Text("Booth Buddy uses the camera only to scan the pairing QR code on Booth Brain.")
                .font(Theme.Font.callout).foregroundStyle(Theme.Palette.text2).multilineTextAlignment(.center)
            PrimaryPillButton("Open Settings", systemImage: "gear", fullWidth: true) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            manualLink
        }
        .padding(Theme.Space.l)
    }

    private func handle(_ text: String) {
        guard !matched else { return }
        if let link = PairingLink(string: text) {
            matched = true
            camera.pause()
            Haptics.light()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                dismiss()
                model.connectPaired(link)
            }
        } else {
            Log("QRScanner").debug("code ignored reason=not_a_lan_pairing_link length=\(text.count)")
            showToast("Not a Booth Buddy code")
        }
    }

    private func showToast(_ text: String) {
        toastToken += 1
        let t = toastToken
        withAnimation { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if toastToken == t { withAnimation { toast = nil } }
        }
    }
}

/// Four accent corners of the 250 pt reticle.
private struct ReticleCorners: View {
    let color: Color
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, l: CGFloat = 36
            Path { p in
                p.move(to: CGPoint(x: 0, y: l)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: l, y: 0))
                p.move(to: CGPoint(x: w - l, y: 0)); p.addLine(to: CGPoint(x: w, y: 0)); p.addLine(to: CGPoint(x: w, y: l))
                p.move(to: CGPoint(x: w, y: h - l)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w - l, y: h))
                p.move(to: CGPoint(x: l, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: 0, y: h - l))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// Camera session + QR metadata output. State changes arrive on main.
@Observable
final class QRCamera: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    enum State { case starting, running, unavailable }
    var state: State = .starting
    var hasTorch = false
    var torchOn = false
    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored var onCode: ((String) -> Void)?
    @ObservationIgnored private var device: AVCaptureDevice?
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var paused = false
    @ObservationIgnored private let q = DispatchQueue(label: "booth.qr.camera")
    @ObservationIgnored private let log = Log("QRScanner")

    func start() {
        #if targetEnvironment(simulator)
        log.info("camera unavailable reason=simulator")
        state = .unavailable
        #else
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { self.configureAndRun() } else {
                        self.log.info("camera unavailable reason=denied")
                        self.state = .unavailable
                    }
                }
            }
        default:
            log.info("camera unavailable reason=not_authorized")
            state = .unavailable
        }
        #endif
    }

    func stop() {
        setTorch(false)
        q.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func pause() { paused = true }

    func toggleTorch() { setTorch(!torchOn) }

    private func setTorch(_ on: Bool) {
        guard let d = device, d.hasTorch else { return }
        do {
            try d.lockForConfiguration()
            d.torchMode = on ? .on : .off
            d.unlockForConfiguration()
            torchOn = on
        } catch {
            log.warn("torch change failed on=\(on) error=\(errorCode(error))")
        }
    }

    private func configureAndRun() {
        guard !configured else { q.async { self.session.startRunning() }; return }
        guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            log.warn("camera unavailable reason=no_device")
            state = .unavailable
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: d)
            session.beginConfiguration()
            guard session.canAddInput(input) else { throw CocoaError(.featureUnsupported) }
            session.addInput(input)
            let out = AVCaptureMetadataOutput()
            guard session.canAddOutput(out) else { throw CocoaError(.featureUnsupported) }
            session.addOutput(out)
            out.setMetadataObjectsDelegate(self, queue: .main)
            out.metadataObjectTypes = out.availableMetadataObjectTypes.contains(.qr) ? [.qr] : []
            session.commitConfiguration()
        } catch {
            session.commitConfiguration()
            log.warn("camera configure failed error=\(errorCode(error))")
            state = .unavailable
            return
        }
        device = d
        hasTorch = d.hasTorch
        configured = true
        state = .running
        q.async { self.session.startRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !paused, let code = objects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first?.stringValue else { return }
        onCode?(code)
    }
}

private struct QRPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspectFill
        return v
    }
    func updateUIView(_ v: PreviewView, context: Context) {}
}
#endif
