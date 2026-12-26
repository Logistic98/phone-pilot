import Foundation
import StreamCore

let hid = HIDPeripheral.shared
let live = Live()
var now: Double { ProcessInfo.processInfo.systemUptime }

final class Live {
    private let lock = NSCondition()
    private var revision = 0, count = 0
    private var last = 0.0, analyzed = 0.0
    private var recognitionUntil = 0.0
    private var pointerTiming: [String:Double]?
    private var dimensions = [0,0]
    private var firstFrameAtSize = 0
    private var oppositeLandscape = false
    private var source = "等待 USB 连接"
    private var running = false
    private var control = ControlSession()
    private var link = InputLink()
    private var generation: Int { control.generation }
    private var enabled: Bool { control.enabled }
    private var usb: UInt64? {
        guard let ids = USBMonitor.shared.snapshot.devices, ids.count == 1 else { return nil }
        return ids.first
    }
    private var elements: [JSON] = []
    private var ocrFrame = 0
    private var timestamps = [Double]()
    private var fresh: Bool { running && last > 0 && now - last < 3 }
    var hasGrant: Bool { lock.withLock { control.peer != nil } }

    func streamGrant(_ token: Int) -> Int? {
        lock.withLock { enabled && fresh && token == generation ? control.grant : nil }
    }

    func keepsStream(_ grant: Int) -> Bool {
        lock.withLock { fresh && control.keepsStream(grant, now:now) }
    }
    var lastFrameTime: Double { lock.withLock { last } }

    private func clearInput() {
        lock.broadcast()
        recognitionUntil = 0
        pointerTiming = nil
        elements = []
        analyzed = 0
        ocrFrame = 0
        revision += 1
    }

    func reset(_ message: String, active: Bool = false) {
        let target = lock.withLock {
            let target = control.peer
            control.pause()
            clearInput()
            source = message
            running = active
            last = 0
            dimensions = [0,0]
            timestamps.removeAll()
            return target
        }
        if let target { hid.releaseAll(target) }
    }

    func pause() {
        let target = lock.withLock {
            let target = control.peer
            control.pause()
            clearInput()
            return target
        }
        if let target { hid.releaseAll(target) }
    }

    func enable() {
        guard Permissions.granted else { return }
        lock.withLock {
            guard fresh else { return }
            control.enable(link, usb:usb)
        }
    }

    // Also called synchronously on the Bluetooth queue. Never call into HID
    // while holding the session lock. Return the peer that needs a neutral report.
    func reconcile(_ changed: InputLink? = nil) -> UUID? {
        let allowed = Permissions.granted
        return lock.withLock {
            if let changed { link = changed }
            let old = generation
            let target = enabled ? control.peer : nil
            control.update(link, usb:usb, videoValid:fresh, access:allowed, now:now)
            guard old != generation else { return nil }
            clearInput()
            return target
        }
    }

    func check() {
        if let target = reconcile() { hid.releaseAll(target) }
    }

    func notePointer(token: Int, down: Double, up: Double) {
        lock.withLock {
            guard enabled, token == generation else { return }
            pointerTiming = ["downMs":(down * 10000).rounded()/10, "upMs":(up * 10000).rounded()/10]
        }
    }

    func requestRecognition(for seconds: Double = 1.2) {
        lock.withLock {
            guard enabled else { return }
            if now >= recognitionUntil {
                elements = []
                analyzed = 0
                ocrFrame = 0
            }
            recognitionUntil = max(recognitionUntil,now + seconds)
        }
    }

    var needsRecognition: Bool { lock.withLock { enabled && now < recognitionUntil } }

    // Wait under the same lock as publication so no wake-up is lost. Check
    // video freshness even when a stalled feed never produces another result.
    func waitForRecognition(after frame: Int, token: Int, until deadline: Double) {
        lock.lock()
        defer { lock.unlock() }
        while enabled && token == generation && fresh && ocrFrame <= frame {
            let remaining = min(deadline, last + 3) - now
            guard remaining > 0 else { return }
            _ = lock.wait(until: Date(timeIntervalSinceNow: remaining))
        }
    }

