import Foundation
import Security
import CryptoKit

/// Offline adapter for already authorized classic-key downloads, not an enrollment client.
/// Does not establish that a download may coexist with the current phone key.
public struct IngeekDownloadedKeyMaterial {
    public enum Failure: Error { case invalidPayload, invalidHex, invalidHeader, unsupportedKeyWidth, keyWidthMismatch }
    public let vckInfo: Data
    public let eDf: Data
    public let keyHeader: Data
    public let keyBytes: Int
    public let envelope: IngeekWrappedKeyEnvelope

    /// Native requestAuth reads _edf first, then _info; JNI reserves 512 bytes including status.
    public var authenticationPayload: Data { eDf + vckInfo }

    public init(vckInfo: Data, eDf: Data, encryptedKeyPacket: Data) throws {
        guard vckInfo.count <= 508, eDf.count <= 508 - vckInfo.count,
              vckInfo.count + eDf.count > 0 else { throw Failure.invalidPayload }
        // Original packet checks a signed 16-bit body length. Envelope parser adds its 4KiB bound.
        guard encryptedKeyPacket.count >= 15, encryptedKeyPacket.count <= 4111 else { throw Failure.invalidHeader }
        let packet = [UInt8](encryptedKeyPacket)
        let bodyLength = (Int(packet[13]) << 8) | Int(packet[14])
        guard packet[12] == 1, bodyLength == packet.count - 15 else { throw Failure.invalidHeader }
        let bits = (Int(packet[10]) << 8) | Int(packet[11])
        guard bits == 128 || bits == 256 else { throw Failure.unsupportedKeyWidth }
        envelope = try IngeekWrappedKeyEnvelope(der: Data(packet.dropFirst(15)))
        self.vckInfo = vckInfo
        self.eDf = eDf
        keyHeader = Data(packet.prefix(15)) // Unknown identity/version fields remain uninterpreted.
        keyBytes = bits / 8
    }

    /// Input is the decrypted SDK download payload with hex strings vckInfo / df / encKey.
    public init(clearDownloadJSON: Data) throws {
        guard clearDownloadJSON.count <= 16384 else { throw Failure.invalidPayload }
        struct Fields: Decodable { let vckInfo: String; let df: String; let encKey: String }
        let fields: Fields
        do { fields = try JSONDecoder().decode(Fields.self, from: clearDownloadJSON) }
        catch { throw Failure.invalidPayload }
        try self.init(vckInfo: Self.hex(fields.vckInfo, limit: 508), eDf: Self.hex(fields.df, limit: 508),
                      encryptedKeyPacket: Self.hex(fields.encKey, limit: 4111))
    }

    /// In-memory candidate bytes only. Authorization-list policy and persistent storage are separate.
    public func unwrap(using wrappingKey: IngeekRSAWrappingKey, profile: IngeekRSAWrappingKey.OAEPProfile) throws -> Data {
        let key = try wrappingKey.unwrap(envelope, profile: profile)
        guard key.count == keyBytes else { throw Failure.keyWidthMismatch }
        return key
    }

    private static func hex(_ value: String, limit: Int) throws -> Data {
        let bytes = Array(value.utf8)
        guard bytes.count <= limit * 2, bytes.count % 2 == 0 else { throw Failure.invalidHex }
        func nibble(_ b: UInt8) -> UInt8? {
            switch b { case 48...57: return b - 48; case 65...70: return b - 55; case 97...102: return b - 87; default: return nil }
        }
        var result = Data(); result.reserveCapacity(bytes.count / 2)
        for i in stride(from: 0, to: bytes.count, by: 2) {
            guard let hi = nibble(bytes[i]), let lo = nibble(bytes[i + 1]) else { throw Failure.invalidHex }
            result.append((hi << 4) | lo)
        }
        return result
    }
}

