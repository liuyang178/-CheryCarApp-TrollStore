import Foundation

/// Offline representation of the six-byte Ingeek header seen in BleWholeProtocol.
/// This does not authenticate, decrypt, transmit, or reassemble BLE messages.
public struct IngeekBLEFrame: Equatable, Sendable {
    public static let headerLength = 6

    public let messageID: UInt8
    /// Raw msgUnicode byte. No fragmentation meaning is assumed, including A1/F0/01.
    public let unicode: UInt8
    /// Unsigned representation of the two on-wire bytes (Java stores these in a short).
    public let declaredBodyLength: UInt16
    public let serial: UInt16
    /// Exactly the bytes observed after the header, possibly only a fragment.
    public let observedPayload: Data

    public enum FrameError: Error, Equatable {
        case truncatedHeader(actual: Int)
        case bodyTooLarge(actual: Int)
        case bodyLengthMismatch(declared: Int, actual: Int)
    }

    public init(messageID: UInt8, unicode: UInt8, declaredBodyLength: UInt16,
                serial: UInt16, observedPayload: Data) {
        self.messageID = messageID
        self.unicode = unicode
        self.declaredBodyLength = declaredBodyLength
        self.serial = serial
        self.observedPayload = observedPayload
    }

    /// Strictly requires the complete fixed header, but deliberately preserves any
    /// payload/declared-length mismatch. A BLE fragment need not contain the whole body.
    public static func decodeObservedPacket(_ bytes: Data) throws -> Self {
        guard bytes.count >= headerLength else {
            throw FrameError.truncatedHeader(actual: bytes.count)
        }
        // Normalize indices: Data slices are not guaranteed to start at zero.
        let header = Array(bytes.prefix(headerLength))
        return Self(messageID: header[0], unicode: header[1],
                    declaredBodyLength: UInt16(header[2]) << 8 | UInt16(header[3]),
                    serial: UInt16(header[4]) << 8 | UInt16(header[5]),
                    observedPayload: Data(bytes.dropFirst(headerLength)))
    }

    /// Use only when the caller independently knows this contains a complete message.
    /// Matching lengths alone do not prove completion, valid fragmentation, or authentication.
    public func validateWholeMessageLength() throws {
        guard Int(declaredBodyLength) == observedPayload.count else {
            throw FrameError.bodyLengthMismatch(declared: Int(declaredBodyLength),
                                               actual: observedPayload.count)
        }
    }

    public static func decodeWholeMessage(_ bytes: Data) throws -> Self {
        let frame = try decodeObservedPacket(bytes)
        try frame.validateWholeMessageLength()
        return frame
    }

    /// Exact offline serialization; preserves raw fragmentation byte and declared length.
    public func encodeObservedPacket() -> Data {
        var bytes = Data([messageID, unicode,
                          UInt8(declaredBodyLength >> 8), UInt8(declaredBodyLength & 0xFF),
                          UInt8(serial >> 8), UInt8(serial & 0xFF)])
        bytes.append(observedPayload)
        return bytes
    }

    public func encodeWholeMessage() throws -> Data {
        try validateWholeMessageLength()
        return encodeObservedPacket()
    }

    /// Creates an offline complete-body frame, rejecting lengths that cannot fit the header.
    public static func wholeMessage(messageID: UInt8, unicode: UInt8,
                                    serial: UInt16, payload: Data) throws -> Self {
        guard let length = UInt16(exactly: payload.count) else {
            throw FrameError.bodyTooLarge(actual: payload.count)
        }
        return Self(messageID: messageID, unicode: unicode, declaredBodyLength: length,
                    serial: serial, observedPayload: payload)
    }
}
