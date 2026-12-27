import CoreVideo
import Foundation
import StreamCore

// Only map the buffer on the requesting worker. A small patch makes edges
// and minor colour fluctuations less sensitive to a single pixel.
func readColors(_ buffer: CVPixelBuffer, at points: [FlowPoint]) throws -> [(Int,Int,Int)] {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
          CVPixelBufferLockBaseAddress(buffer,.readOnly) == kCVReturnSuccess else {
        throw Failure("无法读取实时画面")
    }
    defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure("画面不可用") }
    let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    return points.map { point in
        let x = min(w-1,Int(point.x * Double(w))), y = min(h-1,Int(point.y * Double(h)))
        var r = 0, g = 0, b = 0, n = 0
        for j in max(0,y-2)...min(h-1,y+2) {
            let row = base.advanced(by:j*stride).assumingMemoryBound(to:UInt8.self)
            for i in max(0,x-2)...min(w-1,x+2) {
                r += Int(row[i*4+2]); g += Int(row[i*4+1]); b += Int(row[i*4]); n += 1
            }
        }
        return (r/n,g/n,b/n)
    }
}

private struct Gate {
    let targets: [ColorTarget]
    var last = 0
    var hits = 0

    func matches(_ buffer: CVPixelBuffer, present: Bool = true) throws -> Bool {
        let colors = try readColors(buffer, at:targets.map(\.point))
        return zip(targets,colors).allSatisfy { $0.matches($1) == present }
    }

    mutating func accepts(_ frame: (Int,CVPixelBuffer), present: Bool = true) throws -> Bool {
        guard frame.0 > last else { return false }
        last = frame.0
        hits = try matches(frame.1,present:present) ? hits + 1 : 0
        return hits >= 2
    }
}

extension Controller {
    func latestPixels() throws -> (Int,CVPixelBuffer) {
        try live.pixels(token, atSize:firstFrameAtSize)
    }

