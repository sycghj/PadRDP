import PadRDPCore
import SwiftUI
import UIKit

struct FloatingSessionToolbar: View {
    private enum Mode { case expanded, badge, grip }
    @ObservedObject var controller: RemoteSessionController
    @ObservedObject private var microphone: SessionMicrophone
    @ObservedObject private var camera: SessionCamera
    @Environment(\.openURL) private var openURL

    init(controller: RemoteSessionController) {
        self.controller = controller
        self.microphone = controller.microphone
        self.camera = controller.camera
    }

    @State private var mode = Mode.badge
    @State private var placement = SessionToolbarPlacement()
    @GestureState private var translation: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.size
            let size = barSize(in: area)
            let center = placement.moved(by: translation, in: area, bar: size).center(in: area, bar: size)
            HStack(spacing: 0) {
                handle(area: area, size: size)
                if mode == .badge {
                    Button {
                        mode = .grip
                    } label: {
                        Image(systemName: "minus")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("缩成小把手")
                } else if mode == .expanded {
                    controls
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .frame(width: size.width, height: size.height)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
            .position(center)
        }
    }

    private func barSize(in area: CGSize) -> CGSize {
        let width: CGFloat = switch mode {
        case .expanded: min(area.width, 950)
        case .badge: min(area.width, 300)
        case .grip: min(area.width, 44)
        }
        return CGSize(width: max(0, width), height: 44)
    }

    private func toggle() {
        mode = mode == .expanded ? .badge : .expanded
    }

    private func handle(area: CGSize, size: CGSize) -> some View {
        let drag = DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($translation) { value, state, _ in state = value.translation }
            .onEnded { value in
                placement = placement.moved(by: value.translation, in: area, bar: size)
            }
        return HStack(spacing: 6) {
            if camera.capturing {
                HStack(spacing: 2) {
                    Image(systemName: "video.fill").foregroundStyle(.green)
                    if microphone.status == .recording {
                        Image(systemName: "mic.fill").foregroundStyle(.orange)
                    }
                }.font(.caption)
            } else if microphone.status == .recording {
                Image(systemName: "mic.fill").foregroundStyle(.orange)
            } else {
                Image(systemName: mode == .expanded ? "chevron.compact.left" : "keyboard")
            }
            if mode == .badge {
                Text(controller.metricsBadgeText)
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(width: mode == .badge ? max(0, size.width - 44) : 44, height: 44)
        .contentShape(Rectangle())
        .gesture(drag.exclusively(before: TapGesture().onEnded { _ in toggle() }))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode == .expanded ? "折叠连接栏" : "展开连接栏")
        .accessibilityValue(controller.metricsBadgeText + "，" + microphone.status.title + "，" + camera.status.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
    }

    @ViewBuilder private var cameraControls: some View {
        if camera.status != .disabled {
            Button {
                if camera.status == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                } else {
                    camera.toggle()
                    controller.restoreHardwareFocus()
                }
            } label: {
                Label(camera.status.title, systemImage: camera.capturing ? "video.fill" :
                    (camera.status == .ready ? "video" : "video.slash"))
                    .font(.caption)
                    .foregroundStyle(camera.capturing ? Color.green : Color.white)
                    .padding(.horizontal, 9)
                    .frame(height: 44)
            }
            if camera.capturing || camera.status == .ready || camera.status == .failed {
                Button {
                    camera.flip()
                    controller.restoreHardwareFocus()
                } label: {
                    Label(camera.front ? "切到后置" : "切到前置", systemImage: "camera.rotate")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .frame(height: 44)
                }
            }
        }
    }

    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                cameraControls
                if microphone.status != .disabled {
                    Button {
                        if microphone.status == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        } else {
                            microphone.toggle()
                            controller.restoreHardwareFocus()
                        }
                    } label: {
                        Label(microphone.status.title, systemImage: microphone.status == .recording ? "mic.fill" :
                            (microphone.status == .waiting ? "mic" : "mic.slash"))
                            .font(.caption)
                            .foregroundStyle(microphone.status == .recording ? Color.orange : Color.white)
                            .padding(.horizontal, 9)
                            .frame(height: 44)
                    }
                }
                Button {
                    controller.refreshDesktop()
                } label: {
                    Label("刷新画面", systemImage: "arrow.clockwise")
                        .font(.caption)
                        .padding(.horizontal, 9)
                        .frame(height: 44)
                }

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
