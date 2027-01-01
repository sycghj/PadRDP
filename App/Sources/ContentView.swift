import PadRDPCore
import RDPKit
import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var controller: RemoteSessionController

    var body: some View {
        ZStack {
            if controller.isSessionPresented {
                ActiveSessionView(controller: controller)
            } else {
                ConnectionLauncherView(controller: controller)
            }
        }
        .sheet(isPresented: $controller.isShowingRemapSheet, onDismiss: {
            controller.syncInputGate()
            controller.restoreHardwareFocus()
        }) {
            KeyRemapSettingsSheet(controller: controller)
        }
        .sheet(isPresented: $controller.isShowingPasteSheet, onDismiss: {
            controller.syncInputGate()
            controller.restoreHardwareFocus()
        }) {
            SafeTextPasteSheet(controller: controller, clipboard: controller.clipboard)
        }
        .sheet(item: $controller.certificatePrompt, onDismiss: {
            controller.syncInputGate()
        }) { prompt in
            CertificateTrustSheet(
                prompt: prompt,
                onTrust: { controller.trustPendingCertificateAndReconnect() },
                onCancel: { controller.certificatePrompt = nil }
            )
        }
        .onChange(of: controller.isShowingRemapSheet) { _, _ in
            controller.syncInputGate()
        }
        .onChange(of: controller.isShowingPasteSheet) { _, _ in
            controller.syncInputGate()
        }
    }
}

// MARK: - Launcher & Profile Editor

