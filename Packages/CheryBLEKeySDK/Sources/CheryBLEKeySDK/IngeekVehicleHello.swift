import Foundation

/// Raw pre-auth vehicle information from the Android classic counterpart.
/// These are advertised values, not proof of active app configuration, authentication or Watch compatibility.
public struct IngeekVehicleHello: Equatable, Sendable {
    public enum Failure: Error { case invalidLength, peerError(UInt8) }
    public let raw: Data
    public let syncMask: UInt16
    public let securityKit: UInt8
    public let communicationMajor: UInt8
    public let communicationMinor: UInt8
    public let locationAlgorithmMajor: UInt8
    public let locationAlgorithmMinor: UInt8
    public let calibrationBrand: UInt8
    public let protocolMajor: UInt8
    public let protocolMinor: UInt8
    public let deviceType: UInt8
    public let slaveConnectionType: UInt8
    public let slaveModuleCount: UInt8
    public let availableSlaveModuleCount: UInt8
    public let advertisingType: UInt8
    public let locationType: UInt8
    public let personalizationType: UInt8
    public let syncLoginInfoType: UInt8
    public let rtcCalibrationType: UInt8
    public let vehicleAuthType: UInt8?
    /// Explicit local portability gate for the implemented classic probe, not an OEM acceptance rule.
    /// Unsynchronized raw capability bytes never authorize selecting a crypto implementation.
    public var allowsRecoveredClassicProbe: Bool {
        syncSecurityKit && syncCommunicationVersion && securityKit==1 && communicationMajor==1 && communicationMinor==0
    }
    public var syncSecurityKit: Bool {syncMask & 0x0001 != 0}
    public var syncCommunicationVersion: Bool {syncMask & 0x0002 != 0}
    public var syncProtocolVersion: Bool {syncMask & 0x0010 != 0}
    public var syncLocationAlgorithmVersion: Bool {syncMask & 0x0080 != 0}
    // Only these optional values may be used as synchronized capability inputs.
    public var synchronizedLocationType: UInt8? {syncAttributes ? locationType : nil}
    public var synchronizedAdvertisingType: UInt8? {syncAttributes ? advertisingType : nil}
    public var syncAttributes: Bool { syncMask & 0x100 != 0 }
    public var syncLiteAuth: Bool { syncMask & 0x800 != 0 }

    /// Source parser starts hello at whole-packet14: outer6 + response-prefix6 + two opaque bytes.
    /// Input must be the normalized reassembled response, never an individual radio fragment.
    public init(response: IngeekBLEAssembledResponse) throws {
        guard response.prefix.errorCode == 0 else { throw Failure.peerError(response.prefix.errorCode) }
        guard response.content.count >= 2, response.content.count <= 1026 else { throw Failure.invalidLength }
        try self.init(vehicleHello: Data(response.content.dropFirst(2)))
    }

    public init(vehicleHello: Data) throws {
        guard vehicleHello.count >= 30, vehicleHello.count <= 1024 else { throw Failure.invalidLength }
        let bytes = [UInt8](vehicleHello)
        let mask = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        guard mask & 0x800 == 0 || bytes.count >= 31 else { throw Failure.invalidLength }
        raw = vehicleHello; syncMask = mask
        securityKit = bytes[4]; communicationMajor = bytes[5]; communicationMinor = bytes[6]
        locationAlgorithmMajor = bytes[17]; locationAlgorithmMinor = bytes[18]; calibrationBrand = bytes[17] & 7
        protocolMajor = bytes[11]; protocolMinor = bytes[12]
        deviceType = bytes[19]; slaveConnectionType = bytes[20]
        slaveModuleCount = bytes[21]; availableSlaveModuleCount = bytes[22]
        advertisingType = bytes[23] & 15; locationType = bytes[23] >> 4
        personalizationType = bytes[24] & 15; syncLoginInfoType = bytes[24] >> 4
        rtcCalibrationType = bytes[25]
        vehicleAuthType = mask & 0x800 != 0 ? bytes[30] : nil
    }
}
