import Foundation

/// One atomic snapshot of the subscribed input reports, taken on the BLE queue.
public struct InputLink {
    public let hosts: [UUID]
    public let keyboard: Bool
    public let pointer: Bool

    public init(hosts: [UUID] = [], keyboard: Bool = false, pointer: Bool = false) {
        self.hosts = hosts
        self.keyboard = keyboard
        self.pointer = pointer
    }

    public var ready: UUID? { hosts.count == 1 && keyboard ? hosts.first : nil }
}

/// The grant is in memory only. An interrupted operation never survives a link loss,
/// even when the same grant can be used again after the phone resubscribes.
public struct ControlSession {
    public static let reconnectWindow: TimeInterval = 60
    public private(set) var peer: UUID?
    public private(set) var deadline: TimeInterval?
    public private(set) var generation = 0
    public private(set) var grant = 0
    public private(set) var recoveries = 0
    private var attachment: UInt64?
    private var requiresPointer = false

    public init() {}
    public var enabled: Bool { peer != nil && deadline == nil }
    public var reconnecting: Bool { deadline != nil }

    public mutating func enable(_ link: InputLink, usb: UInt64?) {
        guard let id = link.ready, peer == nil else { return }
        peer = id
        attachment = usb
        requiresPointer = link.pointer
        generation += 1
        grant += 1
    }

    public mutating func pause() {
        peer = nil
        deadline = nil
        attachment = nil
        requiresPointer = false
        generation += 1
        grant += 1
    }

    public mutating func update(_ link: InputLink, usb: UInt64?, videoValid: Bool,
                                access: Bool, now: TimeInterval) {
        guard let peer else { return }
        guard videoValid, access, attachment == nil || attachment == usb,
              link.hosts.isEmpty || link.hosts == [peer],
              deadline.map({ now < $0 }) ?? true else {
            pause()
            return
        }
        if link.ready == peer && (!requiresPointer || link.pointer) {
            if reconnecting {
                deadline = nil
                recoveries += 1
                generation += 1
            }
            requiresPointer = link.pointer
            return
        }
        guard attachment != nil else { pause(); return }
        if !reconnecting {
            deadline = now + Self.reconnectWindow
            generation += 1
        }
    }

    public func keepsStream(_ id: Int, now: TimeInterval) -> Bool {
        grant == id && peer != nil && (deadline.map { now < $0 } ?? true)
    }
}
