import Foundation

/// State for one explicitly started vendor-SDK connection attempt.
/// A code is exposed only for the exactly bound VIN and is never persisted here.
/// The caller decides which authorized VIN to bind; this state has no networking,
/// vehicle-permission checks, automatic pairing or proof of a usable vehicle key.
public struct IngeekPairingState: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Phase: Equatable, Sendable {
        case inactive
        case connecting
        case waitingForPairing
        case paired
        case connected
        case failed
    }

    public private(set) var phase: Phase = .inactive
    public private(set) var vin: String?
    public private(set) var code: String?

    public init() {}

    public mutating func begin(vin: String) {
        clear()
        guard !vin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        self.vin = vin
        phase = .connecting
    }

    /// Keep six ASCII digits intact, including leading zeros. Unknown or
    /// unrelated callbacks cannot replace the current vehicle's pairing code.
    @discardableResult
    public mutating func receive(code: String, vin: String) -> Bool {
        guard acceptsPairing(vin: vin), code.utf8.count == 6,
              code.utf8.allSatisfy({ (48...57).contains($0) }),
              self.code != code else { return false }
        self.code = code
        phase = .waitingForPairing
        return true
    }

    /// Bluetooth pairing is complete, but the SDK has not confirmed the
    /// vehicle connection or key session yet.
    @discardableResult
    public mutating func paired(vin: String) -> Bool {
        guard acceptsPairing(vin: vin) else { return false }
        code = nil
        phase = .paired
        return true
    }

    @discardableResult
    public mutating func connected(vin: String) -> Bool {
        finish(vin: vin, phase: .connected)
    }

    @discardableResult
    public mutating func failed(vin: String) -> Bool {
        finish(vin: vin, phase: .failed)
    }

    @discardableResult
    public mutating func disconnected(vin: String) -> Bool {
        guard !vin.isEmpty, self.vin == vin, phase == .connected else {
            return failed(vin: vin)
        }
        code = nil
        phase = .failed
        return true
    }

    public mutating func clear() {
        phase = .inactive
        vin = nil
        code = nil
    }

    /// Safe for diagnostics: neither the bound VIN nor the six-digit passkey is logged.
    public var description: String { "IngeekPairingState(phase: \(phase),[redacted])" }
    public var debugDescription: String { description }

    private func acceptsPairing(vin: String) -> Bool {
        !vin.isEmpty && self.vin == vin && (phase == .connecting || phase == .waitingForPairing)
    }

    private mutating func finish(vin: String, phase: Phase) -> Bool {
        guard acceptsPairing(vin: vin) || (!vin.isEmpty && self.vin == vin && self.phase == .paired) else { return false }
        code = nil
        self.phase = phase
        return true
    }
}