    func perform(_ flow: Flow, connected: () -> Bool) -> JSON {
        let start = now
        var events = [JSON]()
        var pressed = false
        var after = 0
        func wait(_ deadline: Double, after frame: Int? = nil, acceptTarget: Bool = true) {
            live.waitForMotion(token,size:firstFrameAtSize,after:frame,until:deadline,acceptTarget:acceptTarget)
        }
        func elapsed() -> Int { Int((now-start)*1000) }
        func check() throws -> (Int,CVPixelBuffer) {
            guard connected(), hid.pointerReady == peer, now-start < 14 else {
                throw Failure("输入连接中断或超时")
            }
            return try latestPixels()
        }
        do {
            for (i,step) in flow.steps.enumerated() {
                var gate = Gate(targets:step.when,last:after)
                let deadline = now + step.timeout
                if !step.when.isEmpty {
                    while true {
                        let frame = try check()
                        guard now < deadline else { throw Failure("等待画面条件超时，未发送该步") }
                        if try gate.accepts(frame) { break }
                        wait(deadline,after:frame.0)
                    }
                }
                let ready = elapsed()
                let disappearance = !step.stopWhenGone.isEmpty
                var stop = Gate(targets:disappearance ? step.stopWhenGone : step.stopWhen)
                var verification = Gate(targets:step.verify)
                func validateStart(_ buffer: CVPixelBuffer) throws {
                    if !step.verify.isEmpty, try verification.matches(buffer) {
                        throw Failure("画面已包含预期结果，未发送点击")
                    }
                    if !stop.targets.isEmpty, try stop.matches(buffer) != disappearance {
                        throw Failure(disappearance ? "画面标记不完整，未开始移动" : "已满足停止条件，未开始移动")
                    }
                }
                // A later step must depend on a change, never the old page.
                if i+1 < flow.steps.count {
                    let next = Gate(targets:flow.steps[i+1].when)
                    if try next.matches(check().1) { throw Failure("下一步条件已满足，请重新观察") }
                }
                if !stop.targets.isEmpty || !step.verify.isEmpty { try validateStart(check().1) }
                var x = step.start.x, y = step.start.y
                try position(x,y)
                let current = try check()
                if !step.when.isEmpty, try !gate.matches(current.1) { throw Failure("按下前画面条件已改变") }
                try validateStart(current.1)
                stop.last = current.0
                pressed = true
                try mouseButton(true,delay:0)
                let began = elapsed()
                var stopped = false
                var corrections = 0
                var released = false
                if step.path.isEmpty {
                    let end = now + step.duration
                    while now < end {
                        _ = try check()
                        wait(end)
                    }
                } else {
                    var motion = dragScale
                    var t = now + 0.018
                    if step.steerable { try live.beginSteering(token,size:firstFrameAtSize,until:t+step.duration) }
                    defer { if step.steerable { live.endSteering() } }
                    segments: for segment in step.path {
                        let end = t + segment.duration + segment.hold
                        var fromX = x, fromY = y
                        var target = segment.end
                        var duration = segment.duration
                        var tick = t
                        let interval = 1.0 / 60
                        var holding = false
                        var lastTick = t
                        while true {
                            let frame = try check()
                            if !stop.targets.isEmpty, try stop.accepts(frame,present:!disappearance) {
                                stopped = true
                                break segments
                            }
                            let time = now
                            // Coalesce targets until the next HID tick. Otherwise a
                            // fast sender could keep restarting interpolation at zero.
                            if step.steerable, let change = live.takeSteering(acceptTarget:holding || time >= tick) {
                                guard let point = change.target else { released = true; break segments }
                                guard time < end else { released = true; break segments }
                                fromX = x
                                fromY = y
                                t = max(lastTick, time - interval)
                                target = point
                                duration = change.duration
                                tick = time
                                corrections += 1
                            }
                            // Anchor each tick to the start. Late HID submissions skip old
                            // positions instead of pushing all later deadlines back.
                            if time >= tick || time >= end {
                                let progress = min(time,end) >= t+duration ? 1 : max(0,(min(time,end)-t)/duration)
                                let nextX = fromX + (target.x-fromX)*progress
                                let nextY = fromY + (target.y-fromY)*progress
                                try drag(&motion,dx:nextX-x,dy:nextY-y)
                                x = nextX
                                y = nextY
                                if time >= end { break }
                                lastTick = time
                                holding = progress == 1
                                tick = holding ? end : min(t+duration,t+(floor((time-t)/interval)+1)*interval)
                            }
                            wait(min(tick,end),after:stop.targets.isEmpty ? nil : frame.0,acceptTarget:holding)
                        }
                        t = end
                    }
                }
                try mouseButton(false,delay:0)
                pressed = false
                let up = elapsed()
                // iOS can discard a repeated absolute origin after a relative drag.
                // Sync the last submitted position, including on early lift or steering.
                if x != step.start.x || y != step.start.y {
                    try point(x,y,down:false,delay:0)
                }
                after = step.verify.isEmpty ? try check().0 : live.frameNumber
                events.append(["readyMs":ready,"downMs":began,"upMs":up,"stopped":stopped,
                               "corrections":corrections,"released":released,"after":after])
                if !step.verify.isEmpty {
                    // The click has already been released. Missing video must not
                    // turn a verification failure into a failed delivery.
                    let deadline = now + step.verifyTimeout
                    var result: JSON = ["sent":"flow","after":after,"events":events,"verified":false]
                    verification.last = after
                    do {
                        while now < deadline {
                            let frame = try check()
                            if now >= deadline { break }
                            if try verification.accepts(frame) {
                                result["verified"] = true
                                result["verifiedFrame"] = frame.0
                                break
                            }
                            wait(deadline,after:frame.0)
                        }
                        if result["verifiedFrame"] == nil { result["timeout"] = true }
                    } catch {
                        result["observationError"] = String(describing:error)
                    }
                    if result["verifiedFrame"] == nil {
                        result["warning"] = "点击已发送，画面变化未确认。请检查当前状态，不要重放。"
                    }
                    result["elapsedMs"] = elapsed()
                    return result
                }
                if i+1 < flow.steps.count && !stop.targets.isEmpty && !stopped {
                    throw Failure("移动结束时未达到停止条件，未执行后续操作")
                }
            }
            return ["sent":"flow","after":after,"events":events,"elapsedMs":elapsed()]
        } catch {
            if pressed { hid.releaseAll(peer) }
            // Only resync on the next authorized command, never move on cancel.
            live.invalidatePosition(token:token)
            return ["error":String(describing:error),"events":events,"elapsedMs":elapsed(),
                    "interruptedPress":pressed,"warning":"已停止，不会重放。请先核对当前画面。"]
        }
    }
}
