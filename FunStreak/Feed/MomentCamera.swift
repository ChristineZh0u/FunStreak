import AVFoundation
import SwiftUI
import UIKit

/// How a moment is taken (docs/DUAL_CAMERA_POST_PLAN.md 4). Dual: back and front at once (multi-cam), or back then a selfie
/// after a 3-second countdown on phones without multi-cam. Front or Back: one camera. Photo: from the library.
enum CaptureMode: String, CaseIterable, Identifiable {
    case dual, front, back, photo
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dual: tr("Dual")
        case .front: tr("Front")
        case .back: tr("Back")
        case .photo: tr("Photo")
        }
    }
    var symbol: String {
        switch self {
        case .dual: "rectangle.split.2x1"
        case .front: "person"
        case .back: "photo"
        case .photo: "photo.on.rectangle"
        }
    }
}

/// The two pictures of one moment: the main (back) photo and, for Dual, the selfie (already mirrored like the preview).
struct MomentShot {
    var main: UIImage
    var selfie: UIImage?
}

/// The camera behind Share a Moment. No filters, no effects, photos only (no microphone). The session runs only while the
/// camera screen is open; calls, Control Center or another app using the camera pause it.
final class MomentCamera: NSObject, ObservableObject {
    enum Phase: Equatable { case starting, ready, countdown(Int), capturing, paused, denied, unavailable }

    @Published var phase: Phase = .starting
    /// Dual with both cameras at once (false: Dual takes two quick steps).
    @Published private(set) var multiCam = false
    /// Single session: the front camera is the live one (Front mode, or step 2 of the Dual fallback).
    @Published private(set) var frontLive = false

    let mode: CaptureMode
    let backLayer = AVCaptureVideoPreviewLayer()
    let frontLayer = AVCaptureVideoPreviewLayer()
    private var session: AVCaptureSession?
    private var backOutput: AVCapturePhotoOutput?
    private var frontOutput: AVCapturePhotoOutput?
    private var singleInput: AVCaptureDeviceInput?
    private var singleOutput: AVCapturePhotoOutput?
    private let queue = DispatchQueue(label: "funstreak.moment-camera")
    private var observers: [NSObjectProtocol] = []
    private var grabs: [PhotoGrab] = []
    /// Cancel came first (maybe while iOS was still asking for access): never start the session after that.
    private var stopped = false
    /// A take is running: the shutter stays off whatever the phase says (a late "interruption ended" must not enable it).
    @Published private(set) var busy = false

    init(mode: CaptureMode) {
        self.mode = mode
        super.init()
        backLayer.videoGravity = .resizeAspectFill
        frontLayer.videoGravity = .resizeAspectFill
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        let s = session
        queue.async { s?.stopRunning() }
    }

