import AVFoundation
import Combine
import Foundation
import PadRDPCore
import RDPKit

/// Session policy and protocol transitions run in RDPLiveSession delivery order.
/// Only owned, encoded pictures cross back from the capture queue. Object identity
/// fences late events from a previous DVC, stream, lens or foreground interval.
@MainActor
final class SessionCamera: ObservableObject {
    enum Status: Equatable {
        case disabled, waiting, unsupported, authorizing, denied, paused, off, ready, starting, streaming, failed

        var title: String {
            switch self {
            case .disabled: "摄像头未启用"
            case .waiting: "等待 Windows 摄像头通道"
            case .unsupported: "摄像头协议不兼容"
            case .authorizing: "等待相机授权"
            case .denied: "相机被拒 · 打开设置"
            case .paused: "摄像头已暂停"
            case .off: "摄像头已关闭 · 点按开启"
            case .ready: "摄像头就绪 · 点按关闭"
            case .starting: "摄像头启动中 · 点按关闭"
            case .streaming: "视频中 · 点按关闭"
            case .failed: "相机被占用或异常 · 点按重试"
            }
        }
    }

    @Published private(set) var status = Status.disabled
    @Published private(set) var front = true
    var capturing: Bool { status == .starting || status == .streaming }
    private var enabled = false
    private var foreground = false
    private var off = false
    private var failed = false
    private var permission: Task<Void, Never>?
    private var enumeration: RDPDynamicChannelSession?
    private var enumerator = CameraEnumerator()
    private var channel: RDPDynamicChannelSession?
    private var device: CameraDeviceChannel?
    private var capture: CameraCapture?
    private var pictureRequested = false
    private var watchdog: Task<Void, Never>?
    private var lastProgress = ContinuousClock.now

    func begin() {
        enabled = true
        status = .waiting
    }

    func end() {
        enabled = false
        permission?.cancel()
        permission = nil
        resetEnumeration()
        foreground = false
        off = false
        failed = false
        front = true
        status = .disabled
    }

    func setForeground(_ active: Bool) {
        guard enabled, foreground != active else { return }
        foreground = active
        reconcile()
    }

    func toggle() {
        guard enabled, foreground else { return }
        if failed { failed = false } else { off.toggle() }
        reconcile()
    }

    func flip() {
        guard enabled, foreground else { return }
        front.toggle()
        failed = false
        let wasCapturing = capture != nil
        stopCapture()
        reconcile()
        if wasCapturing, let format = device?.stream { startCapture(format) }
    }

    func opened(_ session: RDPDynamicChannelSession) {
        guard enabled, !session.isEnded else { return }
        switch session.channelName {
        case CameraEnumerator.channelName:
            resetEnumeration()
            enumeration = session
            if !session.send(CameraEnumerator.selectVersion) { closed(session) }
        case CameraEnumerator.deviceChannelName:
            guard let device = enumerator.makeDevice(), enumeration?.isEnded == false else {
                session.close()
                return
            }
            resetDevice()
            channel = session
            self.device = device
        default: return
        }
        reconcile()
    }

    func received(_ data: Data, on session: RDPDynamicChannelSession) {
        guard enabled, !session.isEnded else { return }
        if session === enumeration {
            enumerator.receive(data)
            reconcile()
            return
        }
        guard session === channel, enumeration?.isEnded == false, var device else { return }
        let previous = device.stream
        let replies = device.receive(data)
        self.device = device
        if previous != device.stream { stopCapture() }
        guard send(replies) else { return }
        if device.isStarting, capture == nil, let format = device.stream {
            startCapture(format)
        } else if device.stream == nil {
            status = .ready
        } else {
            requestNext()
        }
    }

    func closed(_ session: RDPDynamicChannelSession) {
        if session === enumeration { resetEnumeration() }
        else if session === channel { resetDevice() }
        else { return }
        reconcile()
    }