    func record(_ width: Int, _ height: Int) -> (Int, Int, Double)? {
        lock.withLock {
            guard running else { return nil }
            last = now
            count += 1
            if dimensions[0] != width || dimensions[1] != height {
                // A rotation invalidates screen coordinates, but not the USB session.
                dimensions = [width,height]
                firstFrameAtSize = count
                elements = []
                analyzed = 0
                ocrFrame = 0
                revision += 1
            }
            timestamps.append(last)
            timestamps.removeAll { last - $0 > 2 }
            return enabled ? (generation, count, last) : nil
        }
    }

    func recognize(_ data: [JSON], _ token: (Int,Int,Double)) {
        lock.withLock {
            guard enabled, generation == token.0, token.1 >= firstFrameAtSize, token.1 > ocrFrame else { return }
            if elements.map({$0["text"] as? String}) != data.map({$0["text"] as? String}) || analyzed == 0 {
                revision += 1
            }
            elements = data
            analyzed = token.2
            ocrFrame = token.1
            lock.broadcast()
        }
    }

    func reverseLandscape() -> Bool {
        lock.withLock {
            oppositeLandscape.toggle()
            return oppositeLandscape
        }
    }

    func lease(expectedSize: [Int]? = nil) throws -> (UUID,Int,Int,PointerAxes,PointerDrag) {
        return try lock.withLock {
            guard fresh else { throw Failure("USB 视频未就绪或已过期，请检查解锁和信任状态") }
            guard !control.reconnecting else { throw Failure("蓝牙正在自动重连，恢复后请重新观察画面") }
            guard let target = link.ready else { throw Failure("请确认蓝牙已连接到一台 iPhone") }
            guard enabled, target == control.peer else { throw Failure("已暂停，请在 PhonePilot 窗口允许控制") }
            if let expectedSize, dimensions != expectedSize { throw Failure("画面正在转向，请稍后再试") }
            let axes: PointerAxes = dimensions[0] > dimensions[1] ?
                (oppositeLandscape ? .oppositeLandscape : .landscape) : .portrait
            return (target, generation, firstFrameAtSize, axes, PointerDrag(width:dimensions[0],height:dimensions[1],axes:axes))
        }
    }

    func valid(_ token: Int, atSize firstFrame: Int? = nil) -> Bool {
        lock.withLock {
            enabled && fresh && token == generation && (firstFrame == nil || firstFrame == firstFrameAtSize)
        }
    }

    func status(vision: Bool = false) -> JSON {
        check()
        let bluetooth = hid.status
        return lock.withLock {
            let hosts = link.hosts.count, ready = link.ready != nil
            let hasPointer = ready && link.pointer
            let age = last == 0 ? -1 : Int((now - last)*1000)
            let fps = timestamps.filter { now - $0 < 2 }.count
            var r: JSON = ["usb": source, "live":fresh, "frames":count, "frameAgeMs":age,
                           "fps":Double(fps)/2, "size":dimensions, "bluetooth":bluetooth,
                           "inputMode":hasPointer ? "keyboard_pointer" : "keyboard",
                           "pointerReady":hasPointer, "peers":hosts, "hidReady":ready, "enabled":enabled, "revision":revision,
                           "ocrFrame":ocrFrame, "ocrAgeMs":analyzed == 0 ? -1 : Int((now-analyzed)*1000)]
            r["reconnecting"] = control.reconnecting
            r["reconnectCount"] = control.recoveries
            if let end = control.deadline { r["reconnectSeconds"] = max(0, Int(ceil(end - now))) }
            if let pointerTiming { r["lastMouseDispatch"] = pointerTiming }
            if vision && enabled && fresh && analyzed > 0 && now-analyzed < 3 { r["elements"] = elements }
            return r
        }
    }
}