/// Explicit, target-bound handoff of an authorized download. No networking or BLE.
public struct IngeekAuthorizedKeyImport: CustomStringConvertible, CustomDebugStringConvertible {
    public enum Failure: Error {case malformed, wrongTarget, accountMismatch, keyWidthMismatch, replacementNotAllowed, storageUnavailable}
    private struct Payload: Codable {let vckInfo: String;let df: String;let encKey: String}
    private struct Record: Codable {
        let version: Int;let targetFingerprint: String;let targetDeviceID: String
        let vin: String;let downloadedAt: String;let accountPhone: String;let payload: Payload
    }
    public struct Receipt: Codable {
        public let version: Int
        public let identityFingerprint: String
        public let carrierSHA256: String
        public let keyBits: Int
        public let vinSuffix: String
        public let verifiedAt: Date
    }
    private let record: Record
    private let material: IngeekDownloadedKeyMaterial
    fileprivate let encoded: Data
    public init(data: Data) throws {
        guard data.count<=16384 else {throw Failure.malformed}
        let parsed: Record
        do {parsed = try JSONDecoder().decode(Record.self,from:data)} catch {throw Failure.malformed}
        guard parsed.version==1,UUID(uuidString:parsed.targetDeviceID) != nil,
              parsed.targetFingerprint.count==64,parsed.targetFingerprint.allSatisfy({$0.isHexDigit && $0.isASCII}),
              parsed.vin.utf8.count==17,parsed.vin.allSatisfy({"ABCDEFGHJKLMNPRSTUVWXYZ0123456789".contains($0)}),
              parsed.downloadedAt.utf8.count<=80,parsed.accountPhone.utf8.count==11,
              parsed.accountPhone.utf8.allSatisfy({48...57 ~= $0}) else {throw Failure.malformed}
        let value = try IngeekDownloadedKeyMaterial(clearDownloadJSON:JSONEncoder().encode(parsed.payload))
        guard value.vckInfo.count==147,
              String(data:value.vckInfo.subdata(in:119..<130),encoding:.utf8)==parsed.accountPhone else {throw Failure.accountMismatch}
        record=parsed;material=value
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        encoded=try encoder.encode(parsed)
    }
    public func verify(using identity: IngeekTargetDeviceIdentity) throws -> Receipt {
        guard identity.record.deviceID==record.targetDeviceID,
              try identity.publicKeyFingerprint()==record.targetFingerprint else {throw Failure.wrongTarget}
        // Plain root bytes exist only during this local validation, never in the receipt/store.
        let root=try identity.unwrapTargetBoundMaterial(material.envelope,profile:.sha1MGF1SHA1)
        guard root.count==material.keyBytes else {throw Failure.keyWidthMismatch}
        return Receipt(version:1,identityFingerprint:record.targetFingerprint,
            carrierSHA256:SHA256.hash(data:encoded).map {String(format:"%02x",$0)}.joined(),
            keyBits:root.count*8,vinSuffix:String(record.vin.suffix(4)),verifiedAt:Date())
    }
    /// Builds a fresh, single-connection handshake from this device's retained identity.
    /// Does not start the handshake or send BLE traffic. No plaintext root-key accessor.
    public func makeHandshake(using identity: IngeekTargetDeviceIdentity,
                              maximumWriteLength: Int, firstSerial: UInt16) throws -> IngeekClassicHandshake {
        guard identity.record.deviceID==record.targetDeviceID,
              try identity.publicKeyFingerprint()==record.targetFingerprint else {throw Failure.wrongTarget}
        let root=try identity.unwrapTargetBoundMaterial(material.envelope,profile:.sha1MGF1SHA1)
        guard root.count==material.keyBytes else {throw Failure.keyWidthMismatch}
        let backend=try IngeekClassicTAProfile.recoveredAndroidCBCNoPadding.makeBackend(rootKey:root)
        return try IngeekClassicHandshake(authenticationPayload:material.authenticationPayload,
            backend:backend,mtu:maximumWriteLength,firstSerial:firstSerial)
    }
    public var description: String {"IngeekAuthorizedKeyImport(target-bound,[redacted])"}
    public var debugDescription: String {description}
}

/// Keeps the encrypted carrier and authorization payload, never a plaintext AES root key.
/// An existing different credential cannot be silently replaced.
public final class IngeekAuthorizedKeyStore {
    private let service: String
    private var query: [String:Any] {[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:"classic-key-v1"]}
    /// Namespace is scoped to this app's Keychain entitlement. Existing items are never replaced.
    public init(namespace: String = "io.github.cheryvehiclesdk.ble.authorized.v1") throws {
        guard (8...160).contains(namespace.utf8.count),namespace.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0))}) else {throw IngeekTargetDeviceIdentity.Failure.invalidNamespace}
        service = namespace
    }
    private func storedData() throws -> Data? {
        var q=query;q[kSecReturnData as String]=true;q[kSecMatchLimit as String]=kSecMatchLimitOne
        var result: CFTypeRef?;let status=SecItemCopyMatching(q as CFDictionary,&result)
        if status==errSecItemNotFound {return nil}
        guard status==errSecSuccess,let data=result as? Data else {throw IngeekAuthorizedKeyImport.Failure.storageUnavailable}
        return data
    }
    public func load() throws -> IngeekAuthorizedKeyImport? {
        guard let data=try storedData() else {return nil}
        return try IngeekAuthorizedKeyImport(data:data)
    }
    public func save(_ credential: IngeekAuthorizedKeyImport, identity: IngeekTargetDeviceIdentity) throws -> IngeekAuthorizedKeyImport.Receipt {
        let receipt=try credential.verify(using:identity)
        if let existing=try storedData() {
            guard existing==credential.encoded else {throw IngeekAuthorizedKeyImport.Failure.replacementNotAllowed}
            return receipt
        }
        var q=query;q[kSecValueData as String]=credential.encoded
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else {throw IngeekAuthorizedKeyImport.Failure.storageUnavailable}
        return receipt
    }
}
