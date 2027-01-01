import CoreGraphics
import Foundation
import RDPKit
import Security

/// Resolution & DPI presets tuned for 11-inch iPad Pro (M1, 2388x1668 physical / 1194x834pt @2x).
public enum DisplayResolutionPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case autoRetina
    case balanced150
    case fullHD1080p
    case logical100

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .autoRetina:
            "原生 Retina 自适应（2388×1668 @ 200%，跟随窗口/分屏）"
        case .balanced150:
            "黄金阅读比例（1790×1250 @ 150%，iPad 11 寸大空间）"
        case .fullHD1080p:
            "标准 1080p（1920×1080 @ 125%）"
        case .logical100:
            "逻辑点 1:1（1194×834 @ 100%，省带宽）"
        }
    }

    public var followsViewSize: Bool {
        self == .autoRetina
    }

    public func makeDisplayRequest(viewerPointSize: CGSize, backingScaleFactor: CGFloat) -> RDPDisplayRequest {
        switch self {
        case .autoRetina:
            if viewerPointSize.width >= 320, viewerPointSize.height >= 240 {
                return RDPDisplayRequest(
                    pointSize: viewerPointSize,
                    backingScaleFactor: max(1, backingScaleFactor)
                )
            }
            return RDPDisplayRequest(
                width: 2388,
                height: 1668,
                scaleFactors: RDPDisplayScaleFactors(desktopScaleFactor: 200, deviceScaleFactor: 180)
            )
        case .balanced150:
            return RDPDisplayRequest(
                width: 1790,
                height: 1250,
                scaleFactors: RDPDisplayScaleFactors(desktopScaleFactor: 150, deviceScaleFactor: 140)
            )
        case .fullHD1080p:
            return RDPDisplayRequest(
                width: 1920,
                height: 1080,
                scaleFactors: RDPDisplayScaleFactors(desktopScaleFactor: 125, deviceScaleFactor: 140)
            )
        case .logical100:
            return RDPDisplayRequest(
                width: 1194,
                height: 834,
                scaleFactors: RDPDisplayScaleFactors(desktopScaleFactor: 100, deviceScaleFactor: 100)
            )
        }
    }
}

public struct ConnectionProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: UInt16
    public var username: String
    public var domain: String
    public var resolutionPreset: DisplayResolutionPreset
    public var graphicsProfile: RDPGraphicsCapabilityProfile
    // Keep the original JSON key for old installs. Missing keys never grant clipboard access.
    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, username, domain, resolutionPreset, graphicsProfile
        case clipboardEnabled = "clipboardChannelEnabled"
        case automaticClipboard, backgroundPolicy, audioPlaybackEnabled
        case microphoneEnabled, cameraEnabled, preferredCameraCodec
    }
    private var clipboardEnabled: Bool?
    private var automaticClipboard: Bool?
    private var backgroundPolicy: BackgroundPolicy?
    public var clipboardChannelEnabled: Bool {
        get { clipboardEnabled == true }
        set {
            clipboardEnabled = newValue
            if !newValue { automaticClipboard = nil }
        }
    }
    public var clipboardMode: ClipboardMode {
        get {
            guard clipboardChannelEnabled else { return .off }
            return automaticClipboard == true ? .automatic : .manual
        }
        set {
            clipboardChannelEnabled = newValue != .off
            automaticClipboard = newValue == .automatic ? true : nil
        }
    }
    public var backgroundConnectionPolicy: BackgroundPolicy {
        get { backgroundPolicy ?? .keep }
        set { backgroundPolicy = newValue == .keep ? nil : newValue }
    }
    public var audioPlaybackEnabled: Bool
    // Optional storage lets Codable read v1 profiles without losing their IDs/Keychain links.
    private var microphoneEnabled: Bool?
    private var cameraEnabled: Bool?
    private var preferredCameraCodec: CameraCodec?
    public var cameraCodec: CameraCodec {
        get { preferredCameraCodec ?? .mjpeg }
        set { preferredCameraCodec = newValue == .mjpeg ? nil : newValue }
    }
    public var cameraRedirectionEnabled: Bool {
        get { cameraEnabled == true }
        set { cameraEnabled = newValue ? true : nil }
    }
    public var microphoneRedirectionEnabled: Bool {
        get { microphoneEnabled == true }
        set { microphoneEnabled = newValue ? true : nil }
    }

    public init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: UInt16 = 3389,
        username: String = "",
        domain: String = "",
        resolutionPreset: DisplayResolutionPreset = .autoRetina,
        graphicsProfile: RDPGraphicsCapabilityProfile = .automatic,
        clipboardChannelEnabled: Bool = false,
        audioPlaybackEnabled: Bool = false,
        microphoneRedirectionEnabled: Bool = false,
        cameraRedirectionEnabled: Bool = false
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.domain = domain
        self.resolutionPreset = resolutionPreset
        self.graphicsProfile = graphicsProfile
        self.clipboardEnabled = clipboardChannelEnabled
        self.audioPlaybackEnabled = audioPlaybackEnabled
        self.microphoneRedirectionEnabled = microphoneRedirectionEnabled
        self.cameraRedirectionEnabled = cameraRedirectionEnabled
    }

    public var identity: RDPConnectionIdentity {
        RDPConnectionIdentity(
            host: host,
            port: port,
            username: username,
            domain: domain.isEmpty ? nil : domain
        )
    }

    public var subtitle: String {
        let userPrefix = username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "\(username)@"
        return "\(userPrefix)\(host):\(port)"
    }

    public static let starterProfiles: [ConnectionProfile] = [
        ConnectionProfile(
            name: "主力 Windows (局域网)",
            host: "desktop.example.invalid",
            port: 3389,
            username: "",
            domain: "",
            resolutionPreset: .autoRetina,
            graphicsProfile: .automatic,
            clipboardChannelEnabled: false,
            audioPlaybackEnabled: false
        ),
        ConnectionProfile(
            name: "主力 Windows (Tailscale)",
            host: "desktop-vpn.example.invalid",
            port: 3389,
            username: "",
            domain: "",
            resolutionPreset: .balanced150,
            graphicsProfile: .automatic,
            clipboardChannelEnabled: false,
            audioPlaybackEnabled: false
        ),
    ]
}

