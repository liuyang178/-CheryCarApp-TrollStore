import Foundation

/// One explicitly selected Android-counterpart information query, not authentication or enrollment.
/// Only encodes/decodes data. Transport and manual user confirmation belong to the caller.
public struct IngeekInformationQuery {
    public enum Failure: Error { case invalidSerial, unsupportedWriteLength, packetTooLarge, peerError(UInt8) }
    public let serial: UInt16
    public let requestPackets: [Data]
    public private(set) var completed = false
    private var assembler = IngeekBLEResponseAssembler()

    /// Fixed 19-byte BleInformationRequest body recovered from the Android3.7.4 SDK.
    /// Device-info bytes and support mask remain source-profile values, not a claim of Watch capability.
    public static let counterpartBody = Data([0x01, 0x11, 0x00, 0x00, 0x0f, 0xff, 0x00, 0x00, 0x00,
                                             0x07, 0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00])

    public init(serial: UInt16, maximumWriteLength: Int) throws {
        guard (1...32767).contains(serial) else { throw Failure.invalidSerial }
        guard maximumWriteLength >= 8 else { throw Failure.unsupportedWriteLength }
        // With-response maximum may describe long writes rather than ATT MTU. Stay within ATT23.
        let valueLimit = min(maximumWriteLength, 20)
        self.serial = serial
        requestPackets = try IngeekBLERequestFragmenter.fragment(body: Self.counterpartBody,
            messageID: 0xff, serial: serial, mtu: valueLimit + 3).map { $0.encodeObservedPacket() }
    }

    /// Requires a matched complete response, with the SDK's six-byte repeated response prefix.
    /// Wrong serial/outer message is ignored before assembly. No retry, ACK or transmit is performed.
    public mutating func observe(_ packet: Data) throws -> IngeekVehicleHello? {
        guard !completed else { return nil }
        guard packet.count <= 3000 else { throw Failure.packetTooLarge }
        let frame = try IngeekBLEFrame.decodeObservedPacket(packet)
        guard frame.messageID == 0x90 else { return nil }
        let prefix = try IngeekBLEResponsePrefix(frame.observedPayload)
        guard prefix.answerSerial == serial else { return nil }
        guard let response = try assembler.observe(packet) else { return nil }
        guard response.prefix.errorCode == 0 else { throw Failure.peerError(response.prefix.errorCode) }
        let info = try IngeekVehicleHello(response: response)
        completed = true
        assembler.reset()
        return info
    }
}
