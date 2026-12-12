import Foundation
import Security
import CryptoKit

/// Separate, locally owned identity for a future legitimate enrollment flow.
/// Android compatibility markers are explicit candidates, never proof of iOS/watchOS server acceptance.
public final class IngeekTargetDeviceIdentity: CustomStringConvertible, CustomDebugStringConvertible {
    public enum BackendProfile: String, Codable, Sendable {
        case recoveredAndroidSoftwareClassic
        public var taMarker: String {"AABBCCDDAABBCCDDEEFF200000000020"}
    }
    public struct Record: Codable, Equatable, Sendable {
        public let version: Int
        public let deviceID: String
        public let backend: BackendProfile
        public let createdAt: Date
        public init(deviceID: String, backend: BackendProfile, createdAt: Date = Date()) {
            version = 1;self.deviceID = deviceID;self.backend = backend;self.createdAt = createdAt
        }
    }
    private static let creationLock = NSLock()
    public enum Failure: Error {case invalidNamespace, storageUnavailable, inconsistentStorage, invalidRecord, profileMismatch}
    public let record: Record
    private let wrappingKey: IngeekRSAWrappingKey
    private init(record: Record, key: SecKey) throws {self.record = record;wrappingKey = try .init(privateKey:key)}
    /// Only for a legitimately issued envelope addressed to this target's public key.
    /// Successful local unwrap does not prove server registration, authorization-list
    /// enforcement or actual vehicle authentication. Algorithm choice remains explicit.
    public func unwrapTargetBoundMaterial(_ envelope: IngeekWrappedKeyEnvelope, profile: IngeekRSAWrappingKey.OAEPProfile) throws -> Data {
        try wrappingKey.unwrap(envelope,profile:profile)
    }
    public func publicKeySPKI() throws -> Data {try wrappingKey.publicKeySPKI()}
    public func publicKeyFingerprint() throws -> String {SHA256.hash(data:try publicKeySPKI()).map {String(format:"%02x",$0)}.joined()}
    public func publicIdentity() throws -> IngeekTargetPublicIdentity {
        try .init(deviceID:record.deviceID,backend:record.backend,createdAt:record.createdAt,publicKeySPKI:publicKeySPKI())
    }
    /// Explicit Android-counterpart draft only. No app identity proof, SDK authorization,
    /// device registration, token, share grant or server acceptance is supplied here.
    public func registrationIdentityDraft(system: String, model: String, brand: String) throws -> IngeekSharedKeyLoadDraft.TargetIdentity {
        try .init(deviceID:record.deviceID,taUUID:record.backend.taMarker,
                  teeUUID:try publicKeySPKI().base64EncodedString(),system:system,model:model,brand:brand)
    }
    public var description: String {"IngeekTargetDeviceIdentity(local-only,unregistered,[redacted])"}
    public var debugDescription: String {description}

    public protocol Storage {
        func recordData() throws -> Data?
        func wrappingPrivateKey() throws -> SecKey?
        func createWrappingPrivateKey() throws -> SecKey
        func insertRecord(_ data: Data) throws
    }
    /// Read-only lookup for page restoration. Never generates keys or writes records.
    public static func loadExisting(backend: BackendProfile, storage: Storage) throws -> IngeekTargetDeviceIdentity? {
        creationLock.lock();defer {creationLock.unlock()}
        let data = try storage.recordData()
        let key = try storage.wrappingPrivateKey()
        guard let data else {
            guard key == nil else {throw Failure.inconsistentStorage}
            return nil
        }
        guard let key else {throw Failure.inconsistentStorage}
        guard let record = try? JSONDecoder().decode(Record.self,from:data),record.version == 1,UUID(uuidString:record.deviceID) != nil else {throw Failure.invalidRecord}
        guard record.backend == backend else {throw Failure.profileMismatch}
        return try .init(record:record,key:key)
    }
    /// Explicit call only; never invoked by scanning or app startup. If either half is
    /// missing, refuse silent key/identity rotation so existing bindings cannot be lost.
    public static func loadOrCreate(backend: BackendProfile, storage: Storage) throws -> IngeekTargetDeviceIdentity {
        creationLock.lock();defer {creationLock.unlock()}
        let data = try storage.recordData()
        let key = try storage.wrappingPrivateKey()
        if let data {
            guard let key else {throw Failure.inconsistentStorage}
            guard let record = try? JSONDecoder().decode(Record.self,from:data),record.version == 1,UUID(uuidString:record.deviceID) != nil else {throw Failure.invalidRecord}
            guard record.backend == backend else {throw Failure.profileMismatch}
            return try .init(record:record,key:key)
        }
        guard key == nil else {throw Failure.inconsistentStorage}
        let created = try storage.createWrappingPrivateKey()
        let record = Record(deviceID:UUID().uuidString,backend:backend)
        // A failed metadata write is a detectable partial identity, never permission to overwrite the key.
        try storage.insertRecord(JSONEncoder().encode(record))
        return try .init(record:record,key:created)
    }
}

