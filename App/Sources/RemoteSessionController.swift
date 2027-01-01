import Combine
import CoreGraphics
import Foundation
import PadRDPCore
import RDPKit
import SwiftUI
import UIKit

struct CertificatePromptState: Identifiable, Equatable {
    let id = UUID()
    let host: String
    let port: UInt16
    let sha256: String
    let refusal: RDPServerCertificateRefusal
    let warnings: [String]
}

@MainActor
final class RemoteSessionController: ObservableObject {
    enum Phase: Equatable {
        case disconnected
        case connecting(String)
        case connected
        case ended(ConnectionNotice)
    }

    @Published var profiles: [ConnectionProfile]
    @Published var selectedProfileID: UUID?
    @Published var draftProfile: ConnectionProfile
    @Published var draftPassword: String = ""
    @Published var rememberPassword = true

    @Published var keyRemap: KeyRemapConfiguration
    @Published var phase: Phase = .disconnected
    @Published var certificatePrompt: CertificatePromptState?
    @Published var isShowingRemapSheet = false
    @Published var isShowingPasteSheet = false
    @Published var isSoftwareKeyboardActive = false
    @Published var metricsBadgeText = "待连接"

    private var displayState = SessionDisplayState<RDPDecodedFramePresentation>()
    weak var videoView: RemoteDesktopVideoUIView?
    weak var inputView: RemoteSessionInputUIView? {
        willSet {
            if let inputView, inputView !== newValue {
                releaseAllInputs(reason: .focusLost)
                inputView.detachMouseInputs()
            }
        }
    }

    private let profileStore = ConnectionProfileStore()
    private let passwordStore = KeychainPasswordStore()
    private let remapStore = KeyRemapConfigurationStore()
    private let certificateStore = TrustedServerCertificateStore()

    private var activeSession: RDPLiveSession?
    private var inputSession: RDPInputSession?
    private var displayControlSession: RDPDisplayControlSession?
    let clipboard = SessionClipboard()
    private var background = BackgroundSession()
    private var remoteAudioPlayer = RDPAudioPlayer()
    let microphone = SessionMicrophone()
    let camera = SessionCamera()

    private var arbiter: KeyboardEventArbiter
    private var scrollAccumulator = RDPScrollWheelAccumulator()
    private var repeatTask: Task<Void, Never>?
    private var resizeDebounceTask: Task<Void, Never>?

    private var viewerPointSize = CGSize(width: 1194, height: 834)
    private var viewerBackingScale: CGFloat = 2.0
    private var lastSentDisplayRequest: RDPDisplayRequest?

    private var waitingForFirstFrame = true
    private var decodedFramesInWindow = 0
    private var metricsWindowStart = Date()
    private var currentCodecLabel = "RDPGFX"
    private var currentDesktopLabel = ""

    init() {
        let savedProfiles = profileStore.loadProfiles()
        let savedSelectedID = profileStore.loadSelectedProfileID()
        let initialProfile = savedProfiles.first { $0.id == savedSelectedID } ?? savedProfiles[0]
        let savedRemap = remapStore.load()

        profiles = savedProfiles
        selectedProfileID = initialProfile.id
        draftProfile = initialProfile
        keyRemap = savedRemap
        arbiter = KeyboardEventArbiter(configuration: savedRemap)
        draftPassword = passwordStore.password(for: initialProfile.id) ?? ""
    }

    var isSessionPresented: Bool {
        switch phase {
        case .connecting, .connected:
            true
        case .disconnected, .ended:
            false
        }
    }

    // MARK: - Profile & Remap Management

    func selectProfile(_ profile: ConnectionProfile) {
        if selectedProfileID != profile.id, case .ended = phase { phase = .disconnected }
        selectedProfileID = profile.id
        draftProfile = profile
        draftPassword = passwordStore.password(for: profile.id) ?? ""
        profileStore.saveSelectedProfileID(profile.id)
    }

    func createNewProfile() {
        let next = ConnectionProfile(
            name: "新 Windows 主机",
            host: "",
            port: 3389,
            username: ""
        )
        profiles.append(next)
        profileStore.saveProfiles(profiles)
        selectProfile(next)
    }

