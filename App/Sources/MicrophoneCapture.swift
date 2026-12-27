import AudioToolbox
import AVFAudio
import Foundation

/// Audio Queue Services performs hardware rate conversion into mono PCM16LE.
/// Its callback runs on a private serial queue and never touches UIKit, the
/// protocol state or the network. Only owned Data crosses to the main actor.
@MainActor
final class MicrophoneCapture {
    enum Failure: Error { case noInput, device, format }

    private let session = AVAudioSession.sharedInstance()
    private let callbacks = DispatchQueue(label: "PadRDP.microphone", qos: .userInitiated)
    private var queue: AudioQueueRef?
    private var continuation: AsyncStream<Data>.Continuation?
    private var previousCategory: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var activated = false
    private var routeID: String?
    private var hardwareRate: Double = 0

    var inputChanged: Bool {
        routeID != session.currentRoute.inputs.first?.uid || hardwareRate != session.sampleRate
    }

    func start(sampleRate: Int, playbackEnabled: Bool) throws -> AsyncStream<Data> {
        previousCategory = (session.category, session.mode, session.categoryOptions)
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            activated = true
            guard session.isInputAvailable else { throw Failure.noInput }
            routeID = session.currentRoute.inputs.first?.uid
            hardwareRate = session.sampleRate
            return try startQueue(sampleRate: sampleRate)
        } catch {
            stop(playbackEnabled: playbackEnabled)
            throw error
        }
    }

    private func startQueue(sampleRate: Int) throws -> AsyncStream<Data> {
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        let (stream, sink) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(3))
        continuation = sink
        var input: AudioQueueRef?
        let result = AudioQueueNewInputWithDispatchQueue(&input, &format, 0, callbacks) {
            @Sendable input, buffer, _, _, _ in
            let count = Int(buffer.pointee.mAudioDataByteSize)
            if count > 0 {
                let bytes = Data(bytes: buffer.pointee.mAudioData, count: count)
                if case .terminated = sink.yield(bytes) { return }
            }
            if AudioQueueEnqueueBuffer(input, buffer, 0, nil) != noErr { sink.finish() }
        }
        guard result == noErr, let input else { throw Failure.device }
        queue = input
        var actual = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioQueueGetProperty(input, kAudioQueueProperty_StreamDescription, &actual, &size) == noErr,
              actual.mSampleRate == format.mSampleRate, actual.mChannelsPerFrame == 1,
              actual.mBytesPerFrame == 2, actual.mBitsPerChannel == 16 else { throw Failure.format }
        // Roughly 20 ms per buffer, independent of the server's FramesPerPacket.
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            guard AudioQueueAllocateBuffer(input, UInt32(sampleRate / 50 * 2), &buffer) == noErr,
                  let buffer, AudioQueueEnqueueBuffer(input, buffer, 0, nil) == noErr else { throw Failure.device }
        }
        guard AudioQueueStart(input, nil) == noErr else { throw Failure.device }
        return stream
    }

    func stop(playbackEnabled: Bool) {
        continuation?.finish()
        continuation = nil
        if let queue {
            _ = AudioQueueStop(queue, true)
            _ = AudioQueueDispose(queue, true)
            self.queue = nil
        }
        // While muted, leave the shared session active for RDPAudioPlayer. The
        // final stop after the player resets must still deactivate it.
        if activated && !playbackEnabled {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            activated = false
        }
        if let previousCategory {
            self.previousCategory = nil
            try? session.setCategory(previousCategory.0, mode: previousCategory.1, options: previousCategory.2)
        }
    }
}
