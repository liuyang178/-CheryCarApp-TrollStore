import Foundation

/// Plaintext layouts recovered from Android classic post-authentication requests.
/// No default permission, profile, calibration, enrollment, encryption or BLE dispatch.
/// Caller must establish the vehicle's effective configuration and authorized field sources.
public enum IngeekPostAuthenticationPayload {
    public enum Failure: Error {case invalidPhone, invalidFlags, invalidFieldWidth, exceedsSessionLimit}

    /// SET_PERSONALIZATION uses the first command byte followed by one-byte data length.
    /// The opaque byte must come from the authorized profile; bit meanings are vehicle specific.
    public static func personalization(profileByte: UInt8) -> Data {Data([0x52,1,profileByte])}

    /// Classic generateLoginInfo layout: 72-byte fixed body. Version fields are already encoded
    /// two-byte values supplied by the caller; this API never invents TA version or permissions.
    public static func loginV0(phone: String, userType: UInt8, permission: UInt8,
                               brandUTF8: Data, modelUTF8: Data, calibration: Data, tokenUTF8: Data,
                               taSDKVersion: Data, taVersion: Data, sdkVersion: Data) throws -> Data {
        try validate(phone:phone,userType:userType,permission:permission,brand:brandUTF8,model:modelUTF8,token:tokenUTF8)
        guard calibration.count<=10,taSDKVersion.count==2,taVersion.count==2,sdkVersion.count==2 else {throw Failure.invalidFieldWidth}
        var body=prefix(phone:phone,userType:userType,permission:permission,brand:brandUTF8,model:modelUTF8)
        body.append(padded(calibration,to:10));body.append(padded(tokenUTF8,to:4))
        body.append(taSDKVersion);body.append(taVersion);body.append(sdkVersion)
        return try command(body)
    }

    /// GATT-version-1 layout: fixed 52-byte prefix, variable calibration, four-byte token.
    /// Original SDK substitutes 15 zero bytes for missing calibration. The caller must supply
    /// an explicit nonempty value here so missing data cannot silently change vehicle settings.
    public static func loginV1(phone: String, userType: UInt8, permission: UInt8,
                               brandUTF8: Data, modelUTF8: Data, calibration: Data, tokenUTF8: Data) throws -> Data {
        try validate(phone:phone,userType:userType,permission:permission,brand:brandUTF8,model:modelUTF8,token:tokenUTF8)
        guard !calibration.isEmpty else {throw Failure.invalidFieldWidth}
        guard calibration.count<=181 else {throw Failure.exceedsSessionLimit}
        var body=prefix(phone:phone,userType:userType,permission:permission,brand:brandUTF8,model:modelUTF8)
        body.append(calibration);body.append(padded(tokenUTF8,to:4))
        return try command(body)
    }
    private static func validate(phone: String,userType: UInt8,permission: UInt8,brand: Data,model: Data,token: Data) throws {
        guard phone.utf8.count==11,phone.utf8.allSatisfy({48...57 ~= $0}) else {throw Failure.invalidPhone}
        guard userType<=15,permission<=15 else {throw Failure.invalidFlags}
        // Strict local policy: reject oversize fields rather than silently truncate the SDK's inputs.
        guard brand.count<=16,model.count<=24,token.count<=4 else {throw Failure.invalidFieldWidth}
    }
    private static func padded(_ data: Data,to width: Int) -> Data {data+Data(repeating:0,count:width-data.count)}
    private static func prefix(phone: String,userType: UInt8,permission: UInt8,brand: Data,model: Data) -> Data {
        Data(phone.utf8)+Data([(userType<<4)|permission])+padded(brand,to:16)+padded(model,to:24)
    }
    private static func command(_ body: Data) throws -> Data {
        guard body.count+2<=239 else {throw Failure.exceedsSessionLimit}
        return Data([0x54,UInt8(body.count)])+body
    }
}
