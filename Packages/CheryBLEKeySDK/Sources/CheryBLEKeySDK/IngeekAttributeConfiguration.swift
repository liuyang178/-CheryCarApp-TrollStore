import Foundation

/// Mirrors the Android attribute-sync precedence, without asserting effective iOS policy.
public struct IngeekAttributeConfiguration: Equatable, Sendable {
    public var locationType: UInt8
    public var advertisingType: UInt8
    public var personalizationType: UInt8
    public var rtcCalibrationType: UInt8
    public init(locationType: UInt8 = 0, advertisingType: UInt8 = 0, personalizationType: UInt8 = 0, rtcCalibrationType: UInt8 = 0) {
        self.locationType = locationType;self.advertisingType = advertisingType
        self.personalizationType = personalizationType;self.rtcCalibrationType = rtcCalibrationType
    }
    public func fillingUnspecified(from hello: IngeekVehicleHello) -> Self {
        guard hello.syncAttributes else {return self}
        var result = self
        if result.locationType == 0 {result.locationType = hello.locationType}
        if result.advertisingType == 0 {result.advertisingType = hello.advertisingType}
        if result.personalizationType == 0 {result.personalizationType = hello.personalizationType}
        if result.rtcCalibrationType == 0 {result.rtcCalibrationType = hello.rtcCalibrationType}
        return result
    }
}

/// Explicit Android host presets from CarApiServiceForBluetooth.configSDK*.
/// Not selected from unsynchronized vehicle attributes or from account/key type.
/// These are static compatibility candidates, not measured effective iOS/Watch configuration.
public enum IngeekAndroidHostPreset: CaseIterable, Sendable {
    case singlePeripheral, multiPeripheral, selfCalibratingMultiPeripheral
    public var gattVersion: UInt8 {1}
    public var attributes: IngeekAttributeConfiguration {
        let location: UInt8, advertising: UInt8
        switch self {
        case .singlePeripheral:location=2;advertising=1
        case .multiPeripheral:location=3;advertising=2
        case .selfCalibratingMultiPeripheral:location=6;advertising=3
        }
        // enableProfileSetting(false) -> NOT_SYNC1; setRtcCalibrationType(1).
        return IngeekAttributeConfiguration(locationType:location,advertisingType:advertising,
            personalizationType:1,rtcCalibrationType:1)
    }
}
