import Foundation
import PadRDPCore
@testable import RDPKit
import Testing

@Suite("Connection reasons")
struct ConnectionNoticeTests {
    private func report(
        info: UInt32? = nil, mcs: UInt8? = nil, failure: RDPConnectionFailure? = nil
    ) -> RDPConnectionReport {
        RDPConnectionReport(
            status: failure == nil ? "success" : "failure", stage: RDPConnectionStage.graphics.rawValue,
            target: "desktop.example.invalid", passwordConfigured: false, requestedProtocols: [], requestHex: "",
            rdpRemoteTerminationErrorInfo: info, rdpRemoteTerminationDisconnectReason: mcs,
            warnings: [], failure: failure
        )
    }

    @Test("Wire value 17 is 0x11, not 0x17 or an inferred graphics-stage fault")
    func displayDriver() throws {
        let data = Data([22, 0, 0x17, 0, 0, 0, 1, 0, 0, 0, 0, 1, 8, 0, 0x2F, 0, 0, 0, 17, 0, 0, 0])
        let packet = MCSSendDataIndicationPDU(initiator: 1, channelID: 1, userData: data)
        let code = try #require(try RDPShareDataPDU.parseIfPresent(from: packet)?.errorInfo)
        #expect(code == 0x11)
        let end = RDPRemoteTermination(errorInfo: code)
        #expect(end.errorInfoName == "ERRINFO_CLOSE_STACK_ON_DRIVER_FAILURE")
        let notice = try #require(ConnectionNotice(report: report(info: code, mcs: 3, failure: .connectionLost)))
        #expect(notice.reason.contains("显示驱动未能完成启动"))
        #expect(notice.details.contains("0x00000011（17）"))
        #expect(notice.details.contains("ERRINFO_CLOSE_STACK_ON_DRIVER_FAILURE"))
        #expect(notice.details.contains("rn-user-requested"))
        #expect(!notice.transient)
        #expect(!notice.informational)
        let secondary = report(failure: .serverTermination(termination: end))
        #expect(ConnectionNotice(report: secondary)?.reason == notice.reason)
    }

    @Test("Server failures and normal ends keep distinct meanings")
    func reasons() throws {
        for (code, expected): (UInt32, String) in [
            (3, "空闲"), (4, "使用时长"), (5, "接管"), (9, "权限"), (12, "注销"),
            (0x0F, "启动超时"), (0x10, "窗口管理器"), (0x12, "已启动"), (0x17, "登录进程"),
            (0x19, "关机"), (0x1A, "重启"), (0x101, "授权"), (0x112E, "重置"),
            (0x112F, "编码"), (0x1135, "布局"), (0xFFEE, "未知")
        ] {
            let notice = try #require(ConnectionNotice(report: report(info: code)))
            #expect(notice.reason.contains(expected))
            #expect(!notice.suggestion.isEmpty)
            #expect(!notice.transient)
        }
        #expect(ConnectionNotice(report: report(info: 5))?.informational == true)
        #expect(ConnectionNotice(report: report(mcs: 3))?.details.contains("MCS") == true)
        #expect(ConnectionNotice(report: report(info: 0))?.details.contains("ERRINFO") == false)
    }

    @Test("Socket and login errors stay separate from Set Error Info")
    func failure() throws {
        let auth = try #require(ConnectionNotice(report: report(failure: .credSSP(status: .accountLockedOut))))
        #expect(auth.reason.contains("锁定"))
        #expect(auth.details.contains("STATUS_ACCOUNT_LOCKED_OUT"))
        #expect(!auth.transient)
        let denied = report(failure: .negotiation(code: .hybridRequiredByServer))
        #expect(ConnectionNotice(report: denied)?.reason.contains("网络级") == true)
        let lost = try #require(ConnectionNotice(report: report(info: 0, failure: .connectionLost)))
        #expect(lost.transient)
        #expect(!lost.reason.contains("图形"))
        #expect(ConnectionNotice(report: report(failure: .cancelled)) == nil)
        #expect(ConnectionNotice(validation: RDPConnectionValidationError.invalidPort).reason.contains("端口"))
        #expect(ConnectionNotice(validation: RDPCredentialValidationError.missingUsernameOrPassword).reason.contains("密码"))
    }
}