    private func reconcile() {
        guard enabled else { return }
        if enumeration?.isEnded == true { resetEnumeration() }
        if off { withdraw(.off); return }
        if !foreground { withdraw(.paused); return }
        if failed { withdraw(.failed); return }
        guard enumerator.version != nil else {
            status = enumerator.unsupported ? .unsupported : .waiting
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            status = .authorizing
            if permission == nil {
                permission = Task { @MainActor [weak self] in
                    guard !Task.isCancelled else { return }
                    guard self?.foreground == true, self?.off == false, self?.enumeration?.isEnded == false else {
                        self?.permission = nil
                        return
                    }
                    _ = await AVCaptureDevice.requestAccess(for: .video)
                    guard !Task.isCancelled, let self else { return }
                    self.permission = nil
                    self.reconcile()
                }
            }
            return
        case .authorized: break
        default: withdraw(.denied); return
        }
        if let add = enumerator.setAvailable(true), enumeration?.send(add) != true {
            resetEnumeration()
            status = .waiting
            return
        }
        if capture == nil { status = .ready }
    }

    /// Hot-unplug rather than freeze the last frame or keep the LED on. On
    /// return, Windows may require the remote app to reopen the device.
    private func withdraw(_ next: Status) {
        if let replies = device?.stop() { _ = send(replies) }
        if let remove = enumerator.setAvailable(false) { enumeration?.send(remove) }
        resetDevice()
        status = next
    }

    private func startCapture(_ format: CameraDeviceChannel.Format) {
        guard foreground, !off, !failed, enumerator.announced, let channel,
              !channel.isEnded, let enumeration, !enumeration.isEnded else { return }
        let run = CameraCapture(writable: { channel.isWritable && !enumeration.isEnded }) { [weak self] run, event in
            self?.handle(event, from: run)
        }
        capture = run
        status = .starting
        lastProgress = .now
        run.start(front: front, format: format)
        // Windows can keep a stream open without asking for any pictures.
        // Release idle hardware; the next pull starts a new encoder with an IDR.
        watchdog = Task { @MainActor [weak self, weak run] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let run, self.capture === run else { return }
                guard self.lastProgress.duration(to: .now) >= .seconds(4) else { continue }
                if self.device?.pendingSamples == 0 && self.status == .streaming {
                    self.stopCapture()
                    self.status = .ready
                } else {
                    self.handle(.failed, from: run)
                }
                return
            }
        }
    }

    private func handle(_ event: CameraCapture.Event, from run: CameraCapture) {
        guard run === capture, foreground, !off, let channel, !channel.isEnded,
              enumeration?.isEnded == false, device != nil else { return }
        lastProgress = .now
        switch event {
        case .started:
            let replies = device?.captureStarted(true) ?? []
            guard send(replies) else { return }
            status = .streaming
        case let .picture(bytes):
            pictureRequested = false
            guard let packet = device?.sample(bytes), send([packet]) else { return }
        case .failed:
            failed = true
            withdraw(.failed)
            return
        }
        requestNext()
    }

    private func requestNext() {
        guard let device, let format = device.stream, device.pendingSamples > 0, !pictureRequested else { return }
        if capture == nil { startCapture(format); return }
        guard status == .streaming else { return }
        pictureRequested = true
        lastProgress = .now
        capture?.requestPicture()
    }

    private func send(_ replies: [Data]) -> Bool {
        guard let channel else { return false }
        for reply in replies {
            guard channel.send(reply) else {
                resetDevice()
                status = .ready
                return false
            }
        }
        return true
    }

    private func stopCapture() {
        capture?.stop()
        capture = nil
        pictureRequested = false
        watchdog?.cancel()
        watchdog = nil
    }

    private func resetDevice() {
        stopCapture()
        channel?.close()
        channel = nil
        device = nil
    }

    private func resetEnumeration() {
        resetDevice()
        enumeration?.close()
        enumeration = nil
        enumerator = CameraEnumerator()
    }
}
