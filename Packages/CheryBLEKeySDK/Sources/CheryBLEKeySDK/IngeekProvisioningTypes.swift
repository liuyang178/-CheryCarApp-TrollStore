import Foundation
import CryptoKit

public enum IngeekProvisioningError: Error, CustomStringConvertible {
    case invalidConfiguration, invalidCredentials, invalidVIN, bindingMismatch, busy, alreadyAttempted
    case notInitialized, staleStatus, downloadNotAllowed, existingMaterial, transport, responseTooLarge, malformedResponse
    case http(Int), business(Int), storage, uncertain
    public var description: String {
        switch self {
        case .http(let code): return "Provisioning HTTP status \(code)"
        case .business(let code): return "Provisioning business status \(code)"
        case .uncertain: return "Provisioning outcome uncertain; do not automatically repeat initialization or download"
        default: return "Provisioning stopped: \(String(describing: kind))"
        }
    }
    private var kind: String {
        switch self {
        case .invalidConfiguration: return "invalid configuration"
        case .invalidCredentials: return "invalid credentials"
        case .invalidVIN: return "invalid vehicle selection"
        case .bindingMismatch: return "account, configuration or target changed"
        case .busy: return "operation in progress"
        case .alreadyAttempted: return "operation already attempted"
        case .notInitialized: return "initialization required"
        case .staleStatus: return "fresh vehicle key status required"
        case .downloadNotAllowed: return "key status does not allow download"
        case .existingMaterial: return "local material already exists; no download sent"
        case .transport: return "network failure"
        case .responseTooLarge: return "response exceeds parser limit"
        case .malformedResponse: return "unexpected response"
        case .storage: return "session persistence failed"
        default: return "request failed"
        }
    }
}

public struct IngeekProvisioningConfiguration: CustomStringConvertible, CustomDebugStringConvertible {
    public let endpoint: URL
    let appID: String, transportKey: Data, applicationFingerprint: String
    public let system: String, model: String, brand: String
    let statusFreshness: TimeInterval
    public init(endpoint: URL, appID: String, transportKey: Data, applicationFingerprint: String,
                system: String = "13", model: String = "AndroidCompatPhone", brand: String = "Custom", statusFreshness: TimeInterval = 120) throws {
        guard endpoint.scheme == "https", endpoint.host != nil, endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil, transportKey.count == 16,
              applicationFingerprint.range(of: "^[0-9A-Fa-f]{40}$", options: .regularExpression) != nil,
              statusFreshness.isFinite, statusFreshness > 0, statusFreshness <= 600 else { throw IngeekProvisioningError.invalidConfiguration }
        for item in [appID,system,model,brand] {
            guard !item.isEmpty, item.utf8.count <= 256, !item.utf8.contains(13), !item.utf8.contains(10) else { throw IngeekProvisioningError.invalidConfiguration }
        }
        self.endpoint = endpoint; self.appID = appID; self.transportKey = transportKey
        self.applicationFingerprint = applicationFingerprint; self.system = system; self.model = model; self.brand = brand; self.statusFreshness = statusFreshness
    }
    public var description: String { "IngeekProvisioningConfiguration([redacted])" }
    public var debugDescription: String { description }
}

public struct IngeekProvisioningCredentials: CustomStringConvertible, CustomDebugStringConvertible {
    let phone: String, dtspUserID: String, sdkToken: String
    public init(phone: String, dtspUserID: String, sdkToken: String) throws {
        guard phone.range(of: "^[0-9]{11}$", options: .regularExpression) != nil else { throw IngeekProvisioningError.invalidCredentials }
        for item in [dtspUserID,sdkToken] {
            guard !item.isEmpty, item.utf8.count <= 8192, !item.utf8.contains(13), !item.utf8.contains(10) else { throw IngeekProvisioningError.invalidCredentials }
        }
        self.phone = phone; self.dtspUserID = dtspUserID; self.sdkToken = sdkToken
    }
    public var description: String { "IngeekProvisioningCredentials([redacted])" }
    public var debugDescription: String { description }
}

/// Explicit persistence carrier. Contains authorization: encode only into the app's secure store.
/// Public descriptions and status never disclose the carrier's contents.
public struct IngeekProvisioningSession: Codable, CustomStringConvertible, CustomDebugStringConvertible {
    var version = 1
    var binding: String
    var target: IngeekTargetPublicIdentity
    var initializationAttempted: Bool
    var initialized = false
    var authorization: String
    var stage: String
    var downloadAttempts: [String: String]
    public var description: String { "IngeekProvisioningSession([redacted])" }
    public var debugDescription: String { description }
}

public struct IngeekProvisioningStatus: Sendable, Equatable {
    public let stage: String
    public let vinSuffix: String?
    public let keyStatus: Int?
    public let allowsDownload: Bool
    public let message: String
    init(_ stage: String, vin: String? = nil, keyStatus: Int? = nil, message: String, allowsDownloadOverride: Bool? = nil) {
        self.stage = stage; vinSuffix = vin.map { String($0.suffix(4)) }; self.keyStatus = keyStatus
        allowsDownload = allowsDownloadOverride ?? (stage == "statusRead" && [1,2].contains(keyStatus ?? -1)); self.message = message
    }
}

/// Storage boundary for encrypted authorized material. Implementations must not replace a different key.
/// The provisioning client verifies recipient crypto/account binding before calling save.
public protocol IngeekProvisioningMaterialStore {
    func load() throws -> IngeekAuthorizedKeyImport?
    func save(_ credential: IngeekAuthorizedKeyImport, identity: IngeekTargetDeviceIdentity) throws -> IngeekAuthorizedKeyImport.Receipt
}
extension IngeekAuthorizedKeyStore: IngeekProvisioningMaterialStore {}
