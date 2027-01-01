import AVFoundation
import Combine
import Foundation
import os
import PadRDPCore
import RDPKit

/// Session policy and protocol transitions run in RDPLiveSession delivery order.
/// Only owned, encoded pictures cross back from the capture queue. Object identity
/// fences late events from a previous DVC, stream, lens or foreground interval.
@MainActor
final class SessionCamera: ObservableObject {
    enum Status: Equatable {
        case disabled, waiting, unsupported, authorizing, denied, paused, off, ready, starting, awaitingFrame, streaming, failed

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
            case .awaitingFrame: "相机已启动 · 等待首帧"
            case .streaming: "视频帧已发送 · 点按关闭"
            case .failed: "相机被占用或异常 · 点按重试"
            }
        }
    }

    @Published private(set) var status = Status.disabled
    @Published private(set) var front = true
    var capturing: Bool { capture != nil }
    private let logger = Logger(subsystem: "PadRDP", category: "Camera")
    private var codec = CameraCodec.mjpeg
    private var sentPictures = 0
    private var enabled = false
    private var foreground = false
    private var off = false
    private var failed = false
    private var permission: Task<Void, Never>?
    private var enumeration: RDPDynamicChannelSession?
    private var enumerator = CameraEnumerator()
    // The device name identifies a listener, not a singleton connection.
    private var channels: [UInt32: RDPDynamicChannelSession] = [:]
    private var device: CameraDeviceChannel?
    private var capture: CameraCapture?
    private var pictureRequested = false
    private var watchdog: Task<Void, Never>?
    private var lastProgress = ContinuousClock.now

    func begin(codec: CameraCodec = .mjpeg) {
        self.codec = codec
        enabled = true
        status = .waiting
    }

    func end(preserveControls: Bool = false) {
        enabled = false
        permission?.cancel()
        permission = nil
        resetEnumeration()
        foreground = false
        if !preserveControls {
            off = false
            front = true
        }
        failed = false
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
        // Selecting the next lens while idle or switched off is purely local.
        guard capture != nil || failed else { return }
        failed = false
        stopCapture()
        reconcile()
        requestNext()
    }

    func opened(_ session: RDPDynamicChannelSession) {
        guard enabled, !session.isEnded else { return }
        switch session.channelName {
        case CameraEnumerator.channelName:
            resetEnumeration()
            enumeration = session
            if !session.send(CameraEnumerator.selectVersion) { closed(session) }
        case CameraEnumerator.deviceChannelName:
            guard device != nil, enumeration?.isEnded == false else {
                session.close()
                return
            }
            channels[session.channelID] = session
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
        guard channels[session.channelID] === session, enumeration?.isEnded == false, var device else { return }
        let previous = device.stream
        let replies = device.receive(data, on: session.channelID)
        self.device = device
        // STOP can also drain pending samples on other DVCs before its own reply.
        if let response = replies.last, response.channelID == session.channelID,
           let id = response.data.dropFirst().first, id == 2 || id == 19 {
            let request = data.dropFirst().first ?? 0
            let code = response.data.suffix(4).first ?? 0
            logger.error("Request \(request) on DVC \(session.channelID) returned error \(code)")
        }
        if previous != device.stream { stopCapture() }
        send(replies)
        guard foreground, !failed, !off else { return }
        if device.stream == nil {
            status = .ready
        } else {
            requestNext()
        }
    }

    func closed(_ session: RDPDynamicChannelSession) {
        if session === enumeration {
            resetEnumeration()
        } else {
            guard channels[session.channelID] === session else { return }
            channels[session.channelID] = nil
            let droppedPicture = pictureRequested && device?.nextSampleChannel == session.channelID
            let replies = device?.closed(session.channelID) ?? []
            send(replies)
            if device?.stream == nil || droppedPicture { stopCapture() }
        }
        reconcile()
        requestNext()
    }

    private func reconcile() {
        guard enabled else { return }
        if enumeration?.isEnded == true { resetEnumeration() }
        if off { withdraw(.off); return }
        if !foreground || failed {
            // Resigning focus (including system overlays) is not a PnP removal.
            // Stop the lens immediately and keep answering discovery on every DVC.
            stopCapture()
            let replies = device?.setCaptureAllowed(false) ?? []
            send(replies)
            status = failed ? .failed : .paused
            return
        }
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
        if let add = enumerator.setAvailable(true) {
            guard enumeration?.send(add) == true else {
                resetEnumeration()
                status = .waiting
                return
            }
            device = enumerator.makeDevice(codec: codec)
            logger.notice("Announced camera v\(self.enumerator.version ?? 0), format \(self.codec.rawValue)")
        }
        _ = device?.setCaptureAllowed(true)
        if capture == nil { status = .ready }
    }

    /// Only explicit opt-out or revoked authorization withdraws the device.
    private func withdraw(_ next: Status) {
        if let replies = device?.stopReplies() { send(replies) }
        if let remove = enumerator.setAvailable(false) { enumeration?.send(remove) }
        resetDevice()
        status = next
    }

    private func startCapture(_ format: CameraDeviceChannel.Format) {
        guard foreground, !off, !failed, enumerator.announced, !channels.isEmpty,
              let enumeration, !enumeration.isEnded else { return }
        // isWritable reports backpressure on the shared transport. A probe DVC
        // may close long before the first SampleRequest on another channel.
        let run = CameraCapture(writable: { enumeration.isWritable }) { [weak self] run, event in
            self?.handle(event, from: run)
        }
        capture = run
        sentPictures = 0
        logger.notice("Starting capture \(format.width)x\(format.height), format \(format.codec.rawValue), front \(self.front)")
        status = .starting
        lastProgress = .now
        run.start(front: front, format: format)
        // Windows can keep a stream open without asking for any pictures.
        // Release idle hardware. The next pull starts a fresh encoder.
        watchdog = Task { @MainActor [weak self, weak run] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let run, self.capture === run else { return }
                guard self.lastProgress.duration(to: .now) >= .seconds(4) else { continue }
                if self.device?.pendingSamples == 0 && self.status != .starting {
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
        guard run === capture, foreground, !off, !channels.isEmpty,
              enumeration?.isEnded == false, device != nil else { return }
        lastProgress = .now
        switch event {
        case .started:
            let replies = device?.startReplies(true) ?? []
            send(replies)
            status = .awaitingFrame
        case let .picture(bytes):
            pictureRequested = false
            guard let packet = device?.sampleReply(bytes) else { return }
            if channels[packet.channelID]?.send(packet.data) == true {
                sentPictures += 1
                // Distinguish a single startup burst (six pulls on Windows 11) from continued delivery.
                if sentPictures == 1 || sentPictures == 7 {
                    logger.notice("Queued picture \(self.sentPictures) on DVC \(packet.channelID), bytes \(bytes.count)")
                }
                if status != .streaming { status = .streaming }
            } else {
                logger.error("Sample send rejected on DVC \(packet.channelID)")
                // A dropped reference picture requires a fresh encoder/IDR on the next pull.
                stopCapture()
                status = .ready
            }
        case .failed:
            logger.error("Capture failed, pending \(self.device?.pendingSamples ?? 0)")
            failed = true
            reconcile()
            return
        }
        requestNext()
    }

    private func requestNext() {
        guard let device, let format = device.stream, device.needsCapture, !pictureRequested else { return }
        if capture == nil { startCapture(format); return }
        guard device.pendingSamples > 0, status == .awaitingFrame || status == .streaming else { return }
        pictureRequested = true
        lastProgress = .now
        capture?.requestPicture()
    }

    private func send(_ replies: [CameraDeviceChannel.Reply]) {
        for reply in replies {
            // A peer close can race delivery. Its ordered close callback will
            // release only that DVC; keep draining replies for other callers.
            channels[reply.channelID]?.send(reply.data)
        }
    }

    private func stopCapture() {
        if capture != nil {
            logger.notice("Stopping capture after \(self.sentPictures) queued pictures")
        }
        capture?.stop()
        capture = nil
        pictureRequested = false
        watchdog?.cancel()
        watchdog = nil
    }

    private func resetDevice() {
        stopCapture()
        for channel in channels.values { channel.close() }
        channels.removeAll()
        device = nil
    }

    private func resetEnumeration() {
        resetDevice()
        enumeration?.close()
        enumeration = nil
        enumerator = CameraEnumerator()
    }
}