    func deleteProfile(_ profile: ConnectionProfile) {
        passwordStore.deletePassword(for: profile.id)
        profiles.removeAll { $0.id == profile.id }
        if profiles.isEmpty {
            profiles = ConnectionProfile.starterProfiles
        }
        profileStore.saveProfiles(profiles)
        selectProfile(profiles[0])
    }

    func saveCurrentDraftProfile() {
        if let index = profiles.firstIndex(where: { $0.id == draftProfile.id }) {
            profiles[index] = draftProfile
        } else {
            profiles.append(draftProfile)
        }
        profileStore.saveProfiles(profiles)
        profileStore.saveSelectedProfileID(draftProfile.id)

        if rememberPassword {
            passwordStore.setPassword(draftPassword, for: draftProfile.id)
        } else {
            passwordStore.deletePassword(for: draftProfile.id)
        }
    }

    func updateKeyRemap(_ updated: KeyRemapConfiguration) {
        keyRemap = updated
        remapStore.save(updated)
        if updated != arbiter.configuration { inputView?.resetPointerButtons() }
        let output = arbiter.updateConfiguration(updated)
        dispatchArbiterOutput(output)
    }

    // MARK: - Session Connection Lifecycle

    func connect() {
        saveCurrentDraftProfile()
        disconnect()
        startConnection(resuming: false)
    }

