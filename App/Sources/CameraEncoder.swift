import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os
import PadRDPCore
import VideoToolbox

/// Owned and called only on CameraCapture's serial queue. The VideoToolbox
/// callback copies its result before returning; no borrowed buffer escapes.
final class CameraEncoder {
    // MJPG has no reference frames and doesn't need a VideoToolbox session.
    private let session: VTCompressionSession?
    private let canvas: CGRect
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    init?(format: CameraDeviceChannel.Format) {
        canvas = CGRect(x: 0, y: 0, width: format.width, height: format.height)
        if format.codec == .mjpeg {
            session = nil
            return
        }
        var encoder: VTCompressionSession?
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: format.width,
            kCVPixelBufferHeightKey: format.height,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        guard VTCompressionSessionCreate(
            allocator: nil, width: Int32(format.width), height: Int32(format.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &encoder
        ) == noErr, let encoder else { return nil }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Baseline_AutoLevel,
            kVTCompressionPropertyKey_AverageBitRate: format.width == 1280 ? 1_500_000 : 700_000,
            kVTCompressionPropertyKey_ExpectedFrameRate: format.fps,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: format.fps
        ]
        guard VTSessionSetProperties(encoder, propertyDictionary: properties as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(encoder) == noErr else {
            VTCompressionSessionInvalidate(encoder)
            return nil
        }
        session = encoder
    }

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    func encode(_ buffer: CVPixelBuffer, angle: CGFloat, time: CMTime) -> Data? {
        // Keep the negotiated dimensions even in portrait. Windows receives
        // upright, unmirrored pixels, not an EXIF tag or a movie track matrix.
        var image = CIImage(cvPixelBuffer: buffer)
        switch angle {
        case 90: image = image.oriented(.right)
        case 180: image = image.oriented(.down)
        case 270: image = image.oriented(.left)
        default: break
        }
        let scale = min(canvas.width / image.extent.width, canvas.height / image.extent.height)
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                          tx: canvas.midX - image.extent.midX * scale,
                                          ty: canvas.midY - image.extent.midY * scale)
        let frame = image.transformed(by: transform).composited(over: CIImage(color: .black)).cropped(to: canvas)
        guard let session else {
            // One independently decodable JPEG per pull, without capture metadata.
            let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            guard let jpeg = context.jpegRepresentation(of: frame.settingProperties([:]), colorSpace: colorSpace,
                                                        options: [quality: 0.6]),
                  jpeg.count <= 1_048_576 else { return nil }
            return jpeg
        }
        var destination: CVPixelBuffer?
        guard let pool = VTCompressionSessionGetPixelBufferPool(session),
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
              let destination else { return nil }
        context.render(frame, to: destination, bounds: canvas, colorSpace: colorSpace)

        // The next frame isn't requested until this one is delivered. Flush
        // even a buffering encoder so a single SampleRequest cannot deadlock.
        let picture = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let result = VTCompressionSessionEncodeFrame(
            session, imageBuffer: destination, presentationTimeStamp: time, duration: .invalid,
            frameProperties: nil, infoFlagsOut: nil
        ) { status, _, sample in
            guard status == noErr, let sample else { return }
            let bytes = Self.copyPicture(sample)
            picture.withLock { $0 = bytes }
        }
        guard result == noErr,
              VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: time) == noErr else { return nil }
        return picture.withLock { $0 }
    }

    private static func copyPicture(_ sample: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sample),
              let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let size = CMBlockBufferGetDataLength(block)
        guard (1...1_048_576).contains(size) else { return nil }
        var avcc = Data(count: size)
        let copied = avcc.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: bytes.baseAddress!)
        }
        guard copied == noErr else { return nil }
        var length: Int32 = 0
        var count = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &length
        ) == noErr else { return nil }
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            ) == noErr, let pointer else { return nil }
            sets.append(Data(bytes: pointer, count: size))
        }
        return CameraH264.annexB(avcc, lengthBytes: Int(length), parameterSets: sets)
    }
}
