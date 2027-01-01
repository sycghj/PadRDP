import Combine
import PadRDPCore
import RDPKit
import UIKit

@MainActor
final class SessionClipboard: ObservableObject {
    @Published private(set) var status = ""
    @Published private(set) var ready = false
    private var channel: RDPClipboardSession?
    private var sync = ClipboardSync(mode: .off)
    private var pullTimeout: Task<Void, Never>?
    private var observation: Task<Void, Never>?

    func begin(_ mode: ClipboardMode) {
        sync = ClipboardSync(mode: mode, changeCount: mode == .automatic ? UIPasteboard.general.changeCount : nil)
        status = mode == .off ? "剪贴板通道已关闭" : "等待 Windows 剪贴板通道，请确认主机允许重定向。"
    }

    func opened(_ session: RDPClipboardSession) {
        guard sync.mode != .off else { return }
        stopTransfers()
        channel = session
        ready = true
        resumeTransfers()
    }

    func setForeground(_ foreground: Bool) {
        guard sync.active != foreground else { return }
        sync.setActive(foreground)
        if sync.active {
            resumeTransfers()
        } else {
            stopTransfers()
        }
    }

    func end() {
        stopTransfers()
        channel = nil
        ready = false
        sync = ClipboardSync(mode: .off)
        status = ""
    }

    private func stopTransfers() {
        observation?.cancel()
        observation = nil
        cancelPull()
        channel?.fetchesRemoteCopies = false
    }

    private func resumeTransfers() {
        guard sync.active, let channel else { return }
        status = "手动同步已就绪，请先在 Windows 复制文字。"
        guard sync.automaticallyFetches else { return }
        status = "正在自动同步前台文字"
        // A copy made in another app while suspended takes precedence.
        checkLocalChange()
        guard sync.automaticallyFetches else { return }
        channel.fetchesRemoteCopies = true
        // Other processes need not post a notification in this process.
        observation = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.checkLocalChange()
            }
        }
    }

    private func checkLocalChange() {
        guard sync.automaticallyFetches, let channel else { return }
        let board = UIPasteboard.general
        let count = board.changeCount
        guard sync.needsLocalRead(changeCount: count) else { return }
        let text = board.hasStrings ? board.string : nil
        guard board.changeCount == count else { return }
        if sync.takeLocalChange(text, changeCount: count), let text {
            channel.publishLocalUnicodeText(text)
            status = "已向 Windows 提供 iPad 文字"
        } else if text == nil || text?.isEmpty == true {
            status = "未读取到文字，请检查粘贴权限或使用手动发送。"
        }
    }

    func push(_ text: String) {
        guard sync.active, let channel else { return }
        guard ClipboardSync.canShare(text) else {
            status = "请输入非空文字，避免空字符或过长的内容。"
            return
        }
        cancelPull()
        channel.publishLocalUnicodeText(text)
        status = "已提供文字，请在 Windows 中粘贴。"
    }

    func pull() {
        guard sync.active, sync.mode == .manual, let channel else { return }
        cancelPull()
        guard let number = channel.requestCurrentUnicodeText() else {
            status = "没有可拉取的文字。请在 Windows 重新复制纯文本后再试。"
            return
        }
        sync.beginPull(number: number, changeCount: UIPasteboard.general.changeCount)
        status = "正在读取 Windows 剪贴板…"
        pullTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, self.sync.pendingPull == number else { return }
            self.cancelPull()
            self.status = "剪贴板已变化或请求超时，请重新复制后再试。"
        }
    }

    func cancelPull() {
        pullTimeout?.cancel()
        pullTimeout = nil
        sync.cancelPull()
    }

    func received(_ text: String?, number: Int) {
        guard sync.active, let channel, channel.isCurrentCopy(number) else { return }
        let board = UIPasteboard.general
        let manual = sync.pendingPull != nil
        guard sync.acceptRemote(number: number, changeCount: board.changeCount) else {
            if manual {
                cancelPull()
                status = "iPad 剪贴板已变化，已保留较新的内容。"
            }
            checkLocalChange()
            return
        }
        cancelPull()
        guard let text, ClipboardSync.canShare(text) else {
            status = "Windows 未提供可用的纯文本，已保留 iPad 剪贴板。"
            return
        }
        // RDPKit has already converted CF_UNICODETEXT line endings.
        board.string = text
        sync.didWrite(text, changeCount: board.changeCount)
        status = "Windows 文字已复制到 iPad"
    }
}