    private func startConnection(resuming: Bool) {
        background = BackgroundSession(policy: draftProfile.backgroundConnectionPolicy)

        let target: RDPConnectionTarget
        do {
            target = try RDPConnectionTarget(host: draftProfile.host, port: draftProfile.port)
        } catch {
            phase = .ended(ConnectionNotice(validation: error))
            return
        }

        let credentials: RDPCredentials?
        do {
            credentials = try RDPCredentials.validated(
                username: draftProfile.username,
                domain: draftProfile.domain,
                password: draftPassword
            )
        } catch {
            phase = .ended(ConnectionNotice(validation: error))
            return
        }

        let initialDisplay = draftProfile.resolutionPreset.makeDisplayRequest(
            viewerPointSize: viewerPointSize,
            backingScaleFactor: viewerBackingScale
        )
        let desktopSize = RDPDesktopSize(initialDisplay)
        lastSentDisplayRequest = initialDisplay

        var configuration = RDPConnectionConfiguration(
            target: target,
            credentials: credentials,
            timeoutSeconds: 15,
            hideCertificateWarnings: false,
            graphicsFrameCaptureLimit: nil,
            desktopSize: desktopSize,
            scaleFactors: initialDisplay.scaleFactors,
            recoversVideoWithLayoutResend: true,
            clipboardEnabled: draftProfile.clipboardChannelEnabled,
            clipboardFetchesRemoteCopies: false,
            audioPlaybackEnabled: draftProfile.audioPlaybackEnabled,
            graphicsCapabilityProfile: draftProfile.graphicsProfile,
            keyboardLayout: .unitedStates,
            keyboardType: .ibmEnhanced,
            legacyRSAKeyExchange: .fallback,
            legacyCredSSP: false,
            clientName: "PADRDP"
        )
        if draftProfile.microphoneRedirectionEnabled {
            configuration.customDynamicChannels.insert(RDPConnectionConfiguration.audioInputChannelName)
            microphone.begin(playbackEnabled: draftProfile.audioPlaybackEnabled)
        }
        if draftProfile.cameraRedirectionEnabled {
            configuration.customDynamicChannels.formUnion(CameraEnumerator.channels)
            camera.begin(codec: draftProfile.cameraCodec)
        }
        // Retries past the first-launch iPadOS Local Network Privacy permission dialog.
        configuration.connectAttempts = resuming ? 1 : 3
        if draftProfile.backgroundConnectionPolicy == .resume {
            configuration.tcpKeepalive = RDPTCPKeepalive(
                idleSeconds: 10, intervalSeconds: 3, probeCount: 3, unacknowledgedDataTimeoutSeconds: 12
            )
        }
        clipboard.begin(draftProfile.clipboardMode)
        configuration.connectRetryDelay = 1.0
        let sessionConfiguration = configuration

        let session = RDPLiveSession(threadName: "PadRDP.LiveSession")
        let cancellation = session.cancellation
        let recipient = session.recipient(self)
        let certificateStore = certificateStore
        let audioEnabled = draftProfile.audioPlaybackEnabled

        activeSession = session
        certificatePrompt = nil
        waitingForFirstFrame = true
        decodedFramesInWindow = 0
        metricsWindowStart = Date()
        currentDesktopLabel = "\(desktopSize.width)×\(desktopSize.height)"
        metricsBadgeText = "连接中 \(target.host):\(target.port)…"
        phase = .connecting(resuming ? "网络连接已中断，正在恢复会话…" : "正在连接 \(target.host):\(target.port)…")

        session.start(
            events: RDPLiveSession.Events(
                onFrameDecoded: { [weak self] presentation, _, decodedAt, _ in
                    guard let self else {
                        return
                    }
                    self.displayState.receive(presentation)
                    if self.phase != .connected {
                        self.phase = .connected
                        self.microphone.setForeground(self.displayState.isActive)
                        self.camera.setForeground(self.displayState.isActive)
                        self.clipboard.setForeground(self.displayState.isActive)
                        self.syncInputGate()
                        self.restoreHardwareFocus()
                    }
                    guard self.displayState.canPresent else { return }
                    self.videoView?.present(presentation)
                    self.recordFrameMetrics(presentation.frame, at: decodedAt)
                },
                onFrameDecodeFailed: { [weak self] _, errorDescription in
                    guard let self else {
                        return
                    }
                    self.metricsBadgeText = "等待关键帧 (\(errorDescription))"
                },
                onServerLayout: { [weak self] layout in
                    guard let self, let rect = layout.graphicsOutputRect else {
                        return
                    }
                    self.currentDesktopLabel = "\(rect.width)×\(rect.height)"
                },
                onEnd: { report in
                    recipient.deliver { controller in
                        controller.handleSessionEnded(report: report)
                    }
                }
            )
        ) { run in
            RDPSessionClient().run(
                configuration: sessionConfiguration,
                onGraphicsFrame: run.onGraphicsFrame,
                onInputReady: { session in
                    recipient.deliver { controller in
                        controller.inputSession = session
                        controller.syncInputGate()
                    }
                },
                onDisplayControlReady: { session in
                    recipient.deliver { controller in
                        controller.displayControlSession = session
                        controller.requestFreshFrameIfNeeded()
                        controller.scheduleAutoResizeIfNeeded()
                    }
                },
                onDynamicChannelOpen: { channel in
                    recipient.deliver {
                        if CameraEnumerator.channels.contains(channel.channelName) { $0.camera.opened(channel) }
                        else { $0.microphone.opened(channel) }
                    }
                },
                onDynamicChannelData: { channel, data in
                    recipient.deliver {
                        if CameraEnumerator.channels.contains(channel.channelName) { $0.camera.received(data, on: channel) }
                        else { $0.microphone.received(data, on: channel) }
                    }
                },
                onDynamicChannelClose: { channel in
                    recipient.deliver {
                        if CameraEnumerator.channels.contains(channel.channelName) { $0.camera.closed(channel) }
                        else { $0.microphone.closed(channel) }
                    }
                },
                onClipboardReady: { session in
                    recipient.deliver { $0.clipboard.opened(session) }
                },
                onClipboardText: { text, number in
                    recipient.deliver { $0.clipboard.received(text, number: number) }
                },
                onClipboardRemoteCopyUnavailable: { _, number in
                    recipient.deliver { $0.clipboard.received(nil, number: number) }
                },
                onAudioSample: { sample in
                    recipient.deliver { controller in
                        guard audioEnabled, controller.displayState.isActive else {
                            return
                        }
                        _ = try? controller.remoteAudioPlayer.enqueue(sample)
                    }
                },
                onCertificate: { certificateInfo in
                    // Intercept untrusted or changed certificates BEFORE any NTLM/CredSSP password leaves the device.
                    if let refusal = certificateStore.refusal(
                        of: certificateInfo,
                        port: target.port,
                        acceptsUntrusted: false
                    ) {
                        cancellation.cancel()
                        recipient.deliver { controller in
                            controller.presentCertificatePrompt(
                                info: certificateInfo,
                                port: target.port,
                                refusal: refusal
                            )
                        }
                    }
                },
                onWireReceive: run.onWireReceive,
                liveReport: run.liveReport,
                cancellation: run.cancellation
            )
        }
    }

    func trustPendingCertificateAndReconnect() {
        guard let prompt = certificatePrompt else {
            return
        }
        certificateStore.trust(host: prompt.host, port: prompt.port, sha256: prompt.sha256)
        certificatePrompt = nil
        connect()
    }

