import AVFoundation
import Foundation
import os
import PadRDPCore

/// One run of one lens. All AV objects, the encoder and demand flag are
/// confined to the same serial queue (including delegate callbacks). Sharing
/// the queue orders stopRunning before a new run, even across RDP reconnects.
final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Event: Sendable { case started, picture(Data), failed }
    private static let queue = DispatchQueue(label: "PadRDP.camera", qos: .userInitiated)
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private let angle = OSAllocatedUnfairLock(initialState: CGFloat.zero)
    private let writable: @Sendable () -> Bool
    private let deliver: @MainActor @Sendable (CameraCapture, Event) -> Void
    private var session: AVCaptureSession?
    private var output: AVCaptureVideoDataOutput?
    private var encoder: CameraEncoder?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var requested = false
    private var minimumInterval: CMTime = .zero
    private var lastTime: CMTime = .invalid

    init(writable: @escaping @Sendable () -> Bool,
         deliver: @escaping @MainActor @Sendable (CameraCapture, Event) -> Void) {
        self.writable = writable
        self.deliver = deliver
    }

    func start(front: Bool, format: CameraDeviceChannel.Format) {
        Self.queue.async { [self] in
            guard !isCancelled else { return }
            let ready = configure(front: front, format: format)
            if !ready { tearDown() }
            emit(ready ? .started : .failed)
        }
    }

    func requestPicture() {
        Self.queue.async { [self] in requested = true }
    }

    func stop() {
        cancelled.withLock { $0 = true }
        Self.queue.async { [self] in tearDown() }
    }

    private var isCancelled: Bool { cancelled.withLock { $0 } }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.deliver(self, event)
        }
    }

    private func configure(front: Bool, format: CameraDeviceChannel.Format) -> Bool {
        dispatchPrecondition(condition: .onQueue(Self.queue))
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return false }
        // Some iPads expose the front lens as an ultra-wide or TrueDepth device.
        // Never fall back to a camera on the opposite side.
        let types: [AVCaptureDevice.DeviceType] = front
            ? [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTrueDepthCamera]
            : [.builtInWideAngleCamera, .builtInUltraWideCamera]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video,
                                                         position: front ? .front : .back)
        guard let device = discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        let session = AVCaptureSession()
        self.session = session
        session.automaticallyConfiguresApplicationAudioSession = false
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        let preset: AVCaptureSession.Preset = format.width == 1280 ? .hd1280x720 : .vga640x480
        if session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
        } else if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720 // Core Image fits the requested format.
        } else {
            return false
        }
        let output = AVCaptureVideoDataOutput()
        self.output = output
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        let nv12 = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        if output.availableVideoPixelFormatTypes.contains(nv12) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: nv12]
        }
        guard let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(0),
              let encoder = CameraEncoder(format: format) else { return false }
        self.encoder = encoder
        // Session presets can run faster than the advertised rate. Allow 1 ms
        // of timestamp jitter to avoid halving the rate on a nominal 30 Hz lens.
        minimumInterval = CMTime(seconds: 1 / Double(format.fps) - 0.001, preferredTimescale: 60_000)
        connection.videoRotationAngle = 0 // Rotate just the requested frames during aspect fitting.
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotation = coordinator
        observation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) {
            [angle] _, change in
            if let degrees = change.newValue { angle.withLock { $0 = degrees } }
        }
        output.setSampleBufferDelegate(self, queue: Self.queue)
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            let token = NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) {
                [weak self] _ in self?.emit(.failed)
            }
            observers.append(token)
        }
        guard !isCancelled else { return false }
        session.startRunning()
        return session.isRunning && !session.isInterrupted && !isCancelled
    }

    private func tearDown() {
        dispatchPrecondition(condition: .onQueue(Self.queue))
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        observation?.invalidate()
        observation = nil
        rotation = nil
        output?.setSampleBufferDelegate(nil, queue: nil)
        session?.stopRunning()
        output = nil
        session = nil
        encoder = nil
        requested = false
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        dispatchPrecondition(condition: .onQueue(Self.queue))
        // Keep the request, not a stale video buffer, while the network is busy.
        guard requested, !isCancelled, writable(), output === self.output, let encoder,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard time.isNumeric, !lastTime.isValid || CMTimeSubtract(time, lastTime) >= minimumInterval else { return }
        lastTime = time
        requested = false
        let bytes = encoder.encode(buffer, angle: angle.withLock { $0 }, time: time)
        emit(bytes.map(Event.picture) ?? .failed)
    }
}
