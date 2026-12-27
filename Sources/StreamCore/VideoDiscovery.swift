import Foundation

/// Called on the capture setup queue. The identifier is valid for one USB
/// attachment only. Never reset pairing or restart a healthy stream.
public struct VideoDiscovery {
    private var attachment: UInt64?
    private var retryAt: TimeInterval = 0
    private var resumeAt: TimeInterval?
    public init() {}

    public enum Step: Equatable {
        case scan, suspend, wait, resume
    }

    public mutating func poll(missing id: UInt64?, now: TimeInterval) -> Step {
        // Disconnect notifications can arrive synchronously after disabling
        // discovery. Restore it even if the cable was removed in the meantime.
        if let resumeAt {
            guard now >= resumeAt else { return .wait }
            self.resumeAt = nil
            return .resume
        }
        if attachment != id {
            attachment = id
            retryAt = now + 5
        }
        guard id != nil, now >= retryAt else { return .scan }
        retryAt = now + 15
        resumeAt = now + 0.5
        return .suspend
    }
}