    func disconnect() {
        background = BackgroundSession()
        endSession()
        phase = .disconnected
    }

    private func endSession(preserveControls: Bool = false) {
        releaseAllInputs(reason: .sessionEnded)
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        // A new desktop has no known cursor location yet.
        arbiter.inputState = RDPInputStateTracker()
        camera.end(preserveControls: preserveControls)
        activeSession?.cancel()
        activeSession = nil
        inputSession = nil
        displayControlSession = nil
        clipboard.end()
        remoteAudioPlayer.reset()
        microphone.end(preserveControls: preserveControls)
        displayState.clear()
        videoView?.clear()
        isSoftwareKeyboardActive = false
        isShowingPasteSheet = false
        isShowingRemapSheet = false
        metricsBadgeText = "未连接"
    }

    private func handleSessionEnded(report: RDPConnectionReport) {
        guard certificatePrompt == nil, let notice = ConnectionNotice(report: report) else {
            disconnect()
            return
        }
        let action = background.ended(
            wasConnected: phase == .connected, transient: notice.transient, active: displayState.isActive
        )
        endSession(preserveControls: action == .reconnect || action == .waitForForeground)
        switch action {
        case .waitForForeground:
            phase = .connecting("连接已中断，返回前台后将尝试重连…")
        case .reconnect:
            startConnection(resuming: true)
        default:
            phase = .ended(notice)
        }
    }

    private func presentCertificatePrompt(
        info: RDPServerCertificateInfo,
        port: UInt16,
        refusal: RDPServerCertificateRefusal
    ) {
        let fingerprint = info.sha256 ?? "未知指纹"
        certificatePrompt = CertificatePromptState(
            host: info.host.isEmpty ? draftProfile.host : info.host,
            port: port,
            sha256: fingerprint,
            refusal: refusal,
            warnings: info.warnings.map(\.message)
        )
        disconnect()
    }

    // MARK: - Scene & Focus Gate Management

    func setSessionActivity(_ activity: SessionActivity) {
        let wasActive = displayState.isActive
        let action = displayState.setActivity(activity)
        // A background notification often follows an earlier loss of input focus.
        if action == .clear { videoView?.clear() }
        if wasActive && !displayState.isActive {
            resizeDebounceTask?.cancel()
            releaseAllInputs(reason: .focusLost)
            syncInputGate()
            camera.setForeground(false)
            microphone.setForeground(false)
            clipboard.setForeground(false)
            remoteAudioPlayer.reset()
        }

        // A true background transition can follow .inactive without changing isActive.
        // Process it separately from the display and input gates.
        if isSessionPresented {
            switch background.activity(activity) {
            case .disconnect:
                disconnect()
                phase = .ended(.backgroundDisconnect)
                return
            case .reconnect:
                startConnection(resuming: true)
                return
            default: break
            }
        }
        guard !wasActive, displayState.isActive else { return }
        syncInputGate()
        guard phase == .connected else { return }
        if action == .restore {
            refreshDesktop(manual: false)
        } else {
            requestFreshFrameIfNeeded()
        }
        scheduleAutoResizeIfNeeded()
        restoreHardwareFocus()
        microphone.setForeground(true)
        camera.setForeground(true)
        clipboard.setForeground(true)
    }

    func restoreHardwareFocus() {
        if displayState.isActive, phase == .connected, !isModalOverlayOpen {
            inputView?.requestHardwareFocus()
        }
    }

    func restoreVideoSurface(_ view: RemoteDesktopVideoUIView) {
        guard view === videoView, let frame = displayState.visibleFrame else { return }
        view.restore(frame)
    }

    func refreshDesktop(manual: Bool = true) {
        guard displayState.isActive, phase == .connected else { return }
        if let videoView { restoreVideoSurface(videoView) }
        waitingForFirstFrame = true
        decodedFramesInWindow = 0
        metricsWindowStart = Date()
        metricsBadgeText = "缓存画面 · 等待远端更新"
        requestFreshFrameIfNeeded(manual: manual)
    }