public struct ConnectionProfileStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let profilesKey = "padrdp.connection-profiles.v1"
    private let selectedIDKey = "padrdp.selected-profile-id.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func loadProfiles() -> [ConnectionProfile] {
        guard let data = defaults.data(forKey: profilesKey),
              let profiles = try? JSONDecoder().decode([ConnectionProfile].self, from: data),
              !profiles.isEmpty
        else {
            return ConnectionProfile.starterProfiles
        }
        return profiles
    }

    public func saveProfiles(_ profiles: [ConnectionProfile]) {
        guard let data = try? JSONEncoder().encode(profiles) else {
            return
        }
        defaults.set(data, forKey: profilesKey)
    }

    public func loadSelectedProfileID() -> UUID? {
        defaults.string(forKey: selectedIDKey).flatMap(UUID.init(uuidString:))
    }

    public func saveSelectedProfileID(_ id: UUID?) {
        defaults.set(id?.uuidString, forKey: selectedIDKey)
    }
}

/// Trust-on-first-use (TOFU) TLS certificate store backed by `RDPKit`'s `RDPTrustedServerCertificates`.
/// Blocks credential transmission on untrusted or unexpectedly changed server certificates.
public struct TrustedServerCertificateStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey = "padrdp.trusted-certificates.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func refusal(
        of certificate: RDPServerCertificateInfo,
        port: UInt16,
        acceptsUntrusted: Bool = false
    ) -> RDPServerCertificateRefusal? {
        trustedSet().refusal(of: certificate, port: port, acceptsUntrusted: acceptsUntrusted)
    }

    public func isTrusted(host: String, port: UInt16, sha256: String?) -> Bool {
        trustedSet().isTrusted(host: host, port: port, sha256: sha256)
    }

    public func trust(host: String, port: UInt16, sha256: String) {
        guard let key = RDPServerCertificateTrustKey(host: host, port: port, sha256: sha256) else {
            return
        }
        var current = trustedSet()
        current.trust(key)
        save(current)
    }

    public func removeTrust(host: String, port: UInt16, sha256: String) {
        guard let key = RDPServerCertificateTrustKey(host: host, port: port, sha256: sha256) else {
            return
        }
        var current = trustedSet()
        current.removeTrust(key)
        save(current)
    }

    private func trustedSet() -> RDPTrustedServerCertificates {
        RDPTrustedServerCertificates(
            storageIdentifiers: defaults.stringArray(forKey: storageKey) ?? []
        )
    }

    private func save(_ certificates: RDPTrustedServerCertificates) {
        defaults.set(certificates.storageIdentifiers.sorted(), forKey: storageKey)
    }
}

/// Stores per-profile passwords in Keychain so passwords are never written in plain text to UserDefaults.
public struct KeychainPasswordStore: Sendable {
    private let service = "local.ipadpro.padrdp.credentials"

    public init() {}

    public func password(for profileID: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return password
    }

    public func setPassword(_ password: String, for profileID: UUID) {
        deletePassword(for: profileID)
        guard !password.isEmpty, let data = password.data(using: .utf8) else {
            return
        }
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        _ = SecItemAdd(attributes as CFDictionary, nil)
    }

    public func deletePassword(for profileID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileID.uuidString,
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}
