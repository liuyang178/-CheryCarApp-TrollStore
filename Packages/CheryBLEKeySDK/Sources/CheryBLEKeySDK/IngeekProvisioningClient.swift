import Foundation
import CryptoKit
import CoreFoundation

/// Explicit operations00→35→31 only. No BLE, activation, key sharing or operation32.
/// A session is bound to one account, application configuration and locally owned target identity.
public actor IngeekProvisioningClient {
    public typealias SessionPersistence = @Sendable (IngeekProvisioningSession) async throws -> Void
    private let configuration: IngeekProvisioningConfiguration
    private let transport: any IngeekProvisioningTransport
    private let persistSession: SessionPersistence?
    private let cipher: IngeekRequestParameterCipher
    private var credentials: IngeekProvisioningCredentials?
    private var session: IngeekProvisioningSession?
    private var active = false
    private var freshStatus: (vin:String,keyID:String,status:Int,time:TimeInterval)?
    private var currentStatus = IngeekProvisioningStatus("idle", message:"尚未初始化蓝牙钥匙 SDK")

    /// Restoring requires current account credentials; stale status35 grants are never restored.
    /// Persistence is called before each mutating request and after authorization rotation/outcomes.
    public init(configuration: IngeekProvisioningConfiguration,
                transport: any IngeekProvisioningTransport = IngeekProvisioningURLSessionTransport(),
                session: IngeekProvisioningSession? = nil,
                credentials: IngeekProvisioningCredentials? = nil,
                persistSession: SessionPersistence? = nil) throws {
        self.configuration = configuration; self.transport = transport; self.persistSession = persistSession
        cipher = try .init(fixedAPKTransportKey:configuration.transportKey)
        self.credentials = credentials
        if var saved = session {
            guard let credentials, saved.version == 1, saved.initializationAttempted,
                  (!["ready","statusRead","downloading","saved"].contains(saved.stage) || saved.initialized),
                  (!saved.initialized || !saved.authorization.isEmpty),
                  saved.binding == (try Self.binding(configuration,credentials,saved.target)),
                  Self.validHeader(saved.authorization, allowEmpty:true), saved.downloadAttempts.count <= 50,
                  saved.downloadAttempts.keys.allSatisfy(Self.validVIN),
                  ["initializing","ready","statusRead","downloading","saved","uncertain","rejected"].contains(saved.stage)
            else { throw IngeekProvisioningError.bindingMismatch }
            if saved.stage == "initializing" || saved.stage == "downloading" { saved.stage = "uncertain" }
            for (vin,state) in saved.downloadAttempts where state == "attempting" { saved.downloadAttempts[vin] = "uncertain" }
            self.session = saved
            currentStatus = .init(saved.stage,message:saved.stage == "uncertain" ? "上次请求结果不确定，不会重复初始化或下载" : "已恢复本机 SDK 会话，下载前须重新查询本车钥匙状态")
        }
    }
    public func exportSession() -> IngeekProvisioningSession? { session }
    public func status() -> IngeekProvisioningStatus {
        if currentStatus.stage == "statusRead" {
            guard let checked = freshStatus,
                  ProcessInfo.processInfo.systemUptime - checked.time >= 0,
                  ProcessInfo.processInfo.systemUptime - checked.time <= configuration.statusFreshness,
                  session?.downloadAttempts[checked.vin] == nil else {
                return .init("statusRead", vin:freshStatus?.vin, keyStatus:currentStatus.keyStatus,
                    message:"状态已过期或该车辆已有下载尝试；需要重新查询，禁止重复下载", allowsDownloadOverride:false)
            }
        }
        return currentStatus
    }

    public func initialize(for identity: IngeekTargetDeviceIdentity, credentials: IngeekProvisioningCredentials) async throws -> IngeekProvisioningStatus {
        try begin(); defer { active = false }
        let target = try identity.publicIdentity()
        let binding = try Self.binding(configuration,credentials,target)
        if let session {
            guard session.binding == binding else { throw IngeekProvisioningError.bindingMismatch }
            throw IngeekProvisioningError.alreadyAttempted
        }
        self.credentials = credentials
        session = .init(binding:binding,target:target,initializationAttempted:true,authorization:"",stage:"initializing",downloadAttempts:[:])
        currentStatus = .init("initializing",message:"正在初始化本机蓝牙钥匙 SDK")
        do {
            try await persist()
            var parameters = targetParameters(target)
            parameters["userid"] = credentials.dtspUserID; parameters["mobileNo"] = credentials.phone
            parameters["sign"] = configuration.applicationFingerprint
            _ = try await request(operation:"00",parameters:parameters,
                publicData:["userid":credentials.dtspUserID,"mobileNo":credentials.phone])
            guard !(session?.authorization.isEmpty ?? true) else { throw IngeekProvisioningError.malformedResponse }
            session?.initialized = true; session?.stage = "ready"
            currentStatus = .init("ready",message:"本机 SDK 初始化完成；尚未下载或认证车辆钥匙")
            try await persist()
            return currentStatus
        } catch {
            try await recordFailure(error,vin:nil)
            throw error
        }
    }

    public func keyStatus(vin: String) async throws -> IngeekProvisioningStatus {
        try begin(); defer { active = false }
        try ready(vin:vin)
        freshStatus = nil
        do {
            let response = try await request(operation:"35",parameters:["vin":vin])
            let clear = try clearPayload(response)
            if let returnedVIN = clear["vin"] { guard (returnedVIN as? String) == vin else { throw IngeekProvisioningError.bindingMismatch } }
            if let returnedUser = clear["userid"] { guard Self.userIDString(returnedUser) == credentials?.dtspUserID else { throw IngeekProvisioningError.bindingMismatch } }
            guard let state = Self.integer(clear["status"]) else { throw IngeekProvisioningError.malformedResponse }
            freshStatus = (vin,clear["keyId"] as? String ?? "",state,ProcessInfo.processInfo.systemUptime)
            currentStatus = .init("statusRead",vin:vin,keyStatus:state,message:Self.statusMessage(state),
                allowsDownloadOverride:session?.downloadAttempts[vin] == nil ? nil : false)
            session?.stage = "statusRead"; try await persist()
            return currentStatus
        } catch {
            currentStatus = .init("rejected",vin:vin,message:"钥匙状态查询未完成；不会自动重试")
            throw error
        }
    }

    /// Download is permitted only once after a fresh status1/2 for the same VIN.
    /// The decrypted response must match VIN/userId; RSA unwrap binds it to this local target.
    public func downloadAndSave(vin: String, identity: IngeekTargetDeviceIdentity, store: any IngeekProvisioningMaterialStore) async throws -> IngeekAuthorizedKeyImport.Receipt {
        try begin(); defer { active = false }
        try ready(vin:vin)
        guard let saved = session, let credentials else { throw IngeekProvisioningError.notInitialized }
        let target = try identity.publicIdentity()
        guard saved.binding == (try Self.binding(configuration,credentials,target)), saved.target == target else { throw IngeekProvisioningError.bindingMismatch }
        // Never call operation31 merely to discover that local material would be replaced.
        guard try store.load() == nil else { throw IngeekProvisioningError.existingMaterial }
        guard saved.downloadAttempts[vin] == nil else { throw IngeekProvisioningError.alreadyAttempted }
        guard let checked = freshStatus, checked.vin == vin,
              ProcessInfo.processInfo.systemUptime - checked.time >= 0,
              ProcessInfo.processInfo.systemUptime - checked.time <= configuration.statusFreshness else { throw IngeekProvisioningError.staleStatus }
        guard [1,2].contains(checked.status) else { throw IngeekProvisioningError.downloadNotAllowed }
        freshStatus = nil
        session?.downloadAttempts[vin] = "attempting"; session?.stage = "downloading"
        currentStatus = .init("downloading",vin:vin,message:"正在下载给本机身份的授权材料")
        do {
            try await persist()
            var parameters = targetParameters(target); parameters["vin"] = vin
            let response = try await request(operation:"31",parameters:parameters)
            let payload = try clearPayload(response)
            guard payload["vin"] as? String == vin,
                  Self.userIDString(payload["userid"]) == credentials.dtspUserID else { throw IngeekProvisioningError.bindingMismatch }
            if let device = payload["deviceId"] { guard device as? String == target.deviceID else { throw IngeekProvisioningError.bindingMismatch } }
            var material: [String:String] = [:]
            for key in ["vckInfo","df","encKey"] {
                guard let field = payload[key] as? String else { throw IngeekProvisioningError.malformedResponse }
                material[key] = field
            }
            let record: [String:Any] = ["version":1,"targetFingerprint":target.fingerprint,"targetDeviceID":target.deviceID,
                "vin":vin,"accountPhone":credentials.phone,"downloadedAt":ISO8601DateFormatter().string(from:Date()),"payload":material]
            let credential = try IngeekAuthorizedKeyImport(data:Self.encode(record))
            // Local verification includes recipient RSA unwrap, carrier integrity and account phone.
            _ = try credential.verify(using:identity)
            let receipt = try store.save(credential,identity:identity)
            session?.downloadAttempts[vin] = "saved"; session?.stage = "saved"
            currentStatus = .init("saved",vin:vin,message:"本机材料校验并保存完成；尚未验证实车钥匙会话")
            try await persist()
            return receipt
        } catch {
            try await recordFailure(error,vin:vin)
            throw error
        }
    }

    private func begin() throws { guard !active else { throw IngeekProvisioningError.busy }; active = true }
    private func ready(vin: String) throws {
        guard Self.validVIN(vin) else { throw IngeekProvisioningError.invalidVIN }
        guard let session, session.initialized, !session.authorization.isEmpty, credentials != nil else { throw IngeekProvisioningError.notInitialized }
    }
    private func persist() async throws {
        guard let session, let persistSession else { return }
        do { try await persistSession(session) } catch { throw IngeekProvisioningError.storage }
    }
    private func recordFailure(_ error: Error, vin: String?) async throws {
        let definite: Bool
        switch error {
        case IngeekProvisioningError.business: definite = true
        case IngeekProvisioningError.http(let code): definite = (400..<500).contains(code)
        default: definite = false
        }
        let stage = definite ? "rejected" : "uncertain"
        if let vin { session?.downloadAttempts[vin] = stage }
        session?.stage = stage
        currentStatus = .init(stage,vin:vin,message:definite ? "服务器拒绝本次请求；不会自动重复初始化或下载" : "请求结果不确定；不会重复初始化或下载，请先核实状态")
        try await persist()
    }
    private func targetParameters(_ target: IngeekTargetPublicIdentity) -> [String:String] {
        ["deviceId":target.deviceID,"taUUID":target.taUUID,"teeUUID":target.teeUUID,
         "system":configuration.system,"model":configuration.model,"brand":configuration.brand]
    }
    private func request(operation: String, parameters: [String:String], publicData: [String:String]? = nil) async throws -> [String:Any] {
        guard ["00","35","31"].contains(operation), let saved = session, let credentials else { throw IngeekProvisioningError.notInitialized }
        let generation = saved.binding
        let protected = try cipher.encryptUTF8(Self.encode(parameters))
        var body: [String:Any] = ["operation":operation,"parameters":protected]
        if let publicData { body["publicData"] = publicData }
        let millis = Int64(Date().timeIntervalSince1970 * 1000)
        var headers = ["Content-type":"application/json","Service-Type":"vck.service","User-Agent":"vck.product.1.0",
            "App-Token":credentials.sdkToken,"CompanyId":"1","App-Session":"0000","AppId":configuration.appID,
            "Cookie":"userid=\(credentials.dtspUserID); usersig=\(credentials.sdkToken)",
            "X-Ingeek-RootId":"default\(millis)-\(credentials.dtspUserID)-\(millis/3600000)-\(Int.random(in:0..<100))",
            "X-Ingeek-UserId":credentials.dtspUserID,"X-Ingeek-DeviceId":saved.target.deviceID,
            "X-Ingeek-Date":"0","X-Ingeek-Color":"orange","Nonce":"0","Signature":"0","X-Ingeek-SDK-Version":"3.0.9"]
        if operation != "00" { headers["Authorization"] = saved.authorization }
        let response: IngeekProvisioningHTTPResponse
        do { response = try await transport.request(url:configuration.endpoint,headers:headers,body:Self.encode(body),timeout:20) }
        catch { throw IngeekProvisioningError.transport }
        guard session?.binding == generation else { throw IngeekProvisioningError.bindingMismatch }
        // Original SDK rotates this header before interpreting HTTP/body/business results.
        if let authorization = response.headers.first(where:{$0.key.caseInsensitiveCompare("Authorization") == .orderedSame})?.value,
           !authorization.isEmpty {
            guard Self.validHeader(authorization) else { throw IngeekProvisioningError.malformedResponse }
            session?.authorization = authorization; try await persist()
        }
        guard !response.bodyReadFailed else { throw IngeekProvisioningError.transport }
        guard !response.bodyExceededLimit, response.body.count <= 131072 else { throw IngeekProvisioningError.responseTooLarge }
        guard response.status == 200 else { throw IngeekProvisioningError.http(response.status) }
        guard let envelope = try? JSONSerialization.jsonObject(with:response.body) as? [String:Any], let code = Self.integer(envelope["code"]) else { throw IngeekProvisioningError.malformedResponse }
        guard code == 0 else { throw IngeekProvisioningError.business(code) }
        return envelope
    }
    private func clearPayload(_ response: [String:Any]) throws -> [String:Any] {
        guard let data = response["data"] as? [String:Any], let carrier = data["resData"] as? String else { throw IngeekProvisioningError.malformedResponse }
        let clear = try cipher.decryptUTF8(carrier)
        guard let payload = try JSONSerialization.jsonObject(with:clear) as? [String:Any] else { throw IngeekProvisioningError.malformedResponse }
        return payload
    }
    private static func encode(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys,.withoutEscapingSlashes]) }
    private static func binding(_ config: IngeekProvisioningConfiguration, _ credentials: IngeekProvisioningCredentials, _ target: IngeekTargetPublicIdentity) throws -> String {
        let input: [String:String] = ["endpoint":config.endpoint.absoluteString,"appID":config.appID,
            "applicationFingerprint":config.applicationFingerprint,"transportKeySHA256":SHA256.hash(data:config.transportKey).map {String(format:"%02x",$0)}.joined(),
            "system":config.system,"model":config.model,"brand":config.brand,"phone":credentials.phone,"userId":credentials.dtspUserID,
            "targetDeviceID":target.deviceID,"targetFingerprint":target.fingerprint]
        return SHA256.hash(data:try encode(input)).map {String(format:"%02x",$0)}.joined()
    }
    private static func validHeader(_ value: String, allowEmpty: Bool = false) -> Bool {
        (allowEmpty || !value.isEmpty) && value.utf8.count <= 8192 && !value.utf8.contains(13) && !value.utf8.contains(10)
    }
    private static func validVIN(_ vin: String) -> Bool { vin.range(of:"^[A-HJ-NPR-Z0-9]{17}$",options:.regularExpression) != nil }
    private static func userIDString(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !["f","d"].contains(String(cString:number.objCType)) else { return nil }
        return number.stringValue
    }
    private static func integer(_ value: Any?) -> Int? {
        if let string = value as? String { return Int(string) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite,
              number.doubleValue.rounded() == number.doubleValue else { return nil }
        return Int(exactly:number.doubleValue)
    }
    private static func statusMessage(_ code: Int) -> String {
        switch code {
        case 0: return "本车暂无可下载钥匙"
        case 1,2: return "本车钥匙状态允许下一步下载；尚未验证实车认证"
        case 3: return "钥匙已撤销"
        case 4: return "钥匙已过期"
        case 5: return "钥匙已冻结"
        case 6: return "钥匙无效"
        default: return "未知钥匙状态，禁止下载"
        }
    }
}
