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
                    .ignoresSafeArea()
            } else {
                ConnectionLauncherView(controller: controller)
            }
        }
        .sheet(isPresented: $controller.isShowingRemapSheet, onDismiss: {
            controller.syncInputGate()
            controller.inputView?.requestHardwareFocus()
        }) {
            KeyRemapSettingsSheet(controller: controller)
        }
        .sheet(isPresented: $controller.isShowingPasteSheet, onDismiss: {
            controller.syncInputGate()
            controller.inputView?.requestHardwareFocus()
        }) {
            SafeTextPasteSheet(controller: controller)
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
                if case let .failed(message) = controller.phase {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.subheadline)
                    }
                }

                Section("主机与地址") {
                    LabeledContent("名称") {
                        TextField("例如：主力台式机", text: $controller.draftProfile.name)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("地址 / IP") {
                        TextField("192.168.1.100 或 Tailscale IP", text: $controller.draftProfile.host)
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
                        Text("开源 RDP 协议栈均通过标准 NTLM 认证。若远端 Windows 平时仅用 PIN 登录，首次连接前请在电脑本地终端运行一次：\nrunas /u:MicrosoftAccount\\your_account@outlook.com cmd.exe\n输入一次微软账户密码完成本地哈希缓存后，即可直接连入。")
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
                    Toggle("启用 RDP 剪贴板通道（注意：Win11 建连时会清空远端剪贴板）", isOn: $controller.draftProfile.clipboardChannelEnabled)
                    Toggle("启用远程音频回传", isOn: $controller.draftProfile.audioPlaybackEnabled)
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
                .padding(.top, 10)
                .padding(.horizontal, 12)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }
}

private struct FloatingSessionToolbar: View {
    @ObservedObject var controller: RemoteSessionController

    var body: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    controller.isToolbarExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: controller.isToolbarExpanded ? "chevron.compact.left" : "keyboard")
                    Text(controller.metricsBadgeText)
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)

            if controller.isToolbarExpanded {
                Divider()
                    .frame(height: 18)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(controller.keyRemap.toolbarMacros) { macro in
                            Button(macro.label) {
                                controller.triggerMacro(macro)
                            }
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.14), in: Capsule())
                        }

                        Button {
                            controller.isShowingPasteSheet = true
                        } label: {
                            Label("发送文字", systemImage: "doc.on.clipboard")
                                .font(.caption)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.blue.opacity(0.28), in: Capsule())
                        }

                        Button {
                            controller.toggleSoftwareKeyboard()
                        } label: {
                            Image(systemName: controller.isSoftwareKeyboardActive ? "keyboard.chevron.compact.down" : "keyboard.badge.ellipsis")
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    controller.isSoftwareKeyboardActive ? Color.green.opacity(0.35) : Color.white.opacity(0.14),
                                    in: Capsule()
                                )
                        }

                        Button {
                            controller.requestFitScreenResizeNow()
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }

                        Button {
                            controller.isShowingRemapSheet = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }

                        Button(role: .destructive) {
                            controller.disconnect()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                        }
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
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
                inputView.controller?.releaseAllInputs(reason: .focusLost)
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
    @State private var textToType: String = UIPasteboard.general.string ?? ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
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

                    if controller.draftProfile.clipboardChannelEnabled {
                        Button {
                            UIPasteboard.general.string = textToType
                            controller.pushLocalClipboardToRemoteChannel()
                            dismiss()
                        } label: {
                            Label("同步到 Windows 剪贴板", systemImage: "arrow.up.doc.on.clipboard")
                        }

                        Button {
                            controller.pullRemoteClipboardOnce()
                            dismiss()
                        } label: {
                            Label("拉取 Windows 当前剪贴板到 iPad", systemImage: "arrow.down.doc.on.clipboard")
                        }
                    }
                }
            }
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
