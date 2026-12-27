import Foundation
import IOKit
import StreamCore

/// Poll connection presence independently of the camera permission. Only use
/// the temporary I/O registry id to invalidate results on unplug or replacement.
final class USBMonitor {
    static let shared = USBMonitor()
    private let queue = DispatchQueue(label:"PhonePilot.usb-state",qos:.utility)
    private let lock = NSLock()
    private var reading = USBReading()
    private var inspecting = false
    private var timer: DispatchSourceTimer?

    var snapshot: USBReading { lock.withLock { reading } }

    func recordVideo(for id: UInt64, at stamp: TimeInterval) {
        lock.withLock { reading.recordVideo(for:id, at:stamp) }
    }

    func start() {
        let source = DispatchSource.makeTimerSource(queue:queue)
        source.setEventHandler { [weak self] in self?.refresh() }
        source.schedule(deadline:.now(),repeating:1,leeway:.milliseconds(100))
        timer = source
        source.resume()
    }

    func setInspecting(_ visible: Bool) {
        queue.async {
            guard visible != self.inspecting else { return }
            self.inspecting = visible
            if visible { self.refresh() }
        }
    }

    private func refresh() {
        let ids = Self.attachments()
        let request = lock.withLock { () -> UInt64? in
            reading.update(ids)
            return reading.due(at:now,inspecting:inspecting)
        }
        guard let id = request else { return }
        let enabled = Self.query()
        let current = Self.attachments()
        lock.withLock {
            reading.update(current)
            reading.record(enabled,for:id,now:now)
        }
    }

    private static func attachments() -> [UInt64:DeviceFamily]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOUSBHostDevice"),&iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var ids: [UInt64:DeviceFamily] = [:]
        while true {
            let device = IOIteratorNext(iterator)
            guard device != 0 else { return ids }
            defer { IOObjectRelease(device) }
            let product = IORegistryEntryCreateCFProperty(device,"USB Product Name" as CFString,
                                                         kCFAllocatorDefault,0)?.takeRetainedValue() as? String
            guard let family = DeviceFamily(product:product),
                  let vendor = IORegistryEntryCreateCFProperty(device,"idVendor" as CFString,
                                            kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber,
                  vendor.intValue == 0x05ac else { continue }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(device,&id) == KERN_SUCCESS else { return nil }
            ids[id] = family
        }
    }

    // Run only the sibling helper from this installation. A missing symbol,
    // untrusted device, timeout or failed session must not interrupt preview.
    private static func query() -> Bool? {
        guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let child = Process()
        let pipe = Pipe()
        let done = DispatchSemaphore(value:0)
        child.executableURL = folder.appendingPathComponent("phonectl")
        child.arguments = ["--read-assistive-touch"]
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { _ in done.signal() }
        do { try child.run() } catch { return nil }
        if done.wait(timeout:.now()+3) != .success {
            if child.isRunning { child.terminate() }
            return nil
        }
        guard child.terminationStatus == 0,
              let bytes = try? pipe.fileHandleForReading.readToEnd() else { return nil }
        switch String(decoding:bytes,as:UTF8.self) {
        case "1\n": return true
        case "0\n": return false
        default: return nil
        }
    }
}
