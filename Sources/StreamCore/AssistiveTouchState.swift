import Foundation
import CoreFoundation

public enum AssistiveTouchState {
    // A missing key may be represented as a CFBoolean false on older systems.
    // Only accept the numeric 0/1 response of a supported device.
    public static func decode(_ raw: AnyObject) -> Bool? {
        guard CFGetTypeID(raw) == CFNumberGetTypeID(), let n = raw as? NSNumber else { return nil }
        if n == 1 { return true }
        if n == 0 { return false }
        return nil
    }
}

/// Cache only for the lifetime of one USB attachment, never by user identity.
public struct USBReading {
    public private(set) var devices: [UInt64]?
    private var value: Bool?
    private var checkedAt: TimeInterval?
    public init() {}

    public mutating func attach(_ ids: [UInt64]?) {
        if devices != ids {
            value = nil
            checkedAt = nil
            devices = ids
        }
    }

    public mutating func record(_ setting: Bool?, for id: UInt64, now: TimeInterval) {
        guard devices == [id] else { return }
        value = setting
        checkedAt = now
    }

    public func current(at now: TimeInterval) -> Bool? {
        guard let stamp = checkedAt, now >= stamp, now - stamp < 20 else { return nil }
        return value
    }

    public func due(at now: TimeInterval, inspecting: Bool) -> UInt64? {
        guard let devices, devices.count == 1 else { return nil }
        let interval: Double = inspecting ? 2 : 12
        if let stamp = checkedAt, now >= stamp && now - stamp < interval { return nil }
        return devices[0]
    }
}