    static var hasCamera: Bool { AVCaptureDevice.default(for: .video) != nil }
    static var accessDenied: Bool { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)) }

    /// Asks for camera access when needed, then builds and starts the session.
    @MainActor
    func start() async {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { phase = .denied; return }
        guard Self.hasCamera else { phase = .unavailable; return }
        if mode == .dual, AVCaptureMultiCamSession.isMultiCamSupported, buildMultiCam() {
            multiCam = true
        } else if !buildSingle(front: mode == .front) {
            phase = .unavailable; return
        }
        guard !stopped else { return }
        watchInterruptions()
        let s = session
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in queue.async { s?.startRunning(); c.resume() } }
        if stopped { queue.async { s?.stopRunning() }; return }
        if phase == .starting { phase = .ready }                    // not over a "paused" that came in meanwhile
    }

    func stop() {
        stopped = true
        let s = session
        queue.async { s?.stopRunning() }
    }

    // MARK: Building

    private static func device(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    /// Both cameras at once: inputs, outputs and preview layers wired by hand. Falls back (returns false) when the phone
    /// cannot carry both (hardware cost above 1) or a part does not fit.
    @MainActor
    private func buildMultiCam() -> Bool {
        let s = AVCaptureMultiCamSession()
        guard let back = Self.device(.back), let front = Self.device(.front),
              let backIn = try? AVCaptureDeviceInput(device: back), let frontIn = try? AVCaptureDeviceInput(device: front) else { return false }
        s.beginConfiguration()
        var committed = false
        defer { if !committed { s.commitConfiguration() } }
        for d in [back, front] { Self.pickMultiCamFormat(d) }
        guard s.canAddInput(backIn), s.canAddInput(frontIn) else { return false }
        s.addInputWithNoConnections(backIn); s.addInputWithNoConnections(frontIn)
        let bo = AVCapturePhotoOutput(), fo = AVCapturePhotoOutput()
        guard s.canAddOutput(bo), s.canAddOutput(fo) else { return false }
        s.addOutputWithNoConnections(bo); s.addOutputWithNoConnections(fo)
        guard let bPort = backIn.ports(for: .video, sourceDeviceType: back.deviceType, sourceDevicePosition: .back).first,
              let fPort = frontIn.ports(for: .video, sourceDeviceType: front.deviceType, sourceDevicePosition: .front).first else { return false }
        let bConn = AVCaptureConnection(inputPorts: [bPort], output: bo), fConn = AVCaptureConnection(inputPorts: [fPort], output: fo)
        guard s.canAddConnection(bConn), s.canAddConnection(fConn) else { return false }
        s.addConnection(bConn); s.addConnection(fConn)
        backLayer.setSessionWithNoConnection(s); frontLayer.setSessionWithNoConnection(s)
        let bPrev = AVCaptureConnection(inputPort: bPort, videoPreviewLayer: backLayer)
        let fPrev = AVCaptureConnection(inputPort: fPort, videoPreviewLayer: frontLayer)
        guard s.canAddConnection(bPrev), s.canAddConnection(fPrev) else { return false }
        s.addConnection(bPrev); s.addConnection(fPrev)
        for c in [bConn, fConn, bPrev, fPrev] { Self.portrait(c) }
        for c in [bConn, fConn] { Self.unmirrored(c) }
        s.commitConfiguration(); committed = true
        // Read once the setup is committed: above 1 the phone cannot run both cameras (the two-step Dual is used instead).
        guard s.hardwareCost <= 1 else { backLayer.session = nil; frontLayer.session = nil; return false }
        session = s; backOutput = bo; frontOutput = fo
        return true
    }

    /// The largest multi-cam format up to 1920 px wide (our photos end at 1600 px anyway).
    private static func pickMultiCamFormat(_ d: AVCaptureDevice) {
        let formats = d.formats.filter { $0.isMultiCamSupported && CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <= 1920 }
        guard let best = formats.max(by: { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width
                                           < CMVideoFormatDescriptionGetDimensions($1.formatDescription).width }) else { return }
        if (try? d.lockForConfiguration()) != nil { d.activeFormat = best; d.unlockForConfiguration() }
    }

    @MainActor
    private func buildSingle(front: Bool) -> Bool {
        let s = AVCaptureSession()
        s.sessionPreset = .photo
        guard let d = Self.device(front ? .front : .back), let input = try? AVCaptureDeviceInput(device: d), s.canAddInput(input) else { return false }
        let out = AVCapturePhotoOutput()
        s.beginConfiguration()
        s.addInput(input)
        guard s.canAddOutput(out) else { s.commitConfiguration(); return false }
        s.addOutput(out)
        s.commitConfiguration()
        if let c = out.connection(with: .video) { Self.portrait(c); Self.unmirrored(c) }
        backLayer.session = s
        if let c = backLayer.connection { Self.portrait(c) }
        session = s; singleInput = input; singleOutput = out; frontLive = front
        return true
    }

    /// The Dual fallback: the one camera goes to the front for the selfie, and back for the next take.
    @MainActor
    private func switchCamera(front: Bool) -> Bool {
        if frontLive == front { return true }
        guard let s = session, let old = singleInput, let d = Self.device(front ? .front : .back),
              let input = try? AVCaptureDeviceInput(device: d) else { return false }
        s.beginConfiguration()
        s.removeInput(old)
        guard s.canAddInput(input) else { s.addInput(old); s.commitConfiguration(); return false }
        s.addInput(input)
        s.commitConfiguration()
        if let c = singleOutput?.connection(with: .video) { Self.portrait(c); Self.unmirrored(c) }
        if let c = backLayer.connection { Self.portrait(c) }
        singleInput = input; frontLive = front
        return true
    }

    private static func portrait(_ c: AVCaptureConnection) {
        if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
    }

    /// Photo connections are never mirrored by iOS, so `DualPhotoCompositor.mirrored` is the one and only flip.
    private static func unmirrored(_ c: AVCaptureConnection) {
        guard c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = false
    }

    // MARK: Taking the moment

    /// Takes the moment for the mode. Front-camera pictures come back mirrored, as the preview showed them.
    @MainActor
    func take() async -> MomentShot? {
        busy = true
        phase = .capturing
        defer { busy = false; if phase == .capturing { phase = .ready } }
        if multiCam, let bo = backOutput, let fo = frontOutput {
            async let back = grab(bo)
            async let front = grab(fo)
            guard let b = await back else { return nil }
            return MomentShot(main: b, selfie: (await front).map(DualPhotoCompositor.mirrored))
        }
        if mode == .dual, !switchCamera(front: false) { return nil }    // every Dual take starts from the back camera
        guard let out = singleOutput, let first = await grab(out) else { return nil }
        if mode == .front { return MomentShot(main: DualPhotoCompositor.mirrored(first), selfie: nil) }
        guard mode == .dual else { return MomentShot(main: first, selfie: nil) }
        // Two quick steps: the back photo is taken; now the selfie, after a short countdown.
        guard switchCamera(front: true) else { return MomentShot(main: first, selfie: nil) }
        for n in stride(from: 3, through: 1, by: -1) {
            phase = .countdown(n)
            UIAccessibility.post(notification: .announcement, argument: "\(n)")
            try? await Task.sleep(for: .seconds(1))
            if phase == .paused { return nil }
        }
        phase = .capturing
        let selfie = await grab(out)
        return MomentShot(main: first, selfie: selfie.map(DualPhotoCompositor.mirrored))
    }

    @MainActor
    private func grab(_ output: AVCapturePhotoOutput) async -> UIImage? {
        // A photo from a connection that is not live raises an exception iOS does not let us catch: check first.
        guard output.connection(with: .video)?.isActive == true, phase != .paused else { return nil }
        return await withCheckedContinuation { (c: CheckedContinuation<UIImage?, Never>) in
            let g = PhotoGrab { [weak self] image, grab in
                self?.grabs.removeAll { $0 === grab }
                c.resume(returning: image)
            }
            grabs.append(g)
            output.capturePhoto(with: AVCapturePhotoSettings(), delegate: g)
        }
    }

    // MARK: Interruptions

    private func watchInterruptions() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
            self?.phase = .paused
        })
        observers.append(nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
            if self?.phase == .paused { self?.phase = .ready }
        })
        observers.append(nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in
            self?.phase = .unavailable                                  // "Choose a photo instead"; Cancel and try again later
        })
    }
}

