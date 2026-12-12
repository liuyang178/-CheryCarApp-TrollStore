import Foundation

/// Single-connection, caller-driven classic handshake. Contains no CoreBluetooth or vehicle controls.
/// sessionVerified covers the cryptographic phase; location/personalization readiness is separate.
/// Use on one serial executor. Reset on disconnect; a GATT write acknowledgment is never auth success.
public final class IngeekClassicHandshake {
    public enum Failure: Error, Equatable {
        case invalidConfiguration, invalidState, invalidClock, timeout, invalidFrame, replyIdentity, peerError(UInt8), security
    }
    public enum State: Equatable {
        case idle, awaitingChallenge(UInt16), awaitingConfirmation(UInt16), sessionVerified, failed(Failure), cancelled
    }
    public enum ReplyPolicy {
        /// SDK dispatch selects parser by pending body answerSerial. Wire result/stage are not auth success.
        case sdkSerialOnly
        /// Additional local policy, not established as checks made by the Android SDK.
        case strictEcho
    }
    public private(set) var state: State = .idle
    public private(set) var session: IngeekSessionDerivation.Material?
    private let backend: IngeekClassicHandshakeBackend
    private let authPayload: Data
    private let mtu: Int
    private let timeout: TimeInterval
    private let replyPolicy: ReplyPolicy
    private var serial: UInt16
    private var assembler = IngeekBLEResponseAssembler()
    private var deadline: TimeInterval?
    private var lastTime: TimeInterval?

    /// timeout is application policy (not a claim about all native retry timers). No automatic resends.
    public init(authenticationPayload: Data, backend: IngeekClassicHandshakeBackend, mtu: Int,
                firstSerial: UInt16 = 1, timeout: TimeInterval = 5, replyPolicy: ReplyPolicy = .sdkSerialOnly) throws {
        guard !authenticationPayload.isEmpty, authenticationPayload.count <= 508, mtu > 9,
              (1...32767).contains(firstSerial), timeout.isFinite, timeout > 0 else { throw Failure.invalidConfiguration }
        self.authPayload = authenticationPayload; self.backend = backend; self.mtu = mtu
        self.serial = firstSerial; self.timeout = timeout; self.replyPolicy = replyPolicy
    }

    public func start(now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> [IngeekBLEFrame] {
        guard state == .idle else { throw Failure.invalidState }
        try clock(now)
        backend.reset()
        do {
            let outgoing = try request(id: 2, body: authPayload)
            try arm(now)
            state = .awaitingChallenge(outgoing[0].serial)
            return outgoing
        } catch {
            let failure = error as? Failure ?? .invalidFrame
            fail(failure); throw failure
        }
    }

    /// Returns the next outbound session request when challenge processing completes, otherwise nil.
    /// Caller decides whether to send returned frames. No transport action occurs in this type.
    public func receive(_ packet: Data, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> [IngeekBLEFrame]? {
        let expected: UInt16, requestID: UInt8
        switch state {
        case .awaitingChallenge(let value): expected = value; requestID = 2
        case .awaitingConfirmation(let value): expected = value; requestID = 3
        default: return nil
        }
        try clock(now)
        guard !expire(now) else { throw Failure.timeout }
        do {
            // Ignore another pending stream before allocating assembly storage.
            guard packet.count <= 3000 else { throw Failure.invalidFrame }
            let frame = try IngeekBLEFrame.decodeObservedPacket(packet)
            let prefix = try IngeekBLEResponsePrefix(frame.observedPayload)
            guard prefix.answerSerial == expected else { return nil }
            if case .strictEcho = replyPolicy {
                guard frame.messageID == 0x90, prefix.answerID == requestID else { throw Failure.replyIdentity }
            }
            guard let response = try assembler.observe(packet) else { return nil }
            guard response.prefix.errorCode == 0 else { throw Failure.peerError(response.prefix.errorCode) }
            // result and stage are retained by the assembler, not treated as crypto validation.
            if requestID == 2 {
                let body: Data
                do { body = try backend.makeSessionRequest(encryptedChallenge: response.content) }
                catch { throw Failure.security }
                guard body.count == 80 else { throw Failure.security }
                let outgoing = try request(id: 3, body: body)
                assembler.reset()
                try arm(now)
                state = .awaitingConfirmation(outgoing[0].serial)
                return outgoing
            }
            do {
                let material = try backend.verifySessionReply(response.content)
                guard [16, 32].contains(material.key.count), material.initialCounterSeed.count == 16 else { throw Failure.security }
                session = material
            }
            catch { throw Failure.security }
            backend.reset(); assembler.reset(); deadline = nil
            state = .sessionVerified
            return nil
        } catch {
            let failure = error as? Failure ?? .invalidFrame
            fail(failure)
            throw failure
        }
    }

    /// Caller must arrange a timer; receiving a packet also checks the same fixed deadline.
    @discardableResult
    public func checkTimeout(now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> Bool {
        guard deadline != nil else { return false }
        try clock(now)
        return expire(now)
    }

    public func cancel() { clear(); state = .cancelled }
    /// Retains the next serial to reduce accidental stale-response collisions on a reused instance.
    public func reset() { clear(); lastTime = nil; state = .idle }
    private func clear() { backend.reset(); assembler.reset(); session = nil; deadline = nil }
    private func fail(_ reason: Failure) { clear(); state = .failed(reason) }
    private func clock(_ now: TimeInterval) throws {
        guard now.isFinite, lastTime.map({ now >= $0 }) ?? true else { fail(.invalidClock); throw Failure.invalidClock }
        lastTime = now
    }
    private func arm(_ now: TimeInterval) throws {
        guard (now + timeout).isFinite else { throw Failure.invalidClock }
        deadline = now + timeout
    }
    private func expire(_ now: TimeInterval) -> Bool {
        guard let deadline, now >= deadline else { return false }
        fail(.timeout); return true
    }
    private func request(id: UInt8, body: Data) throws -> [IngeekBLEFrame] {
        let frames = try IngeekBLERequestFragmenter.fragment(body: body, messageID: id, serial: serial, mtu: mtu)
        serial = serial == 32767 ? 1 : serial + 1
        return frames
    }
}
