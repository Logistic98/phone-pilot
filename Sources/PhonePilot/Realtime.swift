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

    func matches(_ buffer: CVPixelBuffer) throws -> Bool {
        let colors = try readColors(buffer, at:targets.map(\.point))
        return zip(targets,colors).allSatisfy { $0.matches($1) }
    }

    mutating func accepts(_ frame: (Int,CVPixelBuffer)) throws -> Bool {
        guard frame.0 > last else { return false }
        last = frame.0
        hits = try matches(frame.1) ? hits + 1 : 0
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
                    while try !gate.accepts(check()) {
                        guard now < deadline else { throw Failure("等待画面条件超时，未发送该步") }
                        Thread.sleep(forTimeInterval:0.006)
                    }
                }
                let ready = elapsed()
                var stop = Gate(targets:step.stopWhen)
                // A later step must depend on a change, never the old page.
                if i+1 < flow.steps.count {
                    let next = Gate(targets:flow.steps[i+1].when)
                    if try next.matches(check().1) { throw Failure("下一步条件已满足，请重新观察") }
                }
                if !stop.targets.isEmpty, try stop.matches(check().1) {
                    throw Failure("已满足停止条件，未开始移动")
                }
                var pos = step.start
                try position(pos.x,pos.y)
                let current = try check()
                if !step.when.isEmpty, try !gate.matches(current.1) { throw Failure("按下前画面条件已改变") }
                if !stop.targets.isEmpty, try stop.matches(current.1) {
                    throw Failure("按下前已满足停止条件，未开始移动")
                }
                stop.last = current.0
                let began = elapsed()
                pressed = true
                try mouseButton(true,delay:0)
                var stopped = false
                if step.path.isEmpty {
                    let end = now + step.duration
                    while now < end {
                        _ = try check()
                        Thread.sleep(forTimeInterval:max(0,min(0.012,end-now)))
                    }
                } else {
                    var motion = dragScale
                    var t = now + 0.018
                    segments: for segment in step.path {
                        let origin = pos
                        let end = t + segment.duration
                        var fraction = 0.0
                        while true {
                            let frame = try check()
                            if !stop.targets.isEmpty, try stop.accepts(frame) {
                                stopped = true
                                break segments
                            }
                            let progress = min(1,max(0,(now-t)/segment.duration))
                            let delta = progress-fraction
                            if delta > 0 {
                                try drag(&motion,dx:(segment.end.x-origin.x)*delta,dy:(segment.end.y-origin.y)*delta)
                                fraction = progress
                            }
                            if now >= end + segment.hold && fraction == 1 { break }
                            Thread.sleep(forTimeInterval:0.016)
                        }
                        pos = segment.end
                        t = end + segment.hold
                    }
                }
                try mouseButton(false,delay:0)
                pressed = false
                if !stopped && !step.path.isEmpty { try point(pos.x,pos.y,down:false,delay:0) }
                after = try check().0
                events.append(["readyMs":ready,"downMs":began,"upMs":elapsed(),"stopped":stopped,"after":after])
            }
            return ["sent":"flow","after":after,"events":events,"elapsedMs":elapsed()]
        } catch {
            if pressed { hid.releaseAll(peer) }
            return ["error":String(describing:error),"events":events,"elapsedMs":elapsed(),
                    "interruptedPress":pressed,"warning":"已停止，不会重放。请先核对当前画面。"]
        }
    }
}
