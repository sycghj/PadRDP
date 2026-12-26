import AVFoundation
import PadRDPCore
import QuartzCore
import RDPKit
import UIKit

/// Hardware-accelerated remote desktop display view backed by `AVSampleBufferDisplayLayer`.
/// Uses `RDPKit`'s `RDPRemoteDisplayViewport` (`coordinateOrigin: .topLeft`) so video placement
/// and mouse/touch coordinate mapping share the exact same geometry.
@MainActor
final class RemoteDesktopVideoUIView: UIView {
    private let videoContainer = CALayer()
    let displayLayer = AVSampleBufferDisplayLayer()
    private let sampleBufferFactory = RDPFrameSampleBufferFactory()

    private var lastPresentation: RDPDecodedFramePresentation?
    private var didResendLastPresentation = false
    private var remotePixelSize: CGSize = .zero
    private var lastReportedBoundsSize: CGSize = .zero
    private var lastReportedScale: CGFloat = 0

    nonisolated(unsafe) private var displayLayerObservers: [any NSObjectProtocol] = []

    var onSurfaceGeometryChange: ((_ pointSize: CGSize, _ backingScale: CGFloat) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        for token in displayLayerObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    var currentBackingScaleFactor: CGFloat {
        let scale = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        return scale > 0 ? scale : 2.0
    }

    /// Exact viewport used both to position `displayLayer` and to map local touch/pointer coordinates.
    var currentViewport: RDPRemoteDisplayViewport? {
        guard remotePixelSize.width > 0,
              remotePixelSize.height > 0,
              bounds.width > 0,
              bounds.height > 0
        else {
            return nil
        }
        return RDPRemoteDisplayViewport(
            remotePixelSize: remotePixelSize,
            bounds: bounds,
            coordinateOrigin: .topLeft,
            backingScaleFactor: currentBackingScaleFactor
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layOutVideoLayer()
        reportGeometryIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        layOutVideoLayer()
        reportGeometryIfNeeded()
    }

    func present(_ presentation: RDPDecodedFramePresentation) {
        let frameSize = CGSize(
            width: Int(presentation.frame.width),
            height: Int(presentation.frame.height)
        )
        let sizeChanged = frameSize != remotePixelSize
        if sizeChanged {
            remotePixelSize = frameSize
        }

        if sampleBufferFactory.willChangeDisplayFormat(for: presentation)
            || rendererFailed
            || rendererRequiresFlushToResume
        {
            flushQueuedSamples(removingImage: false)
        }

        do {
            let sampleBuffer = try sampleBufferFactory.makeSampleBuffer(for: presentation)
            lastPresentation = presentation
            didResendLastPresentation = false
            enqueueSampleBuffer(sampleBuffer)
            if sizeChanged {
                layOutVideoLayer()
            }
        } catch {
            flushQueuedSamples(removingImage: false)
        }
    }

    func clear() {
        flushQueuedSamples(removingImage: true)
        lastPresentation = nil
        didResendLastPresentation = false
        remotePixelSize = .zero
        sampleBufferFactory.reset()
    }

    // MARK: - Layer Setup & Recovery

    private func configureLayers() {
        backgroundColor = .black
        isOpaque = true
        isUserInteractionEnabled = false

        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        videoContainer.addSublayer(displayLayer)
        layer.addSublayer(videoContainer)
        observeDisplayLayer()
    }

    private func layOutVideoLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoContainer.frame = bounds
        if let viewport = currentViewport {
            displayLayer.frame = viewport.contentRect
        } else {
            displayLayer.frame = bounds
        }
        displayLayer.contentsScale = currentBackingScaleFactor
        CATransaction.commit()
    }

    private func reportGeometryIfNeeded() {
        guard bounds.width > 0, bounds.height > 0 else {
            return
        }
        let scale = currentBackingScaleFactor
        guard bounds.size != lastReportedBoundsSize || scale != lastReportedScale else {
            return
        }
        lastReportedBoundsSize = bounds.size
        lastReportedScale = scale
        onSurfaceGeometryChange?(bounds.size, scale)
    }

    private func observeDisplayLayer() {
        let names: [NSNotification.Name]
        let observedObject: AnyObject
        if #available(iOS 18.0, *) {
            names = [
                AVSampleBufferVideoRenderer.didFailToDecodeNotification,
                AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification,
            ]
            observedObject = displayLayer.sampleBufferRenderer
        } else {
            names = [
                .AVSampleBufferDisplayLayerFailedToDecode,
                .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange,
            ]
            observedObject = displayLayer
        }

        displayLayerObservers = names.map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: observedObject,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.recoverDisplayLayerIfNeeded()
                }
            }
        }
    }

    private func recoverDisplayLayerIfNeeded() {
        guard let lastPresentation,
              !didResendLastPresentation,
              rendererFailed || rendererRequiresFlushToResume
        else {
            return
        }
        didResendLastPresentation = true
        present(lastPresentation)
    }

    private var rendererFailed: Bool {
        if #available(iOS 18.0, *) {
            displayLayer.sampleBufferRenderer.status == .failed
        } else {
            displayLayer.status == .failed
        }
    }

    private var rendererRequiresFlushToResume: Bool {
        if #available(iOS 18.0, *) {
            displayLayer.sampleBufferRenderer.requiresFlushToResumeDecoding
        } else {
            displayLayer.requiresFlushToResumeDecoding
        }
    }

    private func enqueueSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        if #available(iOS 18.0, *) {
            displayLayer.sampleBufferRenderer.enqueue(sampleBuffer)
        } else {
            displayLayer.enqueue(sampleBuffer)
        }
    }

    private func flushQueuedSamples(removingImage: Bool) {
        if #available(iOS 18.0, *) {
            if removingImage {
                displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            } else {
                displayLayer.sampleBufferRenderer.flush()
            }
        } else if removingImage {
            displayLayer.flushAndRemoveImage()
        } else {
            displayLayer.flush()
        }
    }
}