private struct ConnectionLauncherView: View {
    @ObservedObject var controller: RemoteSessionController
    @State private var showNTLMSetupTip = false

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { controller.selectedProfileID },
                set: { id in
                    if let id, let found = controller.profiles.first(where: { $0.id == id }) {
                        controller.selectProfile(found)
                    }
                }
            )) {
                Section("保存的远程主机") {
                    ForEach(controller.profiles) { profile in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.name)
                                .font(.headline)
                            Text(profile.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(profile.id)
                        .swipeActions {
                            Button(role: .destructive) {
                                controller.deleteProfile(profile)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("PadRDP")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        controller.createNewProfile()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        } detail: {
            Form {
                if case let .ended(notice) = controller.phase {
                    Section {
                        Label(notice.reason, systemImage: notice.informational ? "info.circle" : "exclamationmark.triangle.fill")
                            .foregroundStyle(notice.informational ? Color.blue : Color.orange)
                            .font(.headline)
                        Text(notice.suggestion)
                            .font(.subheadline)
                        if !notice.details.isEmpty {
                            DisclosureGroup("技术详情") {
                                Text(verbatim: notice.details)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .id(notice.details)
                }

                Section("主机与地址") {
                    LabeledContent("名称") {
                        TextField("例如：主力台式机", text: $controller.draftProfile.name)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("地址 / IP") {
                        TextField("主机名或 IP 地址", text: $controller.draftProfile.host)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("端口") {
                        TextField(
                            "3389",
                            value: $controller.draftProfile.port,
                            format: .number.grouping(.never)
                        )
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                    }
                }

                Section {
                    LabeledContent("用户名") {
                        TextField("username 或 MicrosoftAccount\\...", text: $controller.draftProfile.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("域 (可选)") {
                        TextField("留空或填 MicrosoftAccount", text: $controller.draftProfile.domain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("密码") {
                        SecureField("Windows 登录密码（非 PIN）", text: $controller.draftPassword)
                            .multilineTextAlignment(.trailing)
                    }
                    Toggle("将密码安全保存到 Keychain", isOn: $controller.rememberPassword)
                } header: {
                    Text("认证信息 (NTLM / CredSSP)")
                } footer: {
                    DisclosureGroup("Win11 微软在线账号首次连接提示", isExpanded: $showNTLMSetupTip) {
                        Text("开源 RDP 协议栈均通过标准 NTLM 认证。若远端 Windows 平时仅用 PIN 登录，首次连接前请在电脑本地终端运行一次：\nrunas /u:MicrosoftAccount\\你的微软账户邮箱 cmd.exe\n输入一次微软账户密码完成本地哈希缓存后，即可直接连入。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                }

                Section("画面与通道（专为小狼毫 + FlowVoice 优化）") {
                    Picker("分辨率与缩放", selection: $controller.draftProfile.resolutionPreset) {
                        ForEach(DisplayResolutionPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    Picker("图形编解码", selection: $controller.draftProfile.graphicsProfile) {
                        ForEach(RDPGraphicsCapabilityProfile.allCases, id: \.self) { profile in
                            Text(profile.displayName).tag(profile)
                        }
                    }
                    Toggle("启用远程音频回传", isOn: $controller.draftProfile.audioPlaybackEnabled)
                    Toggle("将 iPad 麦克风重定向到 Windows", isOn: $controller.draftProfile.microphoneRedirectionEnabled)
                    Text("默认关闭。开启后，远端应用可在 PadRDP 位于前台时使用麦克风。展开悬浮栏可随时静音，本次静音不影响下次连接。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("将 iPad 摄像头重定向到 Windows", isOn: $controller.draftProfile.cameraRedirectionEnabled)
                    if controller.draftProfile.cameraRedirectionEnabled {
                        Picker("摄像头编码", selection: $controller.draftProfile.cameraCodec) {
                            Text("MJPEG（兼容优先）").tag(CameraCodec.mjpeg)
                            Text("H.264（省带宽）").tag(CameraCodec.h264)
                        }
                    }
                    Text("默认关闭。开启后，远端应用可在 PadRDP 位于前台时使用前置摄像头。展开悬浮栏可切换镜头或临时关闭。返回前台后可能需要在 Windows 重新打开相机。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("剪贴板与后台连接") {
                    Picker("文字剪贴板", selection: $controller.draftProfile.clipboardMode) {
                        Text("关闭").tag(ClipboardMode.off)
                        Text("手动收发").tag(ClipboardMode.manual)
                        Text("前台双向自动同步").tag(ClipboardMode.automatic)
                    }
                    if controller.draftProfile.clipboardChannelEnabled {
                        Text("启用后，连接或重连时 Windows 可能清空原剪贴板。仅支持纯文本。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        if controller.draftProfile.clipboardMode == .automatic {
                            Text("复制的文字可能包含密码。返回前台会同步在其他 App 新复制的文字，Windows 复制的文字也会覆盖 iPad 剪贴板。iPadOS 可能询问粘贴权限。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("默认不接管 Windows 剪贴板，仍可通过悬浮栏直接输入文字。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Picker("切到后台", selection: $controller.draftProfile.backgroundConnectionPolicy) {
                        Text("尽量保持，断线后手动连接").tag(BackgroundPolicy.keep)
                        Text("尽量保持，回前台时尝试重连").tag(BackgroundPolicy.resume)
                        Text("立即断开").tag(BackgroundPolicy.disconnect)
                    }
                    Text("离开前台即停用麦克风和摄像头。iPadOS 可能挂起或终止应用。自动重连仅针对已连接会话的网络中断，最多尝试一次。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        controller.connect()
                    } label: {
                        HStack {
                            Spacer()
                            Label("连接远程桌面", systemImage: "play.fill")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.draftProfile.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle(controller.draftProfile.name)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        controller.saveCurrentDraftProfile()
                    } label: {
                        Text("保存配置")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        controller.isShowingRemapSheet = true
                    } label: {
                        Label("蓝牙键盘改键", systemImage: "keyboard")
                    }
                }
            }
        }
    }
}

// MARK: - Active Full-Screen Session Stage & Floating Macro Pill

private struct ActiveSessionView: View {
    @ObservedObject var controller: RemoteSessionController

    var body: some View {
        ZStack(alignment: .top) {
            RemoteSessionStageRepresentable(controller: controller)
                .ignoresSafeArea()

            if case let .connecting(statusText) = controller.phase {
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("取消连接", role: .cancel) {
                        controller.disconnect()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .frame(maxHeight: .infinity)
            }

            FloatingSessionToolbar(controller: controller)
                .padding(10)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }
}

// MARK: - UIKit Bridge

private struct RemoteSessionStageRepresentable: UIViewRepresentable {
    let controller: RemoteSessionController

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black

        let videoView = RemoteDesktopVideoUIView()
        videoView.translatesAutoresizingMaskIntoConstraints = false
        videoView.onAttach = { [weak controller] view in
            controller?.restoreVideoSurface(view)
        }
        videoView.onSurfaceGeometryChange = { [weak controller] pointSize, scale in
            controller?.updateViewerGeometry(pointSize: pointSize, backingScale: scale)
        }

        let inputView = RemoteSessionInputUIView()
        inputView.translatesAutoresizingMaskIntoConstraints = false
        inputView.controller = controller
        inputView.videoView = videoView

        container.addSubview(videoView)
        container.addSubview(inputView)

        NSLayoutConstraint.activate([
            videoView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            videoView.topAnchor.constraint(equalTo: container.topAnchor),
            videoView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            inputView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            inputView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            inputView.topAnchor.constraint(equalTo: container.topAnchor),
            inputView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        controller.videoView = videoView
        controller.inputView = inputView
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        for subview in uiView.subviews {
            if let inputView = subview as? RemoteSessionInputUIView {
                if inputView.controller?.inputView === inputView {
                    inputView.controller?.releaseAllInputs(reason: .focusLost)
                }
                inputView.controller = nil
            } else if let videoView = subview as? RemoteDesktopVideoUIView {
                videoView.clear()
            }
        }
    }
}

// MARK: - Key Remap & Macro Customization Sheet

private struct KeyRemapSettingsSheet: View {
    @ObservedObject var controller: RemoteSessionController
    @Environment(\.dismiss) private var dismiss
    @State private var draft: KeyRemapConfiguration

    init(controller: RemoteSessionController) {
        self.controller = controller
        _draft = State(initialValue: controller.keyRemap)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Command (⌘) 键行为", selection: $draft.commandRole) {
                        ForEach(CommandKeyRole.allCases) { role in
                            Text(role.title).tag(role)
                        }
                    }
                    Picker("Caps Lock 键行为", selection: $draft.capsLockRole) {
                        ForEach(CapsLockKeyRole.allCases) { role in
                            Text(role.title).tag(role)
                        }
                    }
                } header: {
                    Text("修饰键与高频改键")
                } footer: {
                    Text("左 Shift (0x2A) 与右 Shift (0x36) 始终保持独立扫描码无缓冲直通，100% 匹配 Windows 小狼毫 / 雾凇拼音原生按键时序。")
                }

                KeyMappingSection(mappings: $draft.mappings)

                Section("绕开 iPadOS 系统快捷键拦截") {
                    Toggle("Option + Tab 发送 Windows Alt + Tab（切窗口）", isOn: $draft.optionTabSendsAltTab)
                    Toggle("Option + ` 发送 Windows Win + Tab（任务视图）", isOn: $draft.optionGraveSendsWinTab)
                }

                Section("长按连发（Typematic Repeat）") {
                    Picker("连发速度", selection: $draft.repeatPreset) {
                        ForEach(KeyRepeatPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                }

                Section("顶部悬浮栏快捷宏按钮") {
                    ForEach(QuickMacroAction.allCases) { action in
                        Toggle(action.label, isOn: Binding(
                            get: { draft.toolbarMacros.contains(action) },
                            set: { enabled in
                                if enabled {
                                    if !draft.toolbarMacros.contains(action) {
                                        draft.toolbarMacros.append(action)
                                    }
                                } else {
                                    draft.toolbarMacros.removeAll { $0 == action }
                                }
                            }
                        ))
                    }
                }
            }
            .navigationTitle("蓝牙键盘与快捷宏设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存生效") {
                        controller.updateKeyRemap(draft)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Non-Destructive Text / FlowVoice Paste Sheet

private struct SafeTextPasteSheet: View {
    @ObservedObject var controller: RemoteSessionController
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var clipboard: SessionClipboard
    @State private var textToType = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PasteButton(payloadType: String.self) { values in
                        textToType = values.joined(separator: "\n")
                    }
                    TextEditor(text: $textToType)
                        .frame(minHeight: 140)
                } header: {
                    Text("直接注入文字到远端当前光标处（不污染 Windows 剪贴板）")
                } footer: {
                    Text("适合配合 iPad 语音听写或跨 App 复制长句，直接逐字符打入远端窗口，不会清空 Windows 剪贴板。")
                }

                Section {
                    Button {
                        let payload = textToType
                        dismiss()
                        controller.sendUnicodeString(payload)
                    } label: {
                        Label("发送到远端光标处", systemImage: "paperplane.fill")
                    }
                    .disabled(textToType.isEmpty)
                }

                if controller.draftProfile.clipboardChannelEnabled {
                    Section("双向文字剪贴板") {
                        Text(clipboard.status)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button {
                            clipboard.push(textToType)
                        } label: {
                            Label("将上方文字复制到 Windows", systemImage: "arrow.up.doc.on.clipboard")
                        }
                        .disabled(!clipboard.ready || textToType.isEmpty)
                        if controller.draftProfile.clipboardMode == .manual {
                            Button {
                                clipboard.pull()
                            } label: {
                                Label("将 Windows 文字复制到 iPad", systemImage: "arrow.down.doc.on.clipboard")
                            }
                            .disabled(!clipboard.ready)
                        }
                    }
                }
            }
            .onDisappear { clipboard.cancelPull() }
            .navigationTitle("文字与剪贴板工具")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Pre-Credential TOFU Certificate Verification Sheet

private struct CertificateTrustSheet: View {
    let prompt: CertificatePromptState
    let onTrust: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if prompt.refusal == .changed {
                        Label("警告：服务器 TLS 证书指纹发生变化！连接已在发送密码前紧急中止，请核实是否重装过系统或存在中间人拦截。", systemImage: "shield.slash.fill")
                            .foregroundStyle(.red)
                    } else {
                        Label("首次连接自签名 RDP 主机：连接已在发送密码前暂停，核对指纹后点击信任即可继续。", systemImage: "lock.trianglebadge.exclamationmark.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section("证书详情") {
                    LabeledContent("主机", value: "\(prompt.host):\(prompt.port)")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("SHA-256 指纹")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(prompt.sha256)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                    ForEach(prompt.warnings, id: \.self) { warning in
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button(role: prompt.refusal == .changed ? .destructive : nil) {
                        onTrust()
                    } label: {
                        Text(prompt.refusal == .changed ? "确认替换旧指纹并重连" : "信任此证书并连接")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle("服务器证书校验")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("拒绝并断开") { onCancel() }
                }
            }
        }
    }
}
