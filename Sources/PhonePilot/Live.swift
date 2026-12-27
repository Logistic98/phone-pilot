import Foundation
import CoreVideo
import StreamCore

let hid = HIDPeripheral.shared
let live = Live()
var now: Double { ProcessInfo.processInfo.systemUptime }

final class Live {
    private let lock = NSCondition()
    private var revision = 0, count = 0
    private var last = 0.0, analyzed = 0.0
    private var recognitionUntil = 0.0
    private var capacityWaits = 0, capacityTimeouts = 0, maxCapacityMs = 0
    private var lastInput = -Double.infinity
    var recentInput: Bool { lock.withLock { now - lastInput < 1 } }
    func noteInput(_ token: Int) {
        lock.withLock { if enabled && token == generation { lastInput = now } }
    }
    private var positioned = false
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
    private var latest: CVPixelBuffer?
    private var timestamps = [Double]()
    private var frameWaiters = 0
    private struct ActiveDrag {
        let id = UUID().uuidString
        let deadline: Double
        var seen: Int
        var pending: Steering?
        var releasing = false
    }
    private var drag: ActiveDrag?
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
        latest = nil
        drag = nil
        lock.broadcast()
        recognitionUntil = 0
        pointerTiming = nil
        lastInput = -Double.infinity
        positioned = false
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
        guard Permissions.granted, !USBMonitor.shared.snapshot.multiple else { return }
        lock.withLock {
            guard fresh else { return }
            control.enable(link, usb:usb)
        }
    }

    // Also called synchronously on the Bluetooth queue. Never call into HID
    // while holding the session lock. Return the peer that needs a neutral report.
    func reconcile(_ changed: InputLink? = nil) -> UUID? {
        let allowed = Permissions.granted && !USBMonitor.shared.snapshot.multiple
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

    func noteCapacity(wait: Double, timedOut: Bool) {
        lock.withLock {
            capacityWaits += 1
            if timedOut { capacityTimeouts += 1 }
            maxCapacityMs = max(maxCapacityMs,Int((wait * 1000).rounded()))
        }
    }

    func firstPosition(token: Int) -> Bool {
        lock.withLock {
            guard enabled && generation == token && !positioned else { return false }
            positioned = true
            return true
        }
    }

    func invalidatePosition(token: Int) {
        lock.withLock {
            if generation == token { positioned = false }
        }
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

    func record(_ width: Int, _ height: Int, buffer: CVPixelBuffer? = nil) -> (Int, Int, Double)? {
        lock.withLock {
            guard running else { return nil }
            last = now
            count += 1
            latest = enabled ? buffer : nil
            if dimensions[0] != width || dimensions[1] != height {
                // A rotation invalidates screen coordinates, but not the USB session.
                dimensions = [width,height]
                firstFrameAtSize = count
                drag = nil
                lock.broadcast()
                elements = []
                analyzed = 0
                ocrFrame = 0
                revision += 1
            }
            timestamps.append(last)
            timestamps.removeAll { last - $0 > 2 }
            if frameWaiters > 0 { lock.broadcast() }
            return enabled ? (generation, count, last) : nil
        }
    }

    // Wake only consumers waiting for a new frame or an updated target.
    // A short upper bound also detects a closed client when USB goes quiet.
    func waitForMotion(_ token: Int, size: Int, after frame: Int?, until deadline: Double,
                       acceptTarget: Bool = true) {
        lock.lock()
        if frame != nil { frameWaiters += 1 }
        defer {
            if frame != nil { frameWaiters -= 1 }
            lock.unlock()
        }
        let end = min(deadline, now + 0.032, last + 0.4)
        while enabled && generation == token && firstFrameAtSize == size &&
                (frame == nil || frame == count) &&
                (drag?.pending == nil || (!acceptTarget && drag?.releasing != true)) {
            let delay = end - now
            if delay <= 0 { break }
            _ = lock.wait(until:Date(timeIntervalSinceNow:delay))
        }
    }

    func beginSteering(_ token: Int, size: Int, until deadline: Double) throws {
        try lock.withLock {
            guard enabled, token == generation, firstFrameAtSize == size, drag == nil else {
                throw Failure("拖动已中断")
            }
            drag = ActiveDrag(deadline:deadline,seen:count-1)
        }
    }

    func endSteering() { lock.withLock { drag = nil } }

    // Called under lock both when enqueuing and after a slow HID write.
    private func freshSteeringFrame(_ frame: Int) -> Bool {
        guard frame > 0, frame <= count else { return false }
        let index = timestamps.count - 1 - (count - frame)
        return timestamps.indices.contains(index) && now - timestamps[index] <= 0.25
    }

    func steer(_ command: Steering) throws -> JSON {
        try lock.withLock {
            guard enabled, var active = drag, command.gesture == active.id, !active.releasing,
                  now < active.deadline else { throw Failure("手势已结束或不允许转向") }
            if command.target != nil {
                guard command.frame > active.seen, freshSteeringFrame(command.frame) else {
                    throw Failure("画面过期或指令乱序，请读取新帧")
                }
                active.seen = command.frame
            } else { active.releasing = true }
            active.pending = command
            drag = active
            lock.broadcast()
            return ["accepted":true,"remainingMs":max(0,Int((active.deadline-now)*1000))]
        }
    }

    func takeSteering(acceptTarget: Bool) -> Steering? {
        lock.withLock {
            guard let active = drag, let pending = active.pending,
                  acceptTarget || active.releasing else { return nil }
            drag?.pending = nil
            guard active.releasing || (now < active.deadline && freshSteeringFrame(pending.frame)) else { return nil }
            return pending
        }
    }

    private var steeringStatus: JSON? {
        guard let active = drag, !active.releasing, now < active.deadline else { return nil }
        return ["gesture":active.id,"remainingMs":max(0, Int((active.deadline-now)*1000))]
    }

    func steeringInfo(for frame: Int) -> JSON? {
        lock.withLock { frame == count ? steeringStatus : nil }
    }

    // A bounded reference to the newest USB buffer only. Never wait for a
    // decoder or Vision on the capture queue.
    func pixels(_ token: Int, atSize first: Int) throws -> (Int,CVPixelBuffer) {
        try lock.withLock {
            guard enabled, token == generation, first == firstFrameAtSize,
                  now - last < 0.4, let latest else { throw Failure("实时画面已失效，操作已停止") }
            return (count, latest)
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
            if dimensions[0] > dimensions[1] {
                firstFrameAtSize = count + 1
                latest = nil
                drag = nil
                lock.broadcast()
            }
            return oppositeLandscape
        }
    }

    private var pointerAxes: PointerAxes {
        .resolve(family:USBMonitor.shared.snapshot.family, landscape:dimensions[0] > dimensions[1],
                 reversed:oppositeLandscape)
    }

    func lease(expectedSize: [Int]? = nil) throws -> (UUID,Int,Int,PointerAxes,PointerDrag) {
        return try lock.withLock {
            guard fresh, count >= firstFrameAtSize else { throw Failure("USB 视频未就绪或已过期，请检查解锁和信任状态") }
            guard !control.reconnecting else { throw Failure("蓝牙正在自动重连，恢复后请重新观察画面") }
            guard let target = link.ready else { throw Failure("请确认蓝牙仅连接一台 iPhone 或 iPad") }
            guard enabled, target == control.peer else { throw Failure("已暂停，请在 PhonePilot 窗口允许控制") }
            if let expectedSize, dimensions != expectedSize { throw Failure("画面正在转向，请稍后再试") }
            let axes = pointerAxes
            return (target, generation, firstFrameAtSize, axes, PointerDrag(width:dimensions[0],height:dimensions[1],axes:axes))
        }
    }

    func valid(_ token: Int, atSize firstFrame: Int? = nil) -> Bool {
        lock.withLock {
            enabled && fresh && token == generation && (firstFrame == nil || firstFrame == firstFrameAtSize)
        }
    }

    var frameNumber: Int { lock.withLock { count } }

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
            r["hidBackpressure"] = ["waits":capacityWaits,"timeouts":capacityTimeouts,"maxWaitMs":maxCapacityMs]
            r["reconnecting"] = control.reconnecting
            r["reconnectCount"] = control.recoveries
            r["steering"] = steeringStatus
            // Installed CLI and running app can come from separate builds.
            r["flowFeatures"] = ["when", "stopWhen", "stopWhenGone", "steerable", "verify"]
            r["reverseLandscape"] = oppositeLandscape
            r["pointerMapping"] = pointerAxes.rawValue
            if let end = control.deadline { r["reconnectSeconds"] = max(0, Int(ceil(end - now))) }
            if let pointerTiming { r["lastMouseDispatch"] = pointerTiming }
            if vision && enabled && fresh && analyzed > 0 && now-analyzed < 3 { r["elements"] = elements }
            return r
        }
    }
}
