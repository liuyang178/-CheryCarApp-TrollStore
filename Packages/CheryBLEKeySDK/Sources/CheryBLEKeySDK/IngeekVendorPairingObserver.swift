#if canImport(ObjectiveC)
import Foundation
import ObjectiveC

/// Optional adapter for an already loaded, caller-owned IngeekDigitalKeyKit.
/// It observes callbacks only: it never loads a binary, initializes the SDK,
/// connects a vehicle, registers a device, or obtains key material.
///
/// Keep this observer alive while attached. Attach/detach on the main actor;
/// events run on the vendor callback queue, not necessarily the main queue.
/// Multiple observers form a forwarding chain. Detaching in any order skips
/// inactive observers when restoring the prior delegate.
public final class IngeekVendorPairingObserver {
    public enum Event: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        case code(vin: String, value: String)
        case paired(vin: String)
        case connected(vin: String)
        case failed(vin: String)
        case disconnected(vin: String)

        public var description: String {
            let name: String
            switch self {
            case .code: name = "code"
            case .paired: name = "paired"
            case .connected: name = "connected"
            case .failed: name = "failed"
            case .disconnected: name = "disconnected"
            }
            return "IngeekVendorPairingObserver.Event.\(name)([redacted])"
        }
        public var debugDescription: String { description }
    }

    public enum Failure: Error, Equatable {
        case unsupportedTarget
        case incompatibleDelegateAPI
        case delegateRegistrationFailed
        case delegateReplaced
        case unsupportedPreviousDelegate
    }

    private let receive: @Sendable (Event) -> Void
    private var kit: NSObject?
    private var proxy: IngeekPairingDelegateProxy?

    public init(receive: @escaping @Sendable (Event) -> Void) { self.receive = receive }

    @MainActor public var isAttached: Bool {
        guard let kit, let proxy, proxy.isActive,
              let access = try? IngeekPairingDelegateAccess(kit: kit) else { return false }
        return IngeekPairingDelegateProxy.contains(proxy, in: access.get(kit))
    }

    /// The runtime class must be IngeekDigitalKeyKit (or its subclass).
    /// In particular, this refuses IngeekSecureKeyKit: that object's delegate
    /// participates in the vendor's internal forwarding and must stay intact.
    @MainActor public func attach(to kit: NSObject) throws {
        guard let targetClass = NSClassFromString("IngeekDigitalKeyKit"), kit.isKind(of: targetClass) else {
            throw Failure.unsupportedTarget
        }
        let access = try IngeekPairingDelegateAccess(kit: kit)
        // NSProxy is not an NSObject subclass. Supporting its arbitrary message
        // forwarding would require a different ABI contract; do not silently
        // discard it by treating a failed NSObject cast as an empty delegate.
        if let previous = access.getRaw(kit), !IngeekPairingDelegateAccess.isNSObject(previous) {
            throw Failure.unsupportedPreviousDelegate
        }
        let current = access.get(kit)
        if self.kit === kit, let proxy, proxy.isActive {
            // An observer can be below another observer in the forwarding chain.
            guard IngeekPairingDelegateProxy.contains(proxy, in: current) else { throw Failure.delegateReplaced }
            return
        }
        detach()
        let installed = IngeekPairingDelegateProxy(previous: current, receive: receive)
        if let proto = NSProtocolFromString("IngeekSecureKeyDelegateEx") {
            class_addProtocol(IngeekPairingDelegateProxy.self, proto)
        }
        self.kit = kit
        proxy = installed
        access.set(kit, installed)
        guard access.get(kit) === installed else {
            installed.deactivate()
            self.kit = nil
            proxy = nil
            throw Failure.delegateRegistrationFailed
        }
    }

    /// Restores the previous live delegate only if our proxy is still installed.
    /// It never overwrites a delegate installed by somebody else afterwards.
    @MainActor public func detach() {
        guard let kit, let proxy else { return }
        proxy.deactivate()
        Self.restoreIfCurrent(kit: kit, proxy: proxy)
        self.kit = nil
        self.proxy = nil
    }

    deinit {
        guard let kit, let proxy else { return }
        proxy.deactivate()
        // UIKit/SDK delegate assignment is actor-bound even if the last reference
        // is released on a vendor callback queue. In-flight callbacks may finish.
        Task { @MainActor in Self.restoreIfCurrent(kit: kit, proxy: proxy) }
    }

    @MainActor private static func restoreIfCurrent(kit: NSObject, proxy: IngeekPairingDelegateProxy) {
        guard let access = try? IngeekPairingDelegateAccess(kit: kit), access.get(kit) === proxy else { return }
        access.set(kit, proxy.restorationTarget)
    }
}

