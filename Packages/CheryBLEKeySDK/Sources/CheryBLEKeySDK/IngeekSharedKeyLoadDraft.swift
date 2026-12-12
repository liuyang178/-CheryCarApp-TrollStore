import Foundation

/// Offline operation-20 request draft from the Android policy-1 shared-key path.
/// It does not initialize a device, create a share, acquire tokens, send requests,
/// import keys or establish compatibility with iOS/watchOS or the actual server.
public struct IngeekSharedKeyLoadDraft: CustomStringConvertible, CustomDebugStringConvertible {
    public enum Failure: Error {case invalidInput, invalidProtectedParameters}
    public struct TargetIdentity: CustomStringConvertible, CustomDebugStringConvertible {
        public let deviceID: String
        public let taUUID: String
        public let teeUUID: String
        public let system: String
        public let model: String
        public let brand: String
        public init(deviceID: String, taUUID: String, teeUUID: String, system: String, model: String, brand: String) throws {
            for value in [deviceID,taUUID,teeUUID,system,model,brand] {
                guard !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,value.utf8.count <= 1024 else {throw Failure.invalidInput}
            }
            self.deviceID = deviceID;self.taUUID = taUUID;self.teeUUID = teeUUID
            self.system = system;self.model = model;self.brand = brand
        }
        public var description: String {"TargetIdentity([redacted])"}
        public var debugDescription: String {description}
    }
    private struct Parameters: Encodable {
        let keyId: String
        let deviceId: String
        let taUUID: String
        let teeUUID: String
        let system: String
        let model: String
        let brand: String
    }
    private struct PublicData: Encodable {let keyId: String;let authCode: String}
    private struct Envelope: Encodable {let operation = "20";let parameters: String;let publicData: PublicData}
    private let keyID: String
    private let authCode: String
    private let target: TargetIdentity
    /// keyID must be assigned by a legitimate share grant. Target identifiers must
    /// come from a separately initialized, authorized device, not copied from the owner phone.
    /// "0000" matches the non-deprecated Android public SDK overload; it is not proof of server authorization.
    public init(grantedKeyID: String, target: TargetIdentity, authCode: String = "0000") throws {
        for value in [grantedKeyID,authCode] {
            guard !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,value.utf8.count <= 1024 else {throw Failure.invalidInput}
        }
        self.keyID = grantedKeyID;self.target = target;self.authCode = authCode
    }
    /// A caller must supply an independently verified parameter-protection adapter.
    /// There is no default plaintext or guessed-cipher fallback.
    public func encodedEnvelope(protect: (Data) throws -> String) throws -> Data {
        let encoder = JSONEncoder();encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let plain = try encoder.encode(Parameters(keyId:keyID,deviceId:target.deviceID,taUUID:target.taUUID,teeUUID:target.teeUUID,system:target.system,model:target.model,brand:target.brand))
        let protected = try protect(plain)
        guard !protected.isEmpty,protected.utf8.count <= 32768,protected != String(decoding:plain,as:UTF8.self) else {throw Failure.invalidProtectedParameters}
        return try encoder.encode(Envelope(parameters:protected,publicData:PublicData(keyId:keyID,authCode:authCode)))
    }
    public var description: String {"IngeekSharedKeyLoadDraft(operation:20,[redacted])"}
    public var debugDescription: String {description}
}
