import Foundation

/// Android request-parameter wrapper, independently checked against the original
/// SDK in an isolated Android33 process. This is NOT vehicle/session encryption,
/// a user key, SDK authorization, an app identity proof or evidence of server acceptance.
public struct IngeekRequestParameterCipher: CustomStringConvertible, CustomDebugStringConvertible {
    public enum Failure: Error {case invalidKey, inputTooLarge, invalidUTF8, invalidHex, invalidCiphertext, invalidPadding}
    public static let maximumPlaintextBytes = 16368
    private let key: Data
    /// Caller provides the correct APK implementation constant. It is deliberately
    /// not embedded in the product/source and must not be replaced with a vehicle root key.
    public init(fixedAPKTransportKey: Data) throws {
        guard fixedAPKTransportKey.count == 16 else {throw Failure.invalidKey}
        key = fixedAPKTransportKey
    }
    public func encryptUTF8(_ plaintext: Data) throws -> String {
        guard plaintext.count <= Self.maximumPlaintextBytes else {throw Failure.inputTooLarge}
        guard String(data:plaintext,encoding:.utf8) != nil else {throw Failure.invalidUTF8}
        let padding = 16 - plaintext.count % 16
        let padded = plaintext + Data(repeating:UInt8(padding),count:padding)
        return try IngeekAES.crypt(key:key,input:padded,iv:Data(repeating:0,count:16)).map {String(format:"%02x",$0)}.joined()
    }
    public func decryptUTF8(_ hex: String) throws -> Data {
        guard !hex.isEmpty,hex.utf8.count <= 32768,hex.utf8.count % 32 == 0 else {throw Failure.invalidCiphertext}
        let bytes = Array(hex.utf8)
        func nibble(_ c: UInt8) throws -> UInt8 {
            switch c {case 48...57:return c-48;case 65...70:return c-55;case 97...102:return c-87;default:throw Failure.invalidHex}
        }
        var encrypted = Data();encrypted.reserveCapacity(bytes.count/2)
        for i in stride(from:0,to:bytes.count,by:2) {encrypted.append(try nibble(bytes[i]) << 4 | nibble(bytes[i+1]))}
        let padded = try IngeekAES.crypt(key:key,input:encrypted,iv:Data(repeating:0,count:16),decrypt:true)
        let padding = Int(padded.last ?? 0)
        guard (1...16).contains(padding),padded.suffix(padding).allSatisfy({$0 == UInt8(padding)}) else {throw Failure.invalidPadding}
        let clear = Data(padded.dropLast(padding))
        guard String(data:clear,encoding:.utf8) != nil else {throw Failure.invalidUTF8}
        return clear
    }
    public var description: String {"IngeekRequestParameterCipher(Android-counterpart,[redacted])"}
    public var debugDescription: String {description}
}