/// One photo capture. Kept alive by the camera until the picture arrives.
private final class PhotoGrab: NSObject, AVCapturePhotoCaptureDelegate {
    let done: (UIImage?, PhotoGrab) -> Void
    init(done: @escaping (UIImage?, PhotoGrab) -> Void) { self.done = done }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = photo.fileDataRepresentation().flatMap(UIImage.init(data:))
        DispatchQueue.main.async { self.done(error == nil ? image : nil, self) }
    }
}

/// A preview layer in SwiftUI.
private struct PreviewLayerView: UIViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer
    func makeUIView(context: Context) -> LayerHost { LayerHost(layer) }
    func updateUIView(_ view: LayerHost, context: Context) { view.setNeedsLayout() }

    final class LayerHost: UIView {
        let preview: AVCaptureVideoPreviewLayer
        init(_ l: AVCaptureVideoPreviewLayer) { preview = l; super.init(frame: .zero); layer.addSublayer(l) }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() { super.layoutSubviews(); preview.frame = bounds }
    }
}

/// The camera screen: one 3:4 frame (what is framed is what is posted), the selfie live top-left in Dual, a shutter,
/// "Camera paused" during a call, and a plain way out when access is off.
struct MomentCameraView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var camera: MomentCamera
    let onDone: (MomentShot?) -> Void

    init(mode: CaptureMode, onDone: @escaping (MomentShot?) -> Void) {
        _camera = StateObject(wrappedValue: MomentCamera(mode: mode))
        self.onDone = onDone
    }

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            HStack {
                Button(tr("Cancel")) { camera.stop(); onDone(nil) }.foregroundStyle(.white).frame(minHeight: 44)
                Spacer()
                Label(camera.mode.title, systemImage: camera.mode.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                Color.clear.frame(width: 60, height: 44)
            }
            .padding(.horizontal)
            ZStack(alignment: .topLeading) {
                PreviewLayerView(layer: camera.backLayer)
                if camera.multiCam {
                    GeometryReader { g in
                        PreviewLayerView(layer: camera.frontLayer)
                            .frame(width: g.size.width * DualPhotoCompositor.insetWidthShare,
                                   height: g.size.width * DualPhotoCompositor.insetWidthShare * 4 / 3)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color("Cream"), lineWidth: 3))
                            .padding(g.size.width * DualPhotoCompositor.marginShare)
                    }
                    .accessibilityHidden(true)
                }
                overlay
            }
            .aspectRatio(3 / 4, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .padding(.horizontal)
            Text(verbatim: hint).font(.footnote).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center).padding(.horizontal)
            Button {
                Task { if let shot = await camera.take() { camera.stop(); onDone(shot) } }
            } label: {
                Circle().stroke(.white, lineWidth: 5).frame(width: 78, height: 78)
                    .overlay(Circle().fill(.white).padding(8))
            }
            .disabled(camera.phase != .ready || camera.busy)
            .opacity(camera.phase == .ready && !camera.busy ? 1 : 0.4)
            .accessibilityLabel(Text(tr("Take photo")))
            .accessibilityIdentifier("moment-shutter")
            Spacer(minLength: 0)
        }
        .padding(.top)
        .background(Color.black.ignoresSafeArea())
        .task { await camera.start() }
        .onDisappear { camera.stop() }
    }

    private var hint: String {
        if case .countdown = camera.phase { return tr("Now a selfie. Look at the screen.") }
        if camera.mode == .dual && !camera.multiCam { return tr("Dual on this iPhone: the back photo first, then a selfie.") }
        return tr("No filters. Retake as often as you like.")
    }

    @ViewBuilder private var overlay: some View {
        switch camera.phase {
        case .countdown(let n):
            Text(verbatim: "\(n)").font(.system(size: 96, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(reduceMotion ? .opacity : .scale)
                .accessibilityIdentifier("moment-countdown")
        case .paused:
            message(tr("Camera paused"), tr("It goes on when the call or the other app is done."))
        case .denied:
            VStack(spacing: Theme.Space.m) {
                message(tr("Camera is off for Fun Streak"), tr("Turn it on in Settings, or choose a photo instead."))
                Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                    .buttonStyle(.campfirePrimary).fixedSize()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            message(tr("No camera"), tr("This iPhone's camera can't be used right now. Choose a photo instead."))
        case .starting, .ready, .capturing:
            EmptyView()
        }
    }

    private func message(_ title: String, _ text: String) -> some View {
        VStack(spacing: Theme.Space.s) {
            Text(verbatim: title).font(.headline).foregroundStyle(.white)
            Text(verbatim: text).font(.subheadline).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.55))
        .accessibilityElement(children: .combine)
    }
}