    private func requestFreshFrameIfNeeded(manual: Bool = false) {
        guard let displayControlSession, !displayControlSession.isEnded,
              displayState.takeRefreshRequest(manual: manual) else { return }
        // Unlike resendLayout(), this won't undo a resolution change made on Windows.
        if (try? displayControlSession.requestKeyframe()) != true {
            metricsBadgeText = "等待远端画面更新"
        }
    }

    var isModalOverlayOpen: Bool {
        isShowingRemapSheet
            || isShowingPasteSheet
            || isSoftwareKeyboardActive
            || certificatePrompt != nil
    }

    var acceptsRemoteInput: Bool {
        displayState.isActive && phase == .connected && inputSession != nil && !isModalOverlayOpen
    }

    func syncInputGate() {
        let open = acceptsRemoteInput
        if !open, arbiter.isGateOpen { inputView?.resetPointerButtons() }
        let output = arbiter.setGate(open: open)
        dispatchArbiterOutput(output)
    }

    func releaseAllInputs(reason: InputReleaseReason) {
        inputView?.resetPointerButtons()
        let output = arbiter.releaseAll(reason: reason)
        scrollAccumulator = RDPScrollWheelAccumulator()
        dispatchArbiterOutput(output)
    }

    // MARK: - Hardware Keyboard & Typematic Repeat

    func handleHardwareKey(
        usage: UInt16,
        transition: KeyTransition,
        source: HardwareKeyboardSource
    ) {
        syncInputGate()
        let output = arbiter.receive(usage: usage, transition: transition, from: source)
        dispatchArbiterOutput(output)
    }

    func handleKeyboardDisconnected(source: HardwareKeyboardSource) {
        inputView?.resetPointerButtons()
        let output = arbiter.sourceDisconnected(source)
        dispatchArbiterOutput(output)
    }

    func reconcilePhysicalKeyboardSnapshot(_ heldUsages: Set<UInt16>) {
        arbiter.reconcilePhysicalSnapshot(heldUsages)
    }

