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

public enum DeviceFamily: String {
    case phone = "iPhone", pad = "iPad"

    // Match the hardware product, never the owner's device name or the
    // aspect ratio of a video (both can change independently).
    public init?(product: String?) {
        guard let product else { return nil }
        if product == "iPhone" || product.hasPrefix("iPhone ") { self = .phone }
        else if product == "iPad" || product.hasPrefix("iPad ") { self = .pad }
        else { return nil }
    }

    public static func isScreen(model: String) -> Bool {
        model.contains("iOS") || model.contains("iPadOS") || DeviceFamily(product:model) != nil
    }

    public var landscapeKey: String { self == .pad ? "reverseLandscape.iPad" : "reverseLandscape" }
}

/// Cache only for the lifetime of one USB attachment, never by user identity.
public struct USBReading {
    public private(set) var devices: [UInt64]?
    public private(set) var family: DeviceFamily?
    public var multiple: Bool { (devices?.count ?? 0) > 1 }
    private var value: Bool?
    private var checkedAt: TimeInterval?
    public private(set) var lastVideoAt: TimeInterval?
    public init() {}

    public mutating func attach(_ ids: [UInt64]?, family kind: DeviceFamily? = nil) {
        let single = ids?.count == 1 ? kind : nil
        if devices != ids || family != single {
            value = nil
            checkedAt = nil
            lastVideoAt = nil
            devices = ids
            family = single
        }
    }

    public mutating func update(_ products: [UInt64:DeviceFamily]?) {
        attach(products?.keys.sorted(),family:products?.values.first)
    }

    public mutating func record(_ setting: Bool?, for id: UInt64, now: TimeInterval) {
        guard devices == [id] else { return }
        value = setting
        checkedAt = now
    }

    public mutating func recordVideo(for id: UInt64, at stamp: TimeInterval) {
        guard devices == [id], stamp > (lastVideoAt ?? 0) else { return }
        lastVideoAt = stamp
    }

    // A failed settings query must not prevent rediscovery after a video loss.
    // Recent video only permits a bounded discovery retry, never user input.
    public func missingVideo(active: Bool, at now: TimeInterval) -> UInt64? {
        guard !active, let devices, devices.count == 1 else { return nil }
        let recent = lastVideoAt.map { (0..<35).contains(now - $0) } ?? false
        return current(at:now) != nil || recent ? devices[0] : nil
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
