import Foundation
import RDPKit

/// Keep user guidance separate from diagnostic identifiers. The graphics stage
/// spans the entire desktop session and does not diagnose a graphics failure.
public struct ConnectionNotice: Equatable, Sendable {
    public let reason: String
    public let suggestion: String
    public let details: String
    public let informational: Bool
    public let transient: Bool

    private typealias Guidance = (String, String)
    private static let retry = "确认远程电脑可用后重新连接。"
    private static let display = "请先重连。若反复出现，可尝试固定分辨率，并请管理员检查 Windows 显示驱动和远程桌面事件日志。"
    private static let credentials = "请核对用户名、域和 Windows 登录密码，不能使用 PIN。"
    private static let access = "请管理员检查账户状态、远程桌面用户组和远程登录权限。"
    private static let network = "请检查 iPad 网络、VPN 和主机在线状态，然后重连。"

    public static let backgroundDisconnect = ConnectionNotice(
        ("已按设置在进入后台时断开连接", "需要继续使用时，请重新连接。"), informational: true
    )

    private init(_ guidance: Guidance, details: String = "", informational: Bool = false, transient: Bool = false) {
        (reason, suggestion) = guidance
        self.details = details
        self.informational = informational
        self.transient = transient
    }

    public init(validation error: Error) {
        let message: Guidance
        switch error {
        case RDPConnectionValidationError.invalidPort:
            message = ("端口无效", "请输入 1 到 65535 之间的远程桌面端口。")
        case RDPConnectionValidationError.missingHost:
            message = ("缺少远程电脑地址", "请输入主机名或 IP 地址。")
        case RDPCredentialValidationError.missingUsernameOrPassword:
            message = ("用户名或密码未填写完整", Self.credentials)
        case let error as RDPCredentialValidationError:
            message = ("登录信息过长", "请缩短用户名、域或密码后再试。")
            self.init(message, details: error.description)
            return
        default:
            message = ("连接配置无效", "请检查地址、端口和显示设置。")
        }
        self.init(message, details: String(describing: error))
    }

    public init?(report: RDPConnectionReport) {
        guard report.failure != .cancelled else { return nil }
        var termination = report.remoteTermination
        if case let .serverTermination(reason) = report.failure, termination?.errorInfo == nil {
            termination = reason
        }
        var lines = ["阶段  \(report.stage)"]
        let info = termination?.errorInfo ?? 0
        if info != 0 {
            lines.append("\(termination?.errorInfoName ?? "ErrorInfo")  \(Self.hex(info))（\(info)）")
        }
        if let mcs = termination?.disconnectReason {
            lines.append("MCS  \(termination?.disconnectReasonName ?? "")（\(mcs)）")
        }
        switch report.failure {
        case .credSSP(let status): lines.append("CredSSP  \(status)")
        case .negotiation(let code): lines.append("RDP_NEG_FAILURE  \(code)")
        case .rdSTLS(let result): lines.append("RDSTLS  \(result)")
        case .licensing(let code): lines.append("Licensing  \(Self.hex(code))")
        case .connect(let error):
            if let number = error.errno { lines.append("errno  \(number)") }
        default: break
        }
        if let raw = report.error, !raw.isEmpty { lines.append(String(raw.prefix(512))) }
        let details = lines.joined(separator: "\n")

        if info != 0, let termination {
            self.init(Self.server(info, termination), details: details, informational: termination.isNormalEnd)
        } else if termination?.disconnectReason != nil {
            self.init(("远程电脑结束了连接，未提供具体原因", Self.retry), details: details, informational: true)
        } else if let failure = report.failure {
            let transient = failure == .connectionLost || failure == .connectionClosed || failure == .timedOut
            self.init(Self.guidance(failure), details: details, transient: transient)
        } else {
            self.init(("远程连接已关闭，未收到原因代码", Self.retry), details: details, informational: true)
        }
    }

    private static func hex(_ code: UInt32) -> String { String(format: "0x%08X", code) }

