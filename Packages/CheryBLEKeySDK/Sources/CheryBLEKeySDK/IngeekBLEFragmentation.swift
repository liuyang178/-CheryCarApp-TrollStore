import Foundation

public enum IngeekBLEFragmentError: Error, Equatable {
    case invalidMTU(Int)
    case bodyTooLarge(Int)
    case tooManyFragments(Int)
    case invalidLimits
    case packetTooLarge(Int)
    case responsePrefixTooShort(Int)
    case unknownStartMarker(UInt8)
    case orphanContinuation(serial: UInt16, marker: UInt8)
    case streamAlreadyExists(UInt16)
    case streamLimit
    case byteLimit
    case fragmentLimit
    case countdown(expected: UInt8, actual: UInt8)
    case streamIdentityChanged(UInt16)
}

/// Pure request-side slicing recovered from BleDataSender. No authentication or transmission.
public enum IngeekBLERequestFragmenter {
    public static func fragment(body: Data, messageID: UInt8, serial: UInt16,
                                mtu: Int) throws -> [IngeekBLEFrame] {
        guard mtu > 9 else { throw IngeekBLEFragmentError.invalidMTU(mtu) }
        // The Android override length is a signed short; reject its overflow explicitly.
        guard body.count <= 32767 else { throw IngeekBLEFragmentError.bodyTooLarge(body.count) }
        let capacity = mtu - 9
        let count = body.isEmpty ? 1 : (body.count - 1) / capacity + 1
        // New strict policy: do not wrap the original byte marker above its F1...FF range.
        guard count <= 15 else { throw IngeekBLEFragmentError.tooManyFragments(count) }
        if count == 1 {
            return [try .wholeMessage(messageID: messageID, unicode: 0xA1,
                                     serial: serial, payload: body)]
        }
        return (0..<count).map { index in
            let start = index * capacity
            let size = min(capacity, body.count - start)
            let payload = Data(body.dropFirst(start).prefix(size))
            return IngeekBLEFrame(messageID: messageID,
                                  unicode: index == 0 ? UInt8(0xF0 + count) : UInt8(count - index),
                                  declaredBodyLength: UInt16(index == 0 ? body.count : size),
                                  serial: serial, observedPayload: payload)
        }
    }
}

/// The six body-prefix bytes read by BleBaseResponse. Values are raw protocol fields;
/// result/stage/error are not interpreted as vehicle success here.
public struct IngeekBLEResponsePrefix: Equatable, Sendable {
    public let raw: Data
    public let answerSerial: UInt16
    public let answerID: UInt8
    public let stage: UInt8
    public let result: UInt8
    public let errorCode: UInt8

    public init(_ bytes: Data) throws {
        guard bytes.count >= 6 else {
            throw IngeekBLEFragmentError.responsePrefixTooShort(bytes.count)
        }
        raw = Data(bytes.prefix(6))
        let values = Array(raw)
        answerSerial = UInt16(values[0]) << 8 | UInt16(values[1])
        answerID = values[2]
        stage = values[3]
        result = values[4]
        errorCode = values[5]
    }
}

/// A normalized response, deliberately not an IngeekBLEFrame: the first header's
/// declared length/unicode are retained as observations, not rewritten or trusted.
public struct IngeekBLEAssembledResponse: Equatable, Sendable {
    public let messageID: UInt8
    public let outerSerial: UInt16
    public let firstUnicode: UInt8
    public let declaredTotal: UInt16
    public let prefixes: [IngeekBLEResponsePrefix]
    public let content: Data
    public var prefix: IngeekBLEResponsePrefix { prefixes[0] }
    public var fragmentCount: Int { prefixes.count }
    /// Equivalent to the SDK's first twelve bytes + each packet's bytes after twelve.
    /// This body is the first six-byte response prefix + concatenated response content.
    public var normalizedBody: Data {
        var body = prefix.raw
        body.append(content)
        return body
    }
}

/// Direction-specific offline response assembly. One instance belongs to one BLE
/// connection; reset on reconnect. This is NOT the inverse of request-side slicing.
/// Evidence: A1 completes, F1...FF starts, 01 ends; each response repeats a six-byte
/// body prefix. New strict policies: ordered countdown, stream identity, resource
/// limits, duplicate-start rejection. The Android receiver did not enforce all of these.
public struct IngeekBLEResponseAssembler: Sendable {
    public struct Limits: Equatable, Sendable {
        public let maxStreams: Int
        public let maxBufferedBytes: Int
        public let maxFragments: Int
        public let maxPacketBytes: Int
        public init(maxStreams: Int = 4, maxBufferedBytes: Int = 32768,
                    maxFragments: Int = 15, maxPacketBytes: Int = 3000) throws {
            guard maxStreams > 0, maxBufferedBytes > 0, (1...15).contains(maxFragments),
                  maxPacketBytes >= 12 else { throw IngeekBLEFragmentError.invalidLimits }
            self.maxStreams = maxStreams
            self.maxBufferedBytes = maxBufferedBytes
            self.maxFragments = maxFragments
            self.maxPacketBytes = maxPacketBytes
        }
    }