/// Validates pointer/void ABI before invoking a vendor selector through its IMP.
private struct IngeekPairingDelegateAccess {
    private let getter: IMP
    private let setter: IMP
    private static let getSelector = NSSelectorFromString("delegate")
    private static let setSelector = NSSelectorFromString("setDelegate:")

    init(kit: NSObject) throws {
        guard let actualClass = object_getClass(kit),
              let get = class_getInstanceMethod(actualClass, Self.getSelector),
              let set = class_getInstanceMethod(actualClass, Self.setSelector),
              Self.matches(get, result: "@", arguments: ["@", ":"]),
              Self.matches(set, result: "v", arguments: ["@", ":", "@"]) else {
            throw IngeekVendorPairingObserver.Failure.incompatibleDelegateAPI
        }
        getter = method_getImplementation(get)
        setter = method_getImplementation(set)
    }

    func get(_ kit: NSObject) -> NSObject? {
        guard let raw = getRaw(kit), Self.isNSObject(raw) else { return nil }
        return raw as? NSObject
    }
    func getRaw(_ kit: NSObject) -> AnyObject? {
        typealias Function = @convention(c) (AnyObject, Selector) -> AnyObject?
        return unsafeBitCast(getter, to: Function.self)(kit, Self.getSelector)
    }
    func set(_ kit: NSObject, _ delegate: NSObject?) {
        typealias Function = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        // nil is still one argument; never call a setter as a zero-argument IMP.
        unsafeBitCast(setter, to: Function.self)(kit, Self.setSelector, delegate)
    }
    fileprivate static func matches(_ method: Method, result: String, arguments: [String]) -> Bool {
        guard method_getNumberOfArguments(method) == UInt32(arguments.count) else { return false }
        let copiedResult = method_copyReturnType(method)
        defer { free(copiedResult) }
        guard typeMatches(String(cString: copiedResult), expected: result) else { return false }
        for (index, expected) in arguments.enumerated() {
            guard let copied = method_copyArgumentType(method, UInt32(index)) else { return false }
            let actual = String(cString: copied)
            free(copied)
            guard typeMatches(actual, expected: expected) else { return false }
        }
        return true
    }
    static func isNSObject(_ value: AnyObject) -> Bool {
        var current: AnyClass? = object_getClass(value)
        while let cls = current {
            if cls === NSObject.self { return true }
            current = class_getSuperclass(cls)
        }
        return false
    }
    private static func typeMatches(_ actual: String, expected: String) -> Bool {
        actual == expected || (expected == "@" && actual.hasPrefix("@\""))
    }
}

