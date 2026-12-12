import Foundation
import CommonCrypto

internal enum IngeekAES {
    static func crypt(key: Data, input: Data, iv: Data, decrypt: Bool = false) throws -> Data {
        guard (key.count == 16 || key.count == 32), iv.count == 16,
              !input.isEmpty, input.count % 16 == 0 else { throw IngeekSessionCipher.Failure.invalidMaterial }
        var output = Data(repeating: 0, count: input.count + 16)
        let capacity = output.count
        var written = 0
        let status = output.withUnsafeMutableBytes { out in
            key.withUnsafeBytes { k in input.withUnsafeBytes { data in iv.withUnsafeBytes { vector in
                CCCrypt(CCOperation(decrypt ? kCCDecrypt : kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(0),
                        k.baseAddress, key.count, vector.baseAddress, data.baseAddress, input.count,
                        out.baseAddress, capacity, &written)
            } } }
        }
        guard status == kCCSuccess else { throw IngeekSessionCipher.Failure.crypto(status) }
        output.count = written
        return output
    }
}

/// Classic native security-engine data channel. No BLE, key provisioning or vehicle commands.
/// A single shared instance serializes sends; do not create multiple senders for one session.
public final class IngeekSessionCipher {
    public enum Failure: Error {
        case invalidMaterial, invalidLength, counterExhausted, invalidMAC, invalidPadding, crypto(Int32)
    }
    private let key: Data
    private let lock = NSLock()
    private var currentCounter: Data
    public var transmitCounter: Data {
        lock.lock(); defer { lock.unlock() }
        return currentCounter
    }

    public init(key: Data, transmitCounter: Data) throws {
        guard (key.count == 16 || key.count == 32), transmitCounter.count == 16 else {
            throw Failure.invalidMaterial
        }
        self.key = key
        self.currentCounter = transmitCounter
    }

    public func seal(_ plaintext: Data) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        // Keeps padded ciphertext plus MAC within the recovered native 256-byte send buffer.
        guard plaintext.count <= 239 else { throw Failure.invalidLength }
        var counter = [UInt8](currentCounter)
        var carry = true
        for i in (0..<16).reversed() {
            if !carry { break }
            let result = counter[i].addingReportingOverflow(1)
            counter[i] = result.partialValue
            carry = result.overflow
        }
        // Native wraps. Refuse reuse of a wrapped counter and require a new session instead.
        guard !carry else { throw Failure.counterExhausted }
        let next = Data(counter)
        let iv = try IngeekAES.crypt(key: key, input: next, iv: Data(repeating: 0, count: 16))
        var padded = plaintext
        padded.append(0x80)
        padded.append(Data(repeating: 0, count: (16 - padded.count % 16) % 16))
        let ciphertext = try IngeekAES.crypt(key: key, input: padded, iv: iv)
        let tag = try IngeekSessionMAC.authenticate(key: key, counter: next, ciphertext: ciphertext)
        currentCounter = next
        return ciphertext + tag
    }

    /// Counter selection belongs to the protocol lifecycle and remains explicit.
    /// This does not infer/increment a receive counter or establish replay protection by itself.
    public func open(_ packet: Data, counter: Data) throws -> Data {
        guard counter.count == 16 else { throw Failure.invalidMaterial }
        guard packet.count >= 32, packet.count <= 256, packet.count % 16 == 0 else { throw Failure.invalidLength }
        let ciphertext = Data(packet.dropLast(16))
        let expected = [UInt8](try IngeekSessionMAC.authenticate(key: key, counter: counter, ciphertext: ciphertext))
        let actual = [UInt8](packet.suffix(16))
        var difference: UInt8 = 0
        for i in 0..<16 { difference |= expected[i] ^ actual[i] }
        guard difference == 0 else { throw Failure.invalidMAC }
        let iv = try IngeekAES.crypt(key: key, input: counter, iv: Data(repeating: 0, count: 16))
        let plaintext = [UInt8](try IngeekAES.crypt(key: key, input: ciphertext, iv: iv, decrypt: true))
        // Stricter than the native backward delimiter scan: require zero bytes after 0x80.
        var end = plaintext.count
        while end > 0, plaintext[end - 1] == 0 { end -= 1 }
        guard end > 0, plaintext[end - 1] == 0x80 else { throw Failure.invalidPadding }
        return Data(plaintext.prefix(end - 1))
    }
}