    private struct Stream: Sendable {
        let messageID: UInt8
        let serial: UInt16
        let firstUnicode: UInt8
        let declaredTotal: UInt16
        let expectedCount: Int
        var prefixes: [IngeekBLEResponsePrefix]
        var content: Data
        var wireBytes: Int
        var nextMarker: UInt8
        var assembled: IngeekBLEAssembledResponse {
            .init(messageID: messageID, outerSerial: serial, firstUnicode: firstUnicode,
                  declaredTotal: declaredTotal, prefixes: prefixes, content: content)
        }
    }
    public let limits: Limits
    private var streams: [UInt16: Stream] = [:]
    /// Conservative sum of accepted wire bytes for incomplete streams, including
    /// repeated prefixes. Declared lengths never cause allocation/reservation.
    public var bufferedByteCount: Int { streams.values.reduce(0) { $0 + $1.wireBytes } }
    public var activeStreamCount: Int { streams.count }

    public init(limits: Limits) { self.limits = limits }
    public init() { self.limits = try! Limits() }
    public mutating func reset() { streams.removeAll() }
    public mutating func discard(serial: UInt16) { streams.removeValue(forKey: serial) }

    /// Returns nil while incomplete. Rejections leave buffered streams unchanged;
    /// caller may explicitly discard/reset. No ACK, retry, timeout, callback or send.
    public mutating func observe(_ packet: Data) throws -> IngeekBLEAssembledResponse? {
        guard packet.count <= limits.maxPacketBytes else {
            throw IngeekBLEFragmentError.packetTooLarge(packet.count)
        }
        // Enforce memory budget before making payload copies.
        try checkByteBudget(packet.count)
        let frame = try IngeekBLEFrame.decodeObservedPacket(packet)
        let prefix = try IngeekBLEResponsePrefix(frame.observedPayload)
        let marker = frame.unicode
        if marker == 0xA1 {
            guard streams[frame.serial] == nil else {
                throw IngeekBLEFragmentError.streamAlreadyExists(frame.serial)
            }
            try frame.validateWholeMessageLength()
            return IngeekBLEAssembledResponse(messageID: frame.messageID, outerSerial: frame.serial,
                firstUnicode: marker, declaredTotal: frame.declaredBodyLength,
                prefixes: [prefix], content: Data(frame.observedPayload.dropFirst(6)))
        }
        if marker > 0xF0 {
            let count = Int(marker - 0xF0)
            guard count >= 2 else { throw IngeekBLEFragmentError.unknownStartMarker(marker) }
            guard count <= limits.maxFragments else { throw IngeekBLEFragmentError.fragmentLimit }
            guard streams[frame.serial] == nil else {
                throw IngeekBLEFragmentError.streamAlreadyExists(frame.serial)
            }
            guard streams.count < limits.maxStreams else { throw IngeekBLEFragmentError.streamLimit }
            streams[frame.serial] = Stream(messageID: frame.messageID, serial: frame.serial,
                firstUnicode: marker, declaredTotal: frame.declaredBodyLength, expectedCount: count,
                prefixes: [prefix], content: Data(frame.observedPayload.dropFirst(6)),
                wireBytes: packet.count, nextMarker: UInt8(count - 1))
            return nil
        }
        guard (1...14).contains(marker) else {
            throw IngeekBLEFragmentError.unknownStartMarker(marker)
        }
        guard var stream = streams[frame.serial] else {
            throw IngeekBLEFragmentError.orphanContinuation(serial: frame.serial, marker: marker)
        }
        // Prefix stage/result/error may change across pieces; preserve them all.
        guard frame.messageID == stream.messageID,
              prefix.answerSerial == stream.prefixes[0].answerSerial,
              prefix.answerID == stream.prefixes[0].answerID else {
            throw IngeekBLEFragmentError.streamIdentityChanged(frame.serial)
        }
        guard marker == stream.nextMarker else {
            throw IngeekBLEFragmentError.countdown(expected: stream.nextMarker, actual: marker)
        }
        guard stream.prefixes.count < limits.maxFragments,
              stream.prefixes.count < stream.expectedCount else {
            throw IngeekBLEFragmentError.fragmentLimit
        }
        stream.prefixes.append(prefix)
        stream.content.append(frame.observedPayload.dropFirst(6))
        stream.wireBytes += packet.count
        if marker == 1 {
            streams.removeValue(forKey: frame.serial)
            return stream.assembled
        }
        stream.nextMarker -= 1
        streams[frame.serial] = stream
        return nil
    }

    private func checkByteBudget(_ additional: Int) throws {
        // Subtraction avoids overflow even for caller-supplied extreme limits.
        let used = bufferedByteCount
        guard used <= limits.maxBufferedBytes,
              additional <= limits.maxBufferedBytes - used else {
            throw IngeekBLEFragmentError.byteLimit
        }
    }
}