    private func dispatchArbiterOutput(_ output: KeyboardArbiterOutput) {
        if !output.events.isEmpty {
            inputSession?.send(output.events)
        }
        if output.restartsRepeatTimer {
            repeatTask?.cancel()
            repeatTask = nil
            if output.repeatUsage != nil, keyRemap.repeatPreset.isEnabled {
                let initialDelay = keyRemap.repeatPreset.initialDelaySeconds
                let interval = keyRemap.repeatPreset.repeatIntervalSeconds
                repeatTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(initialDelay * 1_000_000_000))
                    while !Task.isCancelled {
                        guard let self else {
                            return
                        }
                        let tickEvents = self.arbiter.repeatTick()
                        guard !tickEvents.isEmpty else {
                            return
                        }
                        self.inputSession?.send(tickEvents)
                        try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    }
                }
            }
        }
    }

    // MARK: - Pointer, Scroll & Quick Macros

    func handlePointerMove(to point: RDPRemotePoint) {
        guard acceptsRemoteInput else {
            return
        }
        guard arbiter.inputState.lastPointerPoint != point else {
            return
        }
        let event = arbiter.inputState.pointerMove(to: point)
        inputSession?.send(event)
    }

    func handlePointerButton(_ button: RDPPointerButton, isDown: Bool, at point: RDPRemotePoint?) {
        guard acceptsRemoteInput else {
            return
        }
        var fallback: RDPRemotePoint?
        if isDown, point == nil, arbiter.inputState.lastPointerPoint == nil,
           let viewport = videoView?.currentViewport {
            let rect = viewport.contentRect
            fallback = viewport.remotePoint(from: CGPoint(x: rect.midX, y: rect.midY))
        }
        if let event = arbiter.inputState.buttonTransition(button, isDown: isDown, at: point, fallback: fallback) {
            inputSession?.send(event)
        }
    }

    func handleScroll(deltaX: Double, deltaY: Double, isPrecise: Bool, at point: RDPRemotePoint) {
        guard acceptsRemoteInput else {
            return
        }
        var batch: [RDPSlowPathInputEvent] = []
        if arbiter.inputState.lastPointerPoint != point {
            batch.append(arbiter.inputState.pointerMove(to: point))
        }
        batch.append(contentsOf: scrollAccumulator.events(
            deltaX: deltaX,
            deltaY: deltaY,
            isPrecise: isPrecise,
            at: point
        ))
        if !batch.isEmpty {
            inputSession?.send(batch)
        }
    }

    func triggerMacro(_ macro: QuickMacroAction) {
        guard displayState.isActive, phase == .connected else { return }
        releaseAllInputs(reason: .configurationChanged)
        inputSession?.send(macro.slowPathEvents)
        restoreHardwareFocus()
    }

    func sendQuickScancodeTap(_ scancode: RDPKeyboardScancode) {
        inputSession?.send([
            .keyboard(scancode: scancode, isReleased: false),
            .keyboard(scancode: scancode, isReleased: true),
        ])
    }

    /// Sends text directly to the active remote cursor via paced UTF-16 Unicode events without
    /// modifying or clearing the remote Windows clipboard (ideal for FlowVoice / dictation paste!).
    func sendUnicodeString(_ text: String) {
        guard displayState.isActive, phase == .connected, !text.isEmpty, let inputSession else {
            return
        }
        let utf16Units = Array(ClipboardSync.localText(text).utf16)
        Task { @MainActor in
            for unit in utf16Units {
                guard self.displayState.isActive, self.inputSession === inputSession else { return }
                if unit == 0x000A || unit == 0x000D {
                    inputSession.send([
                        .keyboard(scancode: WindowsScancode.enter, isReleased: false),
                        .keyboard(scancode: WindowsScancode.enter, isReleased: true),
                    ])
                } else {
                    inputSession.send([
                        .unicode(codeUnit: unit, isReleased: false),
                        .unicode(codeUnit: unit, isReleased: true),
                    ])
                }
                // RDPKit note: Windows 11 apps can garble long non-ASCII bursts sent in a single tick.
                if utf16Units.count > 4 {
                    try? await Task.sleep(nanoseconds: 4_000_000)
                }
            }
        }
    }

    func toggleSoftwareKeyboard() {
        isSoftwareKeyboardActive.toggle()
        syncInputGate()
        inputView?.setSoftwareKeyboardVisible(isSoftwareKeyboardActive)
    }

    func notifySoftwareKeyboardDismissed() {
        if isSoftwareKeyboardActive {
            isSoftwareKeyboardActive = false
            syncInputGate()
            restoreHardwareFocus()
        }
    }

    // MARK: - Dynamic Display Control & HUD Metrics

    func updateViewerGeometry(pointSize: CGSize, backingScale: CGFloat) {
        guard pointSize.width > 0, pointSize.height > 0 else {
            return
        }
        viewerPointSize = pointSize
        viewerBackingScale = backingScale
        scheduleAutoResizeIfNeeded()
    }

    func requestFitScreenResizeNow() {
        guard let displayControlSession else {
            return
        }
        let request = RDPDisplayRequest(
            pointSize: viewerPointSize,
            backingScaleFactor: viewerBackingScale
        )
        if displayControlSession.send(request) {
            lastSentDisplayRequest = request
        }
    }

    private func scheduleAutoResizeIfNeeded() {
        resizeDebounceTask?.cancel()
        guard displayState.isActive, draftProfile.resolutionPreset.followsViewSize,
              let displayControlSession
        else {
            return
        }
        let nextRequest = draftProfile.resolutionPreset.makeDisplayRequest(
            viewerPointSize: viewerPointSize,
            backingScaleFactor: viewerBackingScale
        )
        guard nextRequest != lastSentDisplayRequest else {
            return
        }

        resizeDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self else {
                return
            }
            if displayControlSession.send(nextRequest) {
                self.lastSentDisplayRequest = nextRequest
            }
        }
    }

    private func recordFrameMetrics(_ frame: RDPGraphicsFrameSnapshot, at timestamp: Date) {
        decodedFramesInWindow += 1
        currentCodecLabel = frame.codecName
        currentDesktopLabel = "\(frame.width)×\(frame.height)"
        let elapsed = timestamp.timeIntervalSince(metricsWindowStart)
        if elapsed >= 1.0 {
            let fps = Int((Double(decodedFramesInWindow) / elapsed).rounded())
            metricsBadgeText = "\(currentDesktopLabel) · \(currentCodecLabel) · \(fps)fps"
            decodedFramesInWindow = 0
            metricsWindowStart = timestamp
        } else if waitingForFirstFrame {
            metricsBadgeText = "\(currentDesktopLabel) · \(currentCodecLabel)"
        }
        waitingForFirstFrame = false
    }
}