    // [MS-RDPBCGR] 2.2.5.1.1. Use the numeric Set Error Info, including
    // normal ends where RDPKit deliberately returns a successful report.
    private static func server(_ code: UInt32, _ termination: RDPRemoteTermination) -> Guidance {
        switch code {
        case 1: return ("管理员已断开此会话", retry)
        case 2: return ("管理员已强制注销此会话", "请确认账户可用后重新登录。")
        case 3: return ("会话空闲时间已达到主机限制", "请重新连接，需要延长空闲时间时请联系管理员。")
        case 4: return ("会话使用时长已达到主机限制", "请重新连接，或请管理员检查活动会话时限。")
        case 5: return ("另一个连接已接管会话", "确认其他设备已停止使用后再重连。")
        case 6: return ("远程电脑内存不足", "请在远端释放内存后重连。")
        case 7: return ("远程电脑拒绝了连接", access)
        case 9: return ("账户没有远程登录权限", access)
        case 10: return ("主机要求每次登录都重新输入凭据", "请关闭保存密码，重新输入密码后连接。")
        case 11: return ("远程会话内的工具已断开连接", retry)
        case 12: return ("已在远程电脑上注销", "需要继续使用时请重新登录。")
        case 0x0F: return ("远程会话的显示驱动启动超时", display)
        case 0x10: return ("远程桌面窗口管理器意外退出", display)
        case 0x11: return ("远程会话的显示驱动未能完成启动", display)
        case 0x12: return ("显示驱动已启动，但远程桌面无法使用它", display)
        case 0x17: return ("远程电脑的登录进程意外退出", retry)
        case 0x18: return ("远程会话的系统进程意外退出", retry)
        case 0x19: return ("远程电脑正在关机", "等待电脑重新开机后再连接。")
        case 0x1A: return ("远程电脑正在重启", "等待启动完成后再连接。")
        case 0x100...0x10A: return ("远程桌面授权失败", "请管理员检查许可证服务器和可用的客户端许可证。")
        case 0x112D: return ("主机不支持所选图形模式", "尝试切换图形编解码设置后重连。")
        case 0x112E: return ("远端图形系统重置失败", display)
        case 0x112F: return ("远端图形系统无法继续编码画面", display)
        case 0x1129, 0x1134...0x1136: return ("远程电脑拒绝了显示器布局", "请改用固定分辨率后重新连接。")
        default:
            if termination.errorInfoName?.hasPrefix("ERRINFO_0x") == false {
                switch termination.category {
                case .serverError: return ("远程桌面连接代理无法完成请求", "请管理员检查目标主机和连接代理状态。")
                case .protocolError: return ("远程电脑报告了 RDP 协议错误", "请尝试更新客户端，并将技术详情提供给管理员。")
                default: break
                }
            }
            return ("远程电脑报告了未知原因 \(hex(code))", "请保留技术详情，并核对远程桌面事件日志。")
        }
    }

    private static func guidance(_ failure: RDPConnectionFailure) -> Guidance {
        switch failure {
        case .addressResolution: return ("找不到主机名", "请检查主机名、DNS 或 VPN，也可以尝试 IP 地址。")
        case .connect(let error):
            switch error.category {
            case .refused: return ("远程端口拒绝连接", "请检查端口、远程桌面开关和主机防火墙。")
            case .notPermitted, .hostUnreachable: return ("无法访问远程电脑", "请检查主机地址、网络及 iPad 设置中的本地网络权限。")
            case .timedOut: return ("连接远程电脑超时", network)
            default: return ("无法建立网络连接", network)
            }
        case .credentialsRequired: return ("远程电脑要求先登录", credentials)
        case .credSSP(let status):
            switch status {
            case .noSuchUser, .wrongPassword, .logonFailure: return ("Windows 登录验证失败", credentials)
            case .accountLockedOut: return ("账户已被锁定", "请等待解锁或联系管理员，暂时不要重复尝试。")
            case .passwordExpired, .passwordMustChange: return ("需要更新 Windows 密码", "请先在 Windows 更改密码，再使用新密码登录。")
            case .accountDisabled: return ("账户已被禁用", access)
            case .accountExpired: return ("账户已过期", access)
            case .invalidLogonHours: return ("当前时段不允许登录", "请在允许的时段重试。")
            case .logonTypeNotGranted, .accessDenied, .accountRestriction, .invalidWorkstation:
                return ("账户受到登录限制", access)
            default: return ("网络级身份验证失败", "请核对登录信息，并请管理员查看 Windows 登录事件。")
            }
        case .credSSPClosedAfterCredentials: return ("主机在验证登录信息时关闭了连接", credentials)
        case .earlyUserAuthorizationDenied, .rdSTLS: return ("远程电脑未授权登录", access)
        case .negotiation(.hybridRequiredByServer): return ("主机要求网络级身份验证", credentials)
        case .negotiation, .unsupportedSecurityProtocol, .legacyCredSSPVersion:
            return ("无法协商远程桌面安全协议", "请更新远程系统，并请管理员核对 TLS 和网络级身份验证设置。")
        case .tls, .tlsKeyUsageIncorrect: return ("无法建立 TLS 安全连接", "请检查系统时间和远程桌面证书。")
        case .licensing: return ("远程桌面许可证验证失败", "请联系管理员检查授权配置。")
        case .connectionLost: return ("与远程电脑的网络连接中断", network)
        case .connectionClosed, .serverTermination: return ("远程电脑关闭了连接", retry)
        case .timedOut: return ("等待远程电脑响应超时", network)
        case .noConnectionConfirm: return ("未收到远程桌面连接确认", "请确认该地址和端口提供远程桌面服务。")
        case .noFramePresented, .graphicsFrameHandler: return ("未能显示远程画面", display)
        case .protocolViolation: return ("远程桌面协议响应异常", "请检查主机兼容性并保留技术详情。")
        case .invalidConfiguration: return ("连接配置无效", "请检查登录信息和显示设置。")
        case .serverRedirectionHandler: return ("无法转到指定的远程主机", retry)
        case .remoteAppNotSupported, .remoteAppLaunch: return ("无法启动远程应用", "请检查远程应用发布设置。")
        case .clientFailure, .cancelled: return ("客户端无法完成连接", "请重新打开 PadRDP 后再试。")
        }
    }
}
