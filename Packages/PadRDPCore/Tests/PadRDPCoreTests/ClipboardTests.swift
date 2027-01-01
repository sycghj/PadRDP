import Foundation
import PadRDPCore
@testable import RDPKit
import RDPKitTesting
import Testing

@Suite("Clipboard ownership")
struct ClipboardTests {
    @Test("Manual pulls expire on cancellation, a newer iPad copy, or loss of focus")
    func manual() {
        var sync = ClipboardSync(mode: .manual)
        sync.setActive(true)
        #expect(!sync.needsLocalRead(changeCount: 1))
        sync.beginPull(number: 2, changeCount: 1)
        #expect(sync.acceptRemote(number: 1, changeCount: 1) == false)
        #expect(sync.acceptRemote(number: 2, changeCount: 1) == true)
        #expect(sync.acceptRemote(number: 3, changeCount: 1) == false)
        sync.beginPull(number: 3, changeCount: 1)
        #expect(sync.acceptRemote(number: 3, changeCount: 2) == false)
        sync.beginPull(number: 4, changeCount: 2)
        sync.setActive(false)
        sync.setActive(true)
        #expect(sync.acceptRemote(number: 4, changeCount: 2) == false)
        sync.beginPull(number: 5, changeCount: 2)
        sync.cancelPull()
        #expect(sync.acceptRemote(number: 5, changeCount: 2) == false)
        var disabled = ClipboardSync(mode: .off)
        disabled.setActive(true)
        disabled.beginPull(number: 1, changeCount: 1)
        #expect(disabled.acceptRemote(number: 1, changeCount: 1) == false)
        #expect(!disabled.automaticallyFetches)
    }

    @Test("No initial publish, background paste, repeated publish or delayed UIKit echo")
    func automatic() {
        var sync = ClipboardSync(mode: .automatic, changeCount: 5)
        sync.setActive(true)
        #expect(sync.automaticallyFetches)
        #expect(!sync.needsLocalRead(changeCount: 5))
        #expect(sync.acceptRemote(number: 1, changeCount: 5) == true)
        sync.didWrite("文本🙂", changeCount: 5)
        #expect(sync.takeLocalChange("文本🙂", changeCount: 6) == false)
        #expect(sync.takeLocalChange("新文本", changeCount: 7) == true)
        #expect(sync.takeLocalChange("新文本", changeCount: 7) == false)
        sync.setActive(false)
        #expect(!sync.automaticallyFetches)
        #expect(sync.acceptRemote(number: 2, changeCount: 7) == false)
        #expect(!sync.needsLocalRead(changeCount: 8))
        sync.setActive(true)
        #expect(sync.acceptRemote(number: 3, changeCount: 8) == false)
        #expect(sync.takeLocalChange("切换应用", changeCount: 8) == true)
        #expect(sync.takeLocalChange(nil, changeCount: 9) == false)
        #expect(sync.takeLocalChange("", changeCount: 10) == false)
        #expect(!ClipboardSync.canShare("a\0b"))
        #expect(ClipboardSync.localText("a\r\nb\nc") == "a\nb\nc")
    }

    @Test("Real cliprdr performs one-shot text requests, repeated pulls and Windows paste")
    func channel() async throws {
        let results = Copies()
        let server = try await RDPClipboardTestServer(
            fetchesRemoteCopies: false,
            onClipboardText: { text, number in results.add(text, number) }
        )
        let channel = server.session
        #expect(channel.requestCurrentUnicodeText() == nil)
        server.copyText("中文🙂")
        await server.settle()
        #expect(results.values.isEmpty)
        let number = try #require(channel.requestCurrentUnicodeText())
        await server.settle()
        #expect(results.values == [number: "中文🙂"])
        #expect(!channel.fetchesRemoteCopies)
        let again = try #require(channel.requestCurrentUnicodeText())
        await server.settle()
        #expect(results.values[again] == "中文🙂")
        #expect(!channel.isCurrentCopy(number))
        server.copyText("later")
        await server.settle()
        #expect(!channel.isCurrentCopy(again))
        #expect(results.values.count == 2)
        channel.publishLocalUnicodeText("文字\n🙂")
        await server.settle()
        #expect(channel.requestCurrentUnicodeText() == nil)
        let pasted = await server.pasteText()
        // The test server decodes CF_UNICODETEXT just like the Apple client.
        #expect(pasted == "文字\n🙂")
        let wire = RDPClipboardFormatDataResponsePDU.unicodeText("A\nB")
        #expect(wire.data == Data([65, 0, 13, 0, 10, 0, 66, 0, 0, 0]))
        await server.endSession()
    }

    @Test("An unsupported list, restart or publish cannot resurrect a stale copy")
    func restart() async throws {
        let results = Copies()
        let server = try await RDPClipboardTestServer(
            fetchesRemoteCopies: false,
            onClipboardText: { text, number in results.add(text, number) }
        )
        let channel = server.session
        server.copyFormats([.init(id: 8, data: Data([0]))])
        await server.settle()
        #expect(channel.requestCurrentUnicodeText() == nil)
        server.copyText("stale")
        await server.settle()
        server.restartClipboard()
        await server.settle()
        #expect(channel.requestCurrentUnicodeText() == nil)
        channel.fetchesRemoteCopies = true
        server.copyText("fresh")
        await server.settle()
        let number = channel.deliveredRemoteCopyNumber
        #expect(results.values == [number: "fresh"])
        #expect(channel.isCurrentCopy(number))
        channel.publishLocalUnicodeText("newer")
        #expect(!channel.isCurrentCopy(number))
        await server.endSession()
    }

    @Test("A response held across a publish cannot overwrite it, and a failed pull can retry")
    func staleReply() async throws {
        let results = Copies()
        let server = try await RDPClipboardTestServer(
            fetchesRemoteCopies: false,
            onClipboardText: { text, number in results.add(text, number) }
        )
        let channel = server.session
        server.copyText("old")
        await server.settle()
        server.isStepping = true
        let stale = try #require(channel.requestCurrentUnicodeText())
        await server.settle()
        #expect(server.heldMessageCount > 0)
        channel.publishLocalUnicodeText("new")
        server.isStepping = false
        await server.settle()
        #expect(!channel.isCurrentCopy(stale))
        #expect(results.values.isEmpty)
        server.copyText("retry")
        await server.settle()
        server.failsFormatDataRequests = true
        let failed = try #require(channel.requestCurrentUnicodeText())
        await server.settle()
        #expect(channel.deliveredRemoteCopyNumber == failed)
        #expect(results.values.isEmpty)
        server.failsFormatDataRequests = false
        let retry = try #require(channel.requestCurrentUnicodeText())
        await server.settle()
        #expect(results.values == [retry: "retry"])
        await server.endSession()
    }

    private final class Copies: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Int: String] = [:]
        var values: [Int: String] { lock.withLock { storage } }

        func add(_ text: String, _ number: Int) {
            lock.withLock { storage[number] = text }
        }
    }
}
