import AVFAudio
import Combine
import Foundation
import PadRDPCore
import RDPKit

/// RDP events, permission decisions and audio delivery are serialized here. A
/// session mute never changes the saved opt-in, nor renegotiates the desktop.
@MainActor
final class SessionMicrophone: ObservableObject {
    enum Status: Equatable {
        case disabled, waiting, authorizing, denied, muted, paused, recording, unsupported, failed, reopen

        var title: String {
            switch self {
            case .disabled: "麦克风未启用"
            case .waiting: "麦克风已开启 · 等待 Windows 录音"
            case .authorizing: "等待麦克风授权"
            case .denied: "麦克风被拒 · 打开设置"
            case .muted: "麦克风已静音 · 点按恢复"
            case .paused: "麦克风已暂停 · 点按重试"
            case .recording: "录音中 · 点按静音"
            case .unsupported: "无兼容麦克风格式"
            case .failed: "麦克风异常 · 点按重试"
            case .reopen: "麦克风启动失败 · 请在 Windows 重开录音"
            }
        }
    }

    @Published private(set) var status = Status.disabled
    private let device = MicrophoneCapture()
    private var channel: RDPDynamicChannelSession?
    private var audio = AudioInputChannel()
    private var permissionTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var enabled = false
    private var muted = false
    private var foreground = false
    private var interrupted = false
    private var playbackEnabled = false

    func begin(playbackEnabled: Bool) {
        self.playbackEnabled = playbackEnabled
        enabled = true
        status = .waiting
    }

    func end(preserveControls: Bool = false) {
        enabled = false
        permissionTask?.cancel()
        permissionTask = nil
        if !preserveControls { muted = false }
        foreground = false
        interrupted = false
        playbackEnabled = false
        resetChannel()
        status = .disabled
    }

    func opened(_ session: RDPDynamicChannelSession) {
        guard enabled, session.channelName == RDPConnectionConfiguration.audioInputChannelName,
              !session.isEnded else { return }
        if let channel, channel !== session { channel.close() }
        resetChannel()
        channel = session
        reconcile()
    }

    func received(_ message: Data, on session: RDPDynamicChannelSession) {
        guard session === channel, !session.isEnded else { return }
        let previous = audio.stream
        let replies = audio.receive(message)
        if previous != audio.stream { stopCapture() }
        guard send(replies) else { return }
        reconcile()
    }

    func closed(_ session: RDPDynamicChannelSession) {
        guard session === channel else { return }
        resetChannel()
        reconcile()
    }

    func setForeground(_ active: Bool) {
        guard enabled, foreground != active else { return }
        foreground = active
        reconcile()
    }

    func toggle() {
        guard enabled else { return }
        if status == .paused && foreground {
            // An interruption is not guaranteed to be followed by an end notification.
            interrupted = false
        } else if status != .failed {
            muted.toggle()
        }
        reconcile()
    }

    func interruption(_ notification: Notification) {
        guard enabled, let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        switch type {
        case .began:
            interrupted = true
        case .ended:
            let raw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if interrupted, !AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume) {
                muted = true
            }
            interrupted = false
        @unknown default:
            return
        }
        reconcile()
    }

    func routeChanged(reset: Bool = false) {
        guard enabled, reset || (captureTask != nil && device.inputChanged) else { return }
        if reset { interrupted = false }
        stopCapture()
        reconcile()
    }

    private func reconcile() {
        guard enabled else { return }
        if muted || !foreground || interrupted {
            stopCapture()
            status = muted ? .muted : .paused
            return
        }
        if channel?.isEnded == true { resetChannel() }
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            status = .authorizing
            if permissionTask == nil {
                permissionTask = Task { @MainActor [weak self] in
                    guard !Task.isCancelled else { return }
                    _ = await AVAudioApplication.requestRecordPermission()
                    guard !Task.isCancelled, let self else { return }
                    self.permissionTask = nil
                    self.reconcile()
                }
            }
            return
        case .granted:
            break
        default:
            stopCapture()
            status = .denied
            if audio.isOpening { _ = send(audio.captureStarted(.accessDenied)) }
            return
        }
        guard let session = channel, let stream = audio.stream else {
            status = audio.hasNoSupportedFormat ? .unsupported : .waiting
            return
        }
        guard captureTask == nil else { return }
        do {
            let samples = try device.start(sampleRate: stream.sampleRate, playbackEnabled: playbackEnabled)
            let reply = audio.captureStarted(.success)
            guard send(reply) else { return }
            status = .recording
            captureTask = Task { @MainActor [weak self] in
                for await chunk in samples {
                    guard !Task.isCancelled, let self, self.channel === session else { return }
                    guard !session.isEnded else { self.closed(session); return }
                    // Drop stale audio rather than building latency on a slow connection.
                    guard session.isWritable else {
                        self.audio.discardPartialPacket()
                        continue
                    }
                    let packets = self.audio.packetize(chunk)
                    guard self.send(packets) else { return }
                }
                guard !Task.isCancelled, let self, self.channel === session else { return }
                self.stopCapture()
                self.status = .failed
            }
        } catch {
            if audio.isOpening {
                status = .reopen
                _ = send(audio.captureStarted(.deviceFailure))
            } else {
                status = .failed
            }
        }
    }

    private func send(_ messages: [Data]) -> Bool {
        guard let channel else { return false }
        for message in messages {
            guard channel.send(message) else {
                closed(channel)
                return false
            }
        }
        return true
    }

    private func stopCapture() {
        captureTask?.cancel()
        captureTask = nil
        audio.suspend()
        device.stop(playbackEnabled: playbackEnabled)
    }

    private func resetChannel() {
        stopCapture()
        audio = AudioInputChannel()
        channel = nil
    }
}
