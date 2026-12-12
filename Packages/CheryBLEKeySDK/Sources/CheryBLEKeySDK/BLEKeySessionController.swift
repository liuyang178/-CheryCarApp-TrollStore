import Foundation
import Combine
import CoreBluetooth

// Local, foreground diagnostics only. Creating this model does not initialize Bluetooth.
// CoreBluetooth delegates use the explicitly configured main queue; preconcurrency
// preserves that Objective-C callback contract with MainActor-isolated view state.
@MainActor public final class BLEKeySessionController: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    public struct Candidate: Identifiable, Hashable {
        public let id: UUID
        public var name: String
        public var rssi: Int
        public var matchesHint: Bool
    }
    public struct Attribute: Identifiable {
        public let id = UUID()
        public let service: String
        public let characteristic: String?
        public let properties: String
        public let matchesHint: Bool
    }
    public struct InformationField: Identifiable {
        public let id: String
        public let value: String
    }
    private enum Purpose { case attributes, information, authentication }
    private enum QueryStage { case none, subscribing, sending, waiting }
    @Published public private(set) var candidates: [Candidate] = []
    @Published public private(set) var attributes: [Attribute] = []
    @Published public private(set) var information: [InformationField] = []
    @Published public private(set) var events: [String] = []
    @Published public private(set) var phase = BLEDiagnosticPhase.idle
    @Published public private(set) var receivedNotifications = 0
    @Published public private(set) var sentPackets = 0
    @Published public private(set) var status = "点击扫描后才会使用蓝牙" {
        didSet {
            let elapsed = String(format:"%.1f",Date().timeIntervalSince(startedAt))
            events.append("[+" + elapsed + "s] " + status)
            if events.count > 20 {events.removeFirst(events.count - 20)}
        }
    }
    @Published public private(set) var scanning = false
    @Published public private(set) var connecting = false
    private var startedAt = Date()
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var lastUpdates: [UUID: Date] = [:]
    private var selected: CBPeripheral?
    private var pendingServices: Set<ObjectIdentifier> = []
    private var scanRequested = false
    private var includeAll = false
    private var timeout: Task<Void, Never>?
    private var generation = UUID()
    private var purpose = Purpose.attributes
    private var pendingConnection: (id:UUID,purpose:Purpose)?
    private var queryStage = QueryStage.none
    private var handshake: IngeekClassicHandshake?
    private var deferredAuthenticationPackets: [Data] = []
    private var deferredAuthenticationBytes = 0
    @Published public private(set) var authorizationSubmitted = false
    @Published public private(set) var sessionConfirmationSubmitted = false
    @Published public private(set) var authenticationAttempted = false
    @Published public private(set) var authenticationVerified = false
    public var isAuthentication: Bool {purpose == .authentication}
    private var query: IngeekInformationQuery?
    private var requestPackets: [Data] = []
    private var nextPacket = 0
    private var awaitingWriteAcknowledgement = false
    private var queryWrite: CBCharacteristic?
    private var queryNotify: CBCharacteristic?
    private var queryWriteType = CBCharacteristicWriteType.withResponse
    private let identityNamespace: String
    private let authorizedNamespace: String
    /// No scan, key generation or network action occurs at construction.
    public init(identityNamespace: String = "cn.wfsever.CheryBLELab.identity.v1",
                authorizedNamespace: String = "cn.wfsever.CheryBLELab.authorized.v1") {
        self.identityNamespace = identityNamespace
        self.authorizedNamespace = authorizedNamespace
        super.init()
    }
    private let serviceHint = CBUUID(string: "FFF0")
    private let characteristicHints = [CBUUID(string: "FFF1"), CBUUID(string: "FFF2")]

    public func scan(showAll: Bool) {
        stop()
        candidates = []; attributes = []; information = []; peripherals = [:]; lastUpdates = [:]
        startedAt = Date()
        events = [];receivedNotifications = 0;sentPackets = 0;phase = .idle
        authorizationSubmitted = false; sessionConfirmationSubmitted = false; authenticationAttempted = false; authenticationVerified = false; purpose = .attributes
        includeAll = showAll
        scanRequested = true
        status = "等待蓝牙权限与状态"
        // Deliberately initialize only after the user taps Scan, never on view appearance.
        central = CBCentralManager(delegate: self, queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false])
        armTimeout(seconds: 15) { [weak self] in
            guard let self else { return }
            self.scanRequested = false
            self.central?.stopScan(); self.scanning = false
            self.status = "蓝牙尚未就绪，请检查权限后重试"
        }
    }

    public func stop() {
        let wasActive = central != nil || connecting || scanning
        generation = UUID(); timeout?.cancel(); timeout = nil
        scanRequested = false; scanning = false; connecting = false
        pendingConnection = nil
        pendingServices = []
        handshake?.cancel(); handshake = nil
        deferredAuthenticationPackets = []; deferredAuthenticationBytes = 0
        queryStage = .none; query = nil; requestPackets = []; nextPacket = 0
        awaitingWriteAcknowledgement = false; queryWrite = nil; queryNotify = nil
        let old = central
        central = nil
        old?.stopScan()
        selected?.delegate = nil
        if let selected { old?.cancelPeripheralConnection(selected) }
        selected = nil
        phase = .finished
        old?.delegate = nil
        peripherals = [:]
        if wasActive {status = "已停止，连接已释放"}
    }

    public func reportBackgroundStop() {status = "诊断因 App 进入后台而停止，请保持本页亮屏后重新扫描。"}

    public func connect(_ id: UUID) {
        guard !connecting else {return}
        startedAt = Date();events = [];information = [];attributes = []
        phase = .idle;receivedNotifications = 0;sentPackets = 0
        authenticationAttempted = false;authenticationVerified = false
        beginConnection(id, purpose: .attributes)
    }

    public func queryInformation(_ id: UUID) {
        startedAt = Date()
        authenticationAttempted = false; authenticationVerified = false
        events = [];information = [];attributes = [];phase = .idle;receivedNotifications = 0;sentPackets = 0
        beginConnection(id, purpose: .information)
    }

    // Explicit foreground experiment; never called from discovery or view appearance.
    public func authenticate(_ id: UUID) {
        guard !connecting else {return}
        startedAt = Date(); events = []; information = []; attributes = []
        phase = .idle; receivedNotifications = 0; sentPackets = 0
        authenticationAttempted = true; authenticationVerified = false
        beginConnection(id,purpose:.authentication)
    }

    private func beginConnection(_ id: UUID, purpose: Purpose) {
        authorizationSubmitted = false; sessionConfirmationSubmitted = false
        let elapsed = String(format:"%.1f",Date().timeIntervalSince(startedAt))
        events.append("[+" + elapsed + "s] 连接检查：管理器" + (central == nil ? "已释放" : "存在") + "，候选缓存" + (peripherals[id] == nil ? "缺失" : "存在"))
        guard !connecting else {status = "正在进行另一项诊断，请等待结束或先停止。";return}
        self.purpose = purpose
        guard let central else {
            prepareConnection(id,purpose:purpose)
            return
        }
        switch central.state {
        case .unknown,.resetting:
            prepareConnection(id,purpose:purpose);return
        case .poweredOff:
            phase = .finished;status = "蓝牙已关闭，请开启后重新扫描。";return
        case .unauthorized:
            phase = .finished;status = "蓝牙权限未开启，请在系统设置中允许。";return
        case .unsupported:
            phase = .finished;status = "当前设备不支持蓝牙诊断。";return
        case .poweredOn:break
        @unknown default:
            phase = .finished;status = "蓝牙状态暂不可用，请重新扫描。";return
        }
        // A service-only diagnosis intentionally retires its manager. Restore only
        // the exact user-selected peripheral identifier; never choose a nearby substitute.
        let cached = peripherals[id]
        let restored = cached ?? central.retrievePeripherals(withIdentifiers:[id]).first
        guard let peripheral = restored else {
            phase = .finished
            status = "未能恢复所选候选设备，请重新扫描后选择。";return
        }
        if cached == nil {status = "已恢复所选候选设备，准备重新连接"}
        peripherals[id] = peripheral
        timeout?.cancel(); central.stopScan(); scanning = false; scanRequested = false
        self.purpose = purpose
        attributes = []; information = []; pendingServices = []
        selected = peripheral; connecting = true; peripheral.delegate = self
        phase = .connecting
        status = purpose == .authentication ? "钥匙认证：连接并确认 FFF0 服务" : purpose == .information ? "实验查询：连接并确认 FFF0 服务" : "连接中，仅发现服务与特征"
        armStageTimeout(seconds:12)
        central.connect(peripheral, options: nil)
    }

    private func prepareConnection(_ id: UUID, purpose: Purpose) {
        stop()
        pendingConnection = (id,purpose)
        connecting = true;phase = .connecting
        status = "正在重新准备蓝牙连接，恢复所选候选设备"
        central = CBCentralManager(delegate:self,queue:.main,
            options:[CBCentralManagerOptionShowPowerAlertKey:false])
        armTimeout(seconds:12) { [weak self] in
            self?.finishConnection("蓝牙连接准备超时，请检查蓝牙权限后重新扫描。")
        }
    }

    private func armStageTimeout(seconds: UInt64) {
        armTimeout(seconds:seconds) { [weak self] in
            guard let self else {return}
            self.finishConnection(self.isAuthentication ? "钥匙认证阶段超时，已断开；不会自动重试。" : self.phase.timeoutMessage + " 已断开。")
        }
    }

    private func armTimeout(seconds: UInt64, action: @escaping @MainActor () -> Void) {
        timeout?.cancel()
        let token = generation
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            action()
        }
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        guard central.state == .poweredOn else {
            if central.state == .unknown || central.state == .resetting { return }
            let message: String
            switch central.state {
            case .unauthorized: message = "蓝牙权限未开启，请在系统设置中允许"
            case .poweredOff: message = "蓝牙已关闭，请在系统设置中开启"
            case .unsupported: message = "当前设备不支持蓝牙诊断"
            default: message = "蓝牙暂不可用，请重试"
            }
            stop(); status = message
            return
        }
        if let request = pendingConnection {
            pendingConnection = nil;connecting = false
            beginConnection(request.id,purpose:request.purpose)
            return
        }
        guard scanRequested else { return }
        scanRequested = false; scanning = true
        status = includeAll ? "扫描附近设备，10 秒后停止" : "扫描 CHR / FFF0 候选，10 秒后停止"
        // Name-prefix OR service matching requires a foreground, unfiltered scan.
        central.scanForPeripherals(withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        armTimeout(seconds: 10) { [weak self] in
            guard let self else { return }
            self.central?.stopScan(); self.scanning = false
            self.status = self.candidates.isEmpty ? "未发现候选，可尝试显示全部后重扫" : "扫描结束，点击候选可查看服务"
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.central === central, scanning else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "未命名设备"
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        let hint = name.uppercased().hasPrefix("CHR") || services.contains(serviceHint)
        guard includeAll || hint else { return }
        let id = peripheral.identifier
        let now = Date()
        if let last = lastUpdates[id], now.timeIntervalSince(last) < 1 { return }
        guard peripherals[id] != nil || candidates.count < 20 else { return }
        lastUpdates[id] = now; peripherals[id] = peripheral
        let item = Candidate(id: id, name: String(name.prefix(50)), rssi: RSSI.intValue, matchesHint: hint)
        if let index = candidates.firstIndex(where: { $0.id == id }) { candidates[index] = item }
        else { candidates.append(item) }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central, selected === peripheral, connecting else { return }
        phase = .discovering
        status = "正在发现服务与特征"
        armStageTimeout(seconds:10)
        peripheral.discoverServices(nil)
    }
    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, selected === peripheral else { return }
        finishConnection(failureMessage("连接失败，未执行任何钥匙操作",error))
    }
    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, selected === peripheral else { return }
        finishConnection(failureMessage("连接已中断，可重新扫描",error))
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard selected === peripheral, connecting else { return }
        guard error == nil else { finishConnection(failureMessage("服务发现失败，已断开",error)); return }
        let services = peripheral.services ?? []
        guard !services.isEmpty else { finishConnection("未发现服务，已断开"); return }
        pendingServices = Set(services.map(ObjectIdentifier.init))
        for service in services {
            attributes.append(Attribute(service: service.uuid.uuidString, characteristic: nil,
                properties: "服务", matchesHint: service.uuid == serviceHint))
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard selected === peripheral, connecting, pendingServices.contains(ObjectIdentifier(service)) else { return }
        guard error == nil else { finishConnection(failureMessage("特征发现未完成，已断开",error)); return }
        for characteristic in service.characteristics ?? [] {
            attributes.append(Attribute(service: service.uuid.uuidString,
                characteristic: characteristic.uuid.uuidString,
                properties: Self.properties(characteristic.properties),
                matchesHint: characteristicHints.contains(characteristic.uuid)))
        }
        pendingServices.remove(ObjectIdentifier(service))
        if pendingServices.isEmpty {
            if purpose == .information || purpose == .authentication { beginInformationQuery(peripheral) }
            else { finishConnection("发现完成，已断开；本次未执行钥匙认证") }
        }
    }

    private func beginInformationQuery(_ peripheral: CBPeripheral) {
        guard selected === peripheral, queryStage == .none else { return }
        let services = (peripheral.services ?? []).filter { $0.uuid == serviceHint }
        guard services.count == 1, let service = services.first else {
            finishConnection("未发现唯一 FFF0 服务，未发送请求"); return
        }
        let writes = (service.characteristics ?? []).filter { $0.uuid == CBUUID(string: "FFF1") }
        let notifies = (service.characteristics ?? []).filter { $0.uuid == CBUUID(string: "FFF2") }
        guard writes.count == 1, notifies.count == 1, let write = writes.first, let notify = notifies.first,
              notify.properties.contains(.notify) || notify.properties.contains(.indicate) else {
            finishConnection("FFF1 / FFF2 特征或通知属性不匹配，未发送"); return
        }
        let writeType: CBCharacteristicWriteType
        if write.properties.contains(.writeWithoutResponse) { writeType = .withoutResponse }
        else if write.properties.contains(.write) { writeType = .withResponse }
        else { finishConnection("FFF1 不支持写入，未发送"); return }
        do {
            if purpose == .authentication {
                // Load only. Never create/rotate identity, enroll, or download from this path.
                let identityStore = try IngeekTargetIdentityKeychain(namespace:identityNamespace)
                guard let identity = try IngeekTargetDeviceIdentity.loadExisting(backend:.recoveredAndroidSoftwareClassic,storage:identityStore),
                      let credential = try IngeekAuthorizedKeyStore(namespace:authorizedNamespace).load() else {
                    finishConnection("本机缺少已导入的钥匙材料，未发送认证请求"); return
                }
                let probe = try IngeekInformationQuery(serial:UInt16.random(in:1...32767),
                    maximumWriteLength:peripheral.maximumWriteValueLength(for:writeType))
                query = probe;requestPackets = probe.requestPackets
                // Keep pending serials distinct so delayed information replies cannot select auth parsing.
                let authSerial: UInt16 = probe.serial==32767 ? 1 : probe.serial+1
                handshake = try credential.makeHandshake(using:identity,
                    maximumWriteLength:peripheral.maximumWriteValueLength(for:writeType),firstSerial:authSerial)
            } else {
                let probe = try IngeekInformationQuery(serial: UInt16.random(in: 1...32767),
                    maximumWriteLength: peripheral.maximumWriteValueLength(for: writeType))
                query = probe; requestPackets = probe.requestPackets
            }
            nextPacket = 0
            queryWrite = write; queryNotify = notify; queryWriteType = writeType
            awaitingWriteAcknowledgement = false; queryStage = .subscribing
            phase = .subscribing
            status = isAuthentication ? "钥匙认证：等待 FFF2 通知订阅确认" : "实验查询：等待 FFF2 通知订阅确认"
            armStageTimeout(seconds:6)
            // CoreBluetooth manages notification/indication selection and CCCD itself.
            peripheral.setNotifyValue(true, for: notify)
        } catch { finishConnection(isAuthentication ? "本机钥匙校验或认证准备失败，未发送" : "当前写入上限无法构造信息查询，未发送") }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, connecting, purpose != .attributes,
              queryNotify === characteristic, queryStage == .subscribing else { return }
        guard error == nil, characteristic.isNotifying else {
            finishConnection(failureMessage("通知订阅失败，未发送请求",error)); return
        }
        if isAuthentication {
            do {
                guard let handshake else {throw IngeekClassicHandshake.Failure.invalidState}
                guard handshake.state == .idle, query != nil else {throw IngeekClassicHandshake.Failure.invalidState}
                status = "钥匙认证：先交换协议信息，尚未发送授权信息"
            } catch {finishConnection("认证启动失败，已断开"); return}
        } else {status = "实验查询：仅发送一次协议信息请求"}
        queryStage = .sending
        phase = isAuthentication ? .authenticating : .sending
        armStageTimeout(seconds:6)
        sendNextInformationPacket(peripheral)
    }

    private func sendNextInformationPacket(_ peripheral: CBPeripheral) {
        guard selected === peripheral, connecting, purpose != .attributes, queryStage == .sending,
              let write = queryWrite, queryNotify?.isNotifying == true,
              !awaitingWriteAcknowledgement else { return }
        while nextPacket < requestPackets.count {
            if queryWriteType == .withoutResponse && !peripheral.canSendWriteWithoutResponse { return }
            let packet = requestPackets[nextPacket]
            nextPacket += 1
            sentPackets += 1 // Advance before invoking CoreBluetooth; never re-send a packet.
            if queryWriteType == .withResponse { awaitingWriteAcknowledgement = true }
            if isAuthentication, query == nil, let state = handshake?.state {
                switch state {
                case .awaitingChallenge: authorizationSubmitted = true
                case .awaitingConfirmation: sessionConfirmationSubmitted = true
                default: break
                }
            }
            peripheral.writeValue(packet, for: write, type: queryWriteType)
            if queryWriteType == .withResponse { return }
        }
        queryStage = .waiting
        phase = isAuthentication ? .authenticating : .waiting
        if isAuthentication {
            // Fixed phase deadline is enforced by the handshake, including fragmented replies.
            armTimeout(seconds:query == nil ? 5 : 10) { [weak self] in self?.finishConnection("钥匙认证响应超时，已断开；不会自动重试。") }
            drainAuthenticationPackets(peripheral)
        } else {
            armStageTimeout(seconds:10)
            status = "实验查询：等待车辆协议信息"
        }
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard queryWriteType == .withoutResponse else { return }
        sendNextInformationPacket(peripheral)
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, connecting, purpose != .attributes, queryStage == .sending,
              queryWriteType == .withResponse, queryWrite === characteristic,
              awaitingWriteAcknowledgement else { return }
        guard error == nil else { finishConnection(failureMessage("请求写入失败，已断开；不会自动重试",error)); return }
        awaitingWriteAcknowledgement = false
        sendNextInformationPacket(peripheral)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, connecting, purpose != .attributes, queryNotify === characteristic,
              queryStage == .sending || queryStage == .waiting else {return}
        if isAuthentication {
            guard error == nil, let packet = characteristic.value else {finishConnection("钥匙认证通知接收失败，已断开"); return}
            receivedNotifications += 1
            guard packet.count <= 3000, deferredAuthenticationBytes + packet.count <= 8192,
                  deferredAuthenticationPackets.count < 64 else {finishConnection("认证响应超过本地上限，已断开"); return}
            deferredAuthenticationPackets.append(packet); deferredAuthenticationBytes += packet.count
            drainAuthenticationPackets(peripheral)
            return
        }
        guard nextPacket == requestPackets.count, var probe = query else {return}
        guard error == nil, let packet = characteristic.value else {
            finishConnection(failureMessage("协议信息接收失败，已断开",error)); return
        }
        receivedNotifications += 1
        do {
            let hello = try probe.observe(packet)
            query = probe
            guard let hello else { return }
            // Keep only capability fields in page memory, never raw protocol bytes or key material.
            func synchronized(_ value: String, _ enabled: Bool) -> String {
                enabled ? value : "未同步（原始 \(value)）"
            }
            information = [
                InformationField(id:"有效性说明",value:"仅采用同步标志启用的字段；未同步原值不能作为车辆配置。"),
                InformationField(id: "安全套件", value: synchronized(String(hello.securityKit),hello.syncSecurityKit)),
                InformationField(id: "通信版本", value: synchronized("\(hello.communicationMajor).\(hello.communicationMinor)",hello.syncCommunicationVersion)),
                InformationField(id: "定位算法版本", value: synchronized("\(hello.locationAlgorithmMajor).\(hello.locationAlgorithmMinor)",hello.syncLocationAlgorithmVersion)),
                InformationField(id: "标定品牌码", value: synchronized(String(hello.calibrationBrand),hello.syncLocationAlgorithmVersion)),
                InformationField(id: "协议版本", value: synchronized("\(hello.protocolMajor).\(hello.protocolMinor)",hello.syncProtocolVersion)),
                InformationField(id: "定位类型", value: synchronized(String(hello.locationType),hello.syncAttributes)),
                InformationField(id: "广播类型", value: synchronized(String(hello.advertisingType),hello.syncAttributes)),
                InformationField(id: "设备类型", value: synchronized(String(hello.deviceType),hello.syncAttributes)),
                InformationField(id: "从模块连接类型", value: synchronized(String(hello.slaveConnectionType),hello.syncAttributes)),
                InformationField(id: "从模块数量 / 可用", value: synchronized("\(hello.slaveModuleCount) / \(hello.availableSlaveModuleCount)",hello.syncAttributes)),
                InformationField(id: "同步标志", value: String(format: "0x%04X", hello.syncMask)),
                InformationField(id: "属性同步", value: hello.syncAttributes ? "是" : "否"),
                InformationField(id: "轻量认证同步", value: hello.syncLiteAuth ? "是" : "否"),
                InformationField(id: "个性化类型", value: synchronized(String(hello.personalizationType),hello.syncAttributes)),
                InformationField(id: "登录同步类型", value: synchronized(String(hello.syncLoginInfoType),hello.syncAttributes)),
                InformationField(id: "时钟校准类型", value: synchronized(String(hello.rtcCalibrationType),hello.syncAttributes)),
                InformationField(id: "车辆认证类型", value: hello.vehicleAuthType.map(String.init) ?? "未上报")
            ]
            finishConnection("实验查询完成，已断开；这不是钥匙认证成功")
        } catch { finishConnection("响应不符合本次实验查询，已断开；不会继续认证") }
    }
    private func drainAuthenticationPackets(_ peripheral: CBPeripheral) {
        guard selected === peripheral, connecting, isAuthentication, queryStage == .waiting,
              !awaitingWriteAcknowledgement, let handshake else {return}
        while !deferredAuthenticationPackets.isEmpty {
            let packet = deferredAuthenticationPackets.removeFirst()
            deferredAuthenticationBytes -= packet.count
            do {
                if var probe = query {
                    let hello = try probe.observe(packet);query = probe
                    guard let hello else {continue}
                    // Persist allowlisted capability values on rejection too. Never retain raw packets.
                    information = [
                        InformationField(id:"同步标志",value:String(format:"0x%04X",hello.syncMask)),
                        InformationField(id:"安全套件",value:"\(hello.securityKit)（\(hello.syncSecurityKit ? "已同步" : "未同步")）"),
                        InformationField(id:"通信版本",value:"\(hello.communicationMajor).\(hello.communicationMinor)（\(hello.syncCommunicationVersion ? "已同步" : "未同步")）"),
                        InformationField(id:"协议版本",value:"\(hello.protocolMajor).\(hello.protocolMinor)（\(hello.syncProtocolVersion ? "已同步" : "未同步")）"),
                        InformationField(id:"属性同步",value:hello.syncAttributes ? "是" : "否"),
                        InformationField(id:"定位类型",value:hello.syncAttributes ? "\(hello.locationType)" : "未同步（原始 \(hello.locationType)）"),
                        InformationField(id:"广播类型",value:hello.syncAttributes ? "\(hello.advertisingType)" : "未同步（原始 \(hello.advertisingType)）"),
                        InformationField(id:"授权信息发送",value:"尚未发送")]
                    guard hello.allowsRecoveredClassicProbe else {
                        let reason: String
                        if !hello.syncSecurityKit || !hello.syncCommunicationVersion {reason = "安全套件或通信版本未同步"}
                        else if hello.securityKit != 1 {reason = "本机尚未实现车辆选择的安全套件"}
                        else {reason = "车辆通信版本不在本次已实现范围"}
                        finishConnection(reason + "，已断开；未发送授权信息");return
                    }
                    information.append(InformationField(id:"认证前交换",value:"已通过本地配置检查；未据此启用定位或广播"))
                    if let index = information.firstIndex(where: {$0.id == "授权信息发送"}) {
                        information[index] = InformationField(id:"授权信息发送",value:"准备发送；以实际提交状态为准")
                    }
                    query = nil;deferredAuthenticationPackets = [];deferredAuthenticationBytes = 0
                    requestPackets = try handshake.start().map {$0.encodeObservedPacket()};nextPacket = 0
                    queryStage = .sending;phase = .authenticating
                    status = "协议交换完成，发送授权信息并等待挑战"
                    armStageTimeout(seconds:6);sendNextInformationPacket(peripheral)
                    return
                }
                if let outgoing = try handshake.receive(packet) {
                    // No packet from the previous flight is accepted as a reply to the next flight.
                    deferredAuthenticationPackets = []; deferredAuthenticationBytes = 0
                    requestPackets = outgoing.map {$0.encodeObservedPacket()}; nextPacket = 0
                    queryStage = .sending; phase = .authenticating
                    status = "钥匙认证：挑战已校验，发送会话确认"
                    armStageTimeout(seconds:6)
                    sendNextInformationPacket(peripheral)
                    return
                }
                if handshake.state == .sessionVerified {
                    authenticationVerified = true
                    finishConnection("会话密码校验通过，已主动断开；尚未验证无感解锁或点火权限")
                    return
                }
            } catch {
                let detail: String
                if let failure = error as? IngeekClassicHandshake.Failure {
                    switch failure {
                    case .peerError(let code):detail = "车辆返回错误码 \(code)"
                    case .security:detail = "挑战或会话密码校验失败"
                    case .timeout:detail = "认证响应超时"
                    default:detail = "响应格式或状态不符合本次认证"
                    }
                } else {detail = "本机认证处理失败"}
                finishConnection(detail + "，已断开；不会自动重试")
                return
            }
        }
    }

    private func failureMessage(_ message: String, _ error: Error?) -> String {
        guard let error = error as NSError? else {return message}
        let domain = ["CBErrorDomain","CBATTErrorDomain","NSPOSIXErrorDomain"].contains(error.domain) ? error.domain : "Bluetooth"
        return message + "（" + domain + " / \(error.code)）"
    }
    private func finishConnection(_ message: String) {
        // Retire this entire manager session so delayed callbacks cannot affect a retry.
        stop()
        status = message
    }
    public var diagnosticReport: String {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "未知"
        #if os(watchOS)
        let platform = "watchOS"
        #else
        let platform = "iOS/macOS"
        #endif
        var lines = ["小奇蓝牙诊断", "版本：" + version + " / " + platform,
                     "导出时间：" + ISO8601DateFormatter().string(from:Date()),
                     "阶段：" + phase.title, "状态：" + status,
                     "Auth2 已提交蓝牙写入：\(authorizationSubmitted ? "是" : "否")；Session3 已提交蓝牙写入：\(sessionConfirmationSubmitted ? "是" : "否")",
                     "发出分包：\(sentPackets)，收到通知：\(receivedNotifications)",
                     authenticationAttempted ? "说明：本次为手动钥匙认证实验；会话密码校验：\(authenticationVerified ? "通过" : "未通过")。未发送车辆控制指令。" : "说明：仅扫描/服务发现/协议信息查询，未进行钥匙认证或车控。", "", "进度记录"]
        lines += events.enumerated().map {"\($0.offset + 1). \($0.element)"}
        lines += ["", "服务与特征"]
        lines += attributes.map {"服务 \($0.service) / 特征 \($0.characteristic ?? "—") / \($0.properties)"}
        lines += ["", "协议信息"]
        lines += information.map {"\($0.id)：\($0.value)"}
        lines += ["", "未包含设备名称、设备标识、VIN、账号凭证、密钥或原始蓝牙报文。"]
        return lines.joined(separator:"\n")
    }

    private static func properties(_ value: CBCharacteristicProperties) -> String {
        var labels: [String] = []
        if value.contains(.read) { labels.append("可读") }
        if value.contains(.write) { labels.append("可写") }
        if value.contains(.writeWithoutResponse) { labels.append("无响应写") }
        if value.contains(.notify) { labels.append("通知") }
        if value.contains(.indicate) { labels.append("指示") }
        if value.contains(.broadcast) { labels.append("广播") }
        if value.contains(.authenticatedSignedWrites) { labels.append("签名写") }
        if value.contains(.extendedProperties) { labels.append("扩展属性") }
        return labels.isEmpty ? "属性 \(value.rawValue)" : labels.joined(separator: " · ")
    }
}
