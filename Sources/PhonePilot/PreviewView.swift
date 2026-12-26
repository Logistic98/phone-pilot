import AppKit
import StreamCore

/// One mouse press owns the input channel until release. Keep just the newest
/// drag position when the Bluetooth link is slower than the Mac mouse.
final class PreviewPress {
    private let lock = NSCondition()
    private let started = now
    private let start: CGPoint
    private var latest: CGPoint
    private var lifted: Double?
    private var cancelled = false

    init(_ point: CGPoint) { start = point; latest = point }

    func move(_ point: CGPoint?, end: Bool = false) {
        lock.withLock {
            defer { lock.signal() }
            guard let point else { cancelled = true; return }
            latest = point
            if end { lifted = now }
        }
    }

    // Mouse-up and cancellation bypass drag throttling. A stationary hold only
    // wakes periodically to check for loss of control or a change of orientation.
    private func next(after last: CGPoint, earliest: Double) -> (CGPoint,Double?,Bool) {
        lock.withLock {
            if !cancelled && lifted == nil && latest == last {
                _ = lock.wait(until:Date(timeIntervalSinceNow:0.1))
            }
            while !cancelled && lifted == nil && latest != last && now < earliest {
                _ = lock.wait(until:Date(timeIntervalSinceNow:earliest - now))
            }
            return (latest,lifted,cancelled)
        }
    }

    func send(using controller: Controller) throws {
        guard inputLock.try() else { throw Failure("正在执行其他操作，请稍后再试") }
        defer { inputLock.unlock() }
        let peer = controller.peer
        guard hid.pointerReady == peer else { throw Failure("蓝牙指针未连接，请检查配对") }
        guard !lock.withLock({ cancelled }) else { return }
        do {
            try controller.point(start.x,start.y,down:false,delay:Controller.pointerLead)
            guard !lock.withLock({ cancelled }) else { return }
            try controller.mouseButton(true,delay:0)
            let pressed = now
            var last = start
            var motion = controller.dragScale
            var earliest = pressed
            while true {
                let (point,up,stop) = next(after:last,earliest:earliest)
                guard !stop, live.valid(controller.token,atSize:controller.firstFrameAtSize),
                      hid.pointerReady == peer else { hid.releaseAll(peer); return }
                if last != point {
                    try controller.drag(&motion, dx:point.x-last.x, dy:point.y-last.y)
                    last = point
                    earliest = now + 0.012
                }
                if let up {
                    // Only very short clicks need a minimum down interval.
                    let remaining = pressed + 0.012 - now
                    if remaining > 0 { Thread.sleep(forTimeInterval:remaining) }
                    try controller.mouseButton(false,delay:0)
                    let released = now
                    try controller.point(last.x,last.y,down:false,delay:0)
                    live.notePointer(token:controller.token, down:pressed - started, up:released - up)
                    return
                }
            }
        } catch {
            hid.releaseAll(peer)
            throw error
        }
    }
}

final class PreviewView: NSView {
    var notice: ((String) -> Void)?
    private var video: CGSize = .zero
    private var enabled = false
    private var press: PreviewPress?
    private var originPoint: NSPoint = .zero
    private var dragged = false

    func configure(video: CGSize, enabled: Bool) {
        guard video != self.video || enabled != self.enabled else { return }
        cancelPress()
        self.video = video
        self.enabled = enabled
        window?.invalidateCursorRects(for:self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if enabled { addCursorRect(PreviewLayout.videoRect(in:bounds,video:video),cursor:.pointingHand) }
    }

    func cancelPress() {
        press?.move(nil)
        press = nil
    }

    override func mouseDown(with event: NSEvent) {
        let origin = convert(event.locationInWindow,from:nil)
        guard let point = PreviewLayout.phonePoint(origin,in:bounds,video:video), enabled else { return }
        do {
            let gesture = PreviewPress(point)
            let control = try Controller(expectedSize:[Int(video.width),Int(video.height)])
            originPoint = origin
            dragged = false
            press = gesture
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                var errorText: String?
                do { try gesture.send(using:control) } catch { errorText = String(describing:error) }
                let message = errorText
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.press === gesture else { return }
                    self.press = nil
                    if let message { self.notice?(message) }
                }
            }
        } catch { notice?(String(describing:error)) }
    }

    private func track(_ event: NSEvent, end: Bool) {
        guard let press else { return }
        let p = convert(event.locationInWindow,from:nil)
        if hypot(p.x - originPoint.x, p.y - originPoint.y) >= 3 { dragged = true }
        press.move(PreviewLayout.phonePoint(dragged ? p : originPoint,in:bounds,video:video),end:end)
    }

    private var lastScroll = 0.0

    override func scrollWheel(with event: NSEvent) {
        let origin = convert(event.locationInWindow,from:nil)
        guard enabled, press == nil, event.momentumPhase.isEmpty, event.scrollingDeltaY != 0,
              now - lastScroll >= 0.055,
              let point = PreviewLayout.phonePoint(origin,in:bounds,video:video) else { return }
        do {
            let controller = try Controller(expectedSize:[Int(video.width),Int(video.height)])
            let delta = event.scrollingDeltaY
            let magnitude = event.hasPreciseScrollingDeltas ? abs(delta) / 12 : abs(delta)
            let steps = (delta < 0 ? 1 : -1) * max(1,min(4,Int(magnitude.rounded())))
            let action = try Action(["op":"scroll","x":Double(point.x),"y":Double(point.y),"steps":steps])
            lastScroll = now
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                guard inputLock.try() else { return }
                defer { inputLock.unlock() }
                do { try controller.run(action) } catch {
                    let message = String(describing:error)
                    DispatchQueue.main.async { [weak self] in self?.notice?(message) }
                }
            }
        } catch { notice?(String(describing:error)) }
    }

    override func mouseDragged(with event: NSEvent) { track(event,end:false) }
    override func mouseUp(with event: NSEvent) { track(event,end:true) }
}