/// Internal to support fake-kit ABI tests; not a separate public delegate API.
final class IngeekPairingDelegateProxy: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private let receive: @Sendable (IngeekVendorPairingObserver.Event) -> Void
    private weak var previousDelegate: NSObject?
    // Earlier observers need to survive middle-of-chain detach so forwarding and
    // restoration can reach the original weak delegate without resurrecting them.
    private let previousProxy: IngeekPairingDelegateProxy?

    init(previous: NSObject?, receive: @escaping @Sendable (IngeekVendorPairingObserver.Event) -> Void) {
        previousDelegate = previous
        previousProxy = previous as? IngeekPairingDelegateProxy
        self.receive = receive
        super.init()
    }
    var isActive: Bool { lock.withLock { active } }
    func deactivate() { lock.withLock { active = false } }
    private var previous: NSObject? { previousProxy ?? previousDelegate }
    var restorationTarget: NSObject? {
        guard let prior = previous as? IngeekPairingDelegateProxy else { return previous }
        return prior.isActive ? prior : prior.restorationTarget
    }
    static func contains(_ expected: IngeekPairingDelegateProxy, in current: NSObject?) -> Bool {
        guard let current = current as? IngeekPairingDelegateProxy else { return false }
        return current === expected || contains(expected, in: current.previous)
    }
    private func emit(_ event: IngeekVendorPairingObserver.Event) {
        // Do not hold the lock while client code runs (it can detach/reenter).
        if isActive { receive(event) }
    }
    private static func copiedText(_ value: AnyObject?) -> String? {
        guard let text = value as? String else { return nil }
        return String(decoding: text.utf8, as: UTF8.self)
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || previous?.responds(to: selector) == true
    }
    override func forwardingTarget(for selector: Selector!) -> Any? {
        if previous?.responds(to: selector) == true { return previous }
        return super.forwardingTarget(for: selector)
    }

    @objc(didReceivePairCode:vin:pairCode:)
    func didReceivePairCode(_ sender: AnyObject?, vin: AnyObject?, pairCode: AnyObject?) {
        let value = Self.copiedText(pairCode) ?? (pairCode as? NSNumber)?.stringValue
        if let vin = Self.copiedText(vin), let value { emit(.code(vin: vin, value: value)) }
        forward3(#selector(didReceivePairCode(_:vin:pairCode:)), sender, vin, pairCode)
    }
    @objc(didConnectToVehicle:vin:)
    func didConnectToVehicle(_ sender: AnyObject?, vin: AnyObject?) {
        if let vin = Self.copiedText(vin) { emit(.connected(vin: vin)) }
        forward2(#selector(didConnectToVehicle(_:vin:)), sender, vin)
    }
    @objc(didFailToConnectToVehicleWithError:vin:error:)
    func didFailToConnect(_ sender: AnyObject?, vin: AnyObject?, error: AnyObject?) {
        if let vin = Self.copiedText(vin) { emit(.failed(vin: vin)) }
        forward3(#selector(didFailToConnect(_:vin:error:)), sender, vin, error)
    }
    @objc(didDisconnectVehicleWithError:vin:error:)
    func didDisconnect(_ sender: AnyObject?, vin: AnyObject?, error: AnyObject?) {
        if let vin = Self.copiedText(vin) { emit(.disconnected(vin: vin)) }
        forward3(#selector(didDisconnect(_:vin:error:)), sender, vin, error)
    }
    @objc(didFinishPairing:)
    func didFinishPairing(_ vin: AnyObject?) {
        if let vin = Self.copiedText(vin) { emit(.paired(vin: vin)) }
        guard let previous, let actualClass = object_getClass(previous),
              let method = class_getInstanceMethod(actualClass, #selector(didFinishPairing(_:))),
              IngeekPairingDelegateAccess.matches(method, result: "v", arguments: ["@", ":", "@"]) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(method_getImplementation(method), to: Function.self)(previous, #selector(didFinishPairing(_:)), vin)
    }
    private func forward2(_ selector: Selector, _ a: AnyObject?, _ b: AnyObject?) {
        guard let previous, let actualClass = object_getClass(previous),
              let method = class_getInstanceMethod(actualClass, selector),
              IngeekPairingDelegateAccess.matches(method, result: "v", arguments: ["@", ":", "@", "@"]) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
        unsafeBitCast(method_getImplementation(method), to: Function.self)(previous, selector, a, b)
    }
    private func forward3(_ selector: Selector, _ a: AnyObject?, _ b: AnyObject?, _ c: AnyObject?) {
        guard let previous, let actualClass = object_getClass(previous),
              let method = class_getInstanceMethod(actualClass, selector),
              IngeekPairingDelegateAccess.matches(method, result: "v", arguments: ["@", ":", "@", "@", "@"]) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?) -> Void
        unsafeBitCast(method_getImplementation(method), to: Function.self)(previous, selector, a, b, c)
    }
}
#endif
