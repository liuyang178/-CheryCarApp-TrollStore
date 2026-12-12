import Foundation
import CommonCrypto

/// Offline protocol primitive. Does not create a vehicle key or perform authentication.
public enum IngeekSessionMAC {
    public enum Failure: Error { case invalidKey, invalidCounter, invalidCiphertext, crypto(Int32) }

    /// Native engine MAC over counter || ciphertext. Both parts are block aligned.
    /// The native engine uses CMAC K1 reduction, including the high-bit 0x87 branch.
    public static func authenticate(key: Data, counter: Data, ciphertext: Data) throws -> Data {
        guard key.count == 16 || key.count == 32 else { throw Failure.invalidKey }
        guard counter.count == 16 else { throw Failure.invalidCounter }
        // Bounded to the recovered native helper's 0x11c-byte ciphertext buffer.
        guard !ciphertext.isEmpty, ciphertext.count % 16 == 0, ciphertext.count <= 272 else {
            throw Failure.invalidCiphertext
        }
        let zero = Data(repeating: 0, count: 16)
        let l = [UInt8](try encrypt(key: key, input: zero, iv: zero))
        var k1 = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { k1[i] = (l[i] << 1) | (i < 15 ? l[i + 1] >> 7 : 0) }
        if l[0] & 0x80 != 0 { k1[15] ^= 0x87 }
        var message = [UInt8](counter + ciphertext)
        for i in 0..<16 { message[message.count - 16 + i] ^= k1[i] }
        return try encrypt(key: key, input: Data(message), iv: zero).suffix(16)
    }

    private static func encrypt(key: Data, input: Data, iv: Data) throws -> Data {
        try IngeekAES.crypt(key: key, input: input, iv: iv)
    }
}
