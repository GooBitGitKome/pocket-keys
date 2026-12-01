import Foundation

struct PeerVersionInfo: Codable, Equatable {
    let protocolVersion: Int
    let specificationVersion: String?
    let applicationVersion: String?
    let buildNumber: String?
    let platform: String?
    let capabilities: [String]?

    init(protocolVersion: Int, specificationVersion: String?, applicationVersion: String?,
         buildNumber: String?, platform: String?, capabilities: [String]? = nil) {
        self.protocolVersion = protocolVersion
        self.specificationVersion = specificationVersion
        self.applicationVersion = applicationVersion
        self.buildNumber = buildNumber
        self.platform = platform
        self.capabilities = capabilities
    }

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case specificationVersion = "specification_version"
        case applicationVersion = "application_version"
        case buildNumber = "build_number"
        case platform, capabilities
    }
}

enum VersionInfo {
    static let protocolVersion = 2
    static let specificationVersion = "2.7"

    static func sender(bundle: Bundle = .main) -> PeerVersionInfo {
        PeerVersionInfo(
            protocolVersion: protocolVersion,
            specificationVersion: specificationVersion,
            applicationVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            buildNumber: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            platform: "iOS",
            capabilities: ["clipboard_transfer", "trackpad", "trackpad_unacked_v1", "study_sync_v1", "study_independent_v1"]
        )
    }
}

struct SenderInfoMessage: Codable, Identifiable {
    let id: UUID
    let type: String
    let payload: PeerVersionInfo

    init(id: UUID = UUID(), payload: PeerVersionInfo = VersionInfo.sender()) {
        self.id = id
        self.type = "senderInfo"
        self.payload = payload
    }
}