/// Exportable registration inputs only. Never contains a private key, account or token.
/// A consistent snapshot is not proof of SDK registration or vehicle authorization.
public struct IngeekTargetPublicIdentity: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let version: Int
    public let deviceID: String
    public let backend: IngeekTargetDeviceIdentity.BackendProfile
    public let createdAt: Date
    public let publicKeySPKI: Data
    public let fingerprint: String
    public var taUUID: String {backend.taMarker}
    public var teeUUID: String {publicKeySPKI.base64EncodedString()}
    public init(deviceID: String, backend: IngeekTargetDeviceIdentity.BackendProfile, createdAt: Date, publicKeySPKI: Data) throws {
        guard UUID(uuidString:deviceID) != nil,(128...1024).contains(publicKeySPKI.count) else {throw IngeekTargetDeviceIdentity.Failure.invalidRecord}
        self.version = 1;self.deviceID = deviceID;self.backend = backend;self.createdAt = createdAt;self.publicKeySPKI = publicKeySPKI
        fingerprint = SHA256.hash(data:publicKeySPKI).map {String(format:"%02x",$0)}.joined()
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy:CodingKeys.self)
        guard try c.decode(Int.self,forKey:.version) == 1 else {throw IngeekTargetDeviceIdentity.Failure.invalidRecord}
        try self.init(deviceID:c.decode(String.self,forKey:.deviceID),backend:c.decode(IngeekTargetDeviceIdentity.BackendProfile.self,forKey:.backend),createdAt:c.decode(Date.self,forKey:.createdAt),publicKeySPKI:c.decode(Data.self,forKey:.publicKeySPKI))
        guard try c.decode(String.self,forKey:.fingerprint) == fingerprint else {throw IngeekTargetDeviceIdentity.Failure.invalidRecord}
    }
    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 8192 else {throw IngeekTargetDeviceIdentity.Failure.invalidRecord}
        return try JSONDecoder().decode(Self.self,from:data)
    }
    public func encoded() throws -> Data {
        let encoder = JSONEncoder();encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(self)
    }
    public var description: String {"IngeekTargetPublicIdentity(public-only,unregistered,[redacted])"}
    public var debugDescription: String {description}
}

/// App-scoped Keychain items; no synchronization, private key export or access to another app's store.
public final class IngeekTargetIdentityKeychain: IngeekTargetDeviceIdentity.Storage {
    private let namespace: String
    private let keyTag: Data
    public init(namespace: String) throws {
        guard (8...160).contains(namespace.utf8.count),namespace.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0))}) else {throw IngeekTargetDeviceIdentity.Failure.invalidNamespace}
        self.namespace = namespace;keyTag = Data((namespace+".rsa-wrapping").utf8)
    }
    public func recordData() throws -> Data? {
        let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:namespace,kSecAttrAccount as String:"identity-v1",kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
        var result: CFTypeRef?;let status = SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound {return nil}
        guard status == errSecSuccess,let data = result as? Data else {throw IngeekTargetDeviceIdentity.Failure.storageUnavailable}
        return data
    }
    public func wrappingPrivateKey() throws -> SecKey? {
        let q: [String:Any] = [kSecClass as String:kSecClassKey,kSecAttrApplicationTag as String:keyTag,kSecAttrKeyType as String:kSecAttrKeyTypeRSA,kSecAttrKeyClass as String:kSecAttrKeyClassPrivate,kSecReturnRef as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
        var result: CFTypeRef?;let status = SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound {return nil}
        guard status == errSecSuccess,let result,CFGetTypeID(result) == SecKeyGetTypeID() else {throw IngeekTargetDeviceIdentity.Failure.storageUnavailable}
        return (result as! SecKey)
    }
    public func createWrappingPrivateKey() throws -> SecKey {
        // Duplicate/orphan keys are errors; never replace an existing private key.
        guard try wrappingPrivateKey() == nil else {throw IngeekTargetDeviceIdentity.Failure.inconsistentStorage}
        let privateAttrs: [String:Any] = [kSecAttrIsPermanent as String:true,kSecAttrApplicationTag as String:keyTag,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let attrs: [String:Any] = [kSecAttrKeyType as String:kSecAttrKeyTypeRSA,kSecAttrKeySizeInBits as String:2048,kSecPrivateKeyAttrs as String:privateAttrs]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary,&error) else {_ = error?.takeRetainedValue();throw IngeekTargetDeviceIdentity.Failure.storageUnavailable}
        return key
    }
    public func insertRecord(_ data: Data) throws {
        let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:namespace,kSecAttrAccount as String:"identity-v1",kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else {throw IngeekTargetDeviceIdentity.Failure.storageUnavailable}
    }
}
