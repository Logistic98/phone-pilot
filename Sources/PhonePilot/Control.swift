import Foundation
import StreamCore

let inputLock = NSLock()

struct Controller {
    // Keep movement ahead of the button report, without adding a full click delay.
    static let pointerLead: Double = 0.008
    let peer: UUID
    let token: Int
    let firstFrameAtSize: Int
    let axes: PointerAxes
    let dragScale: PointerDrag

    init(expectedSize: [Int]? = nil) throws {
        (peer,token,firstFrameAtSize,axes,dragScale) = try live.lease(expectedSize:expectedSize)
    }

    private func send(_ report: ReportID, _ bytes: [UInt8], delay: Double = 0.045) throws {
        let pointer = report == .absolutePointer || report == .relativeMouse
        // A false updateValue means CoreBluetooth did not accept this report.
        // Wait only on rejection and never restart a gesture on recovery.
        let start = now
        let release = report == .relativeMouse && bytes == [0,0,0,0]
        let deadline = start + (release ? 0.24 : 0.18)
        var waited = false
        repeat {
            guard live.valid(token, atSize:pointer ? firstFrameAtSize : nil) else {
                throw Failure(pointer ? "操作已中断，请检查控制状态并重新读取当前画面" : "interrupted")
            }
            if hid.send(report, bytes, to:peer, valid:{ live.valid(token, atSize:pointer ? firstFrameAtSize : nil) }) {
                live.noteInput(token)
                if waited { live.noteCapacity(wait:now-start, timedOut:false) }
                if delay > 0 { Thread.sleep(forTimeInterval:delay) }
                return
            }
            waited = true
            hid.waitForCapacity(until:deadline)
        } while now < deadline
        live.noteCapacity(wait:now-start, timedOut:true)
        throw Failure("蓝牙发送超时，输入已中断。请先检查画面，不要重复发送。")
    }

    private func stroke(_ key: Keymap.Stroke) throws {
        let mask = key.modifiers
        if mask != 0 { try send(.keyboard, [mask,0,0,0,0,0,0,0]) }
        try send(.keyboard, [mask,0,key.code,0,0,0,0,0])
        try send(.keyboard, [0,0,0,0,0,0,0,0])
    }

    func mouseButton(_ down: Bool, delay: Double) throws {
        try send(.relativeMouse, [down ? 1 : 0,0,0,0], delay:delay)
    }

    func drag(_ motion: inout PointerDrag, dx: Double, dy: Double) throws {
        for report in motion.move(dx:dx, dy:dy) {
            try send(.relativeMouse, report, delay:0)
        }
    }

    func point(_ x: Double, _ y: Double, down: Bool, delay: Double) throws {
        let (u,v) = axes.devicePoint(x,y)
        let a = Int((u * Double(HIDReportMap.absoluteMax)).rounded())
        let b = Int((v * Double(HIDReportMap.absoluteMax)).rounded())
        try send(.absolutePointer, [down ? 1 : 0,UInt8(a&255),UInt8(a>>8),UInt8(b&255),UInt8(b>>8)], delay: delay)
    }

    func position(_ x: Double, _ y: Double) throws {
        // A cancelled relative drag may leave iOS ignoring the previous absolute
        // origin. Wake it near the new target, then position before any press.
        do {
            if live.firstPosition(token:token) {
                let near = x < 0.5 ? x + 0.002 : x - 0.002
                try point(near,y,down:false,delay:0.05)
            }
            try point(x,y,down:false,delay:0.016)
        } catch {
            live.invalidatePosition(token:token)
            throw error
        }
    }

    func run(_ a: Action) throws {
        switch a.name {
        case "home":
            if hid.consumerReady == peer {
                try send(.consumer, [0x23,0x02], delay: 0.09)
                try send(.consumer, [0,0])
            } else {
                try stroke(.init(code:0x0B, modifiers:0x08))
            }
        case "type":
            let strokes = try a.string("text").map { char -> Keymap.Stroke in
                guard let key = Keymap.stroke(for: char) else { throw Failure("仅支持美式键盘字符") }
                return key
            }
            for key in strokes { try stroke(key) }
        case "key":
            let name = try a.string("key",max: 16).lowercased()
            guard let code = Keymap.named[name] ?? (name.count == 1 ? Keymap.stroke(for: name.first!)?.code : nil)
            else { throw Failure("unknown key") }
            let mods = a.args["modifiers"] ?? [String]()
            guard let keys = mods as? [String] else { throw Failure("invalid modifiers") }
            var mask: UInt8 = 0
            for name in keys {
                guard let bit = Keymap.modifiers[name] else { throw Failure("invalid modifier") }
                mask |= bit
            }
            try stroke(.init(code:code, modifiers:mask))
        case "hover":
            guard hid.pointerReady == peer else { throw Failure("蓝牙指针未就绪") }
            try position(a.number("x"),a.number("y"))
        case "scroll":
            guard hid.pointerReady == peer else { throw Failure("蓝牙指针未就绪") }
            let x = try a.number("x"), y = try a.number("y")
            let report = try a.scrollReport()
            try position(x,y)
            try send(.relativeMouse, report, delay:0)
        case "tap","swipe":
            guard hid.pointerReady == peer else { throw Failure("蓝牙指针未就绪，请使用键盘操作") }
            let x = try a.number("x"), y = try a.number("y")
            let drag = a.name == "swipe"
            let u = drag ? try a.number("toX") : x
            let v = drag ? try a.number("toY") : y
            let duration = a.args["duration"] == nil ? (drag ? 0.4 : 0.075) : try a.number("duration",range: 0.05...2)
            try position(x,y)
            if drag {
                var motion = dragScale
                let steps = max(2,Int(duration / 0.025))
                try mouseButton(true,delay:0.02)
                let start = now
                var index = 0
                while index < steps {
                    // If delivery stalls, combine overdue motion instead of
                    // submitting a burst of old intermediate positions.
                    let next = min(steps,max(index+1,Int((now-start)/duration*Double(steps))+1))
                    let fraction = Double(next-index)/Double(steps)
                    try self.drag(&motion, dx:(u-x)*fraction, dy:(v-y)*fraction)
                    index = next
                    let wait = start + duration*Double(index)/Double(steps) - now
                    if wait > 0 { Thread.sleep(forTimeInterval:wait) }
                }
                try mouseButton(false,delay:0)
            } else {
                let start = now
                try mouseButton(true,delay:0)
                let down = now - start
                Thread.sleep(forTimeInterval:duration)
                let release = now
                try mouseButton(false,delay:0)
                live.notePointer(token:token, down:down, up:now - release)
            }
            // A tap already positioned the neutral absolute pointer. Sending
            // it again can turn a completed click into a spurious timeout.
            if drag { try point(u,v,down:false,delay:0) }
        default: throw Failure("unknown action")
        }
    }
}

func handle(_ action: Action, connected: () -> Bool = { true }) throws -> JSON {
    switch action.name {
    case "status": return DiagnosticSnapshot().status
    case "pause": live.pause(); return live.status()
    case "sample":
        guard let points = action.args["points"] as? [JSON], (1...16).contains(points.count) else {
            throw Failure("请指定 1 至 16 个采样点")
        }
        let controller = try Controller()
        let (index,buffer) = try controller.latestPixels()
        let colors = try readColors(buffer, at:points.map(FlowPoint.init))
        guard live.valid(controller.token, atSize:controller.firstFrameAtSize) else { throw Failure("采样已中断") }
        var reply: JSON = ["frame":index, "rgb":colors.map { String(format:"%02X%02X%02X",$0.0,$0.1,$0.2) }]
        reply["steering"] = live.steeringInfo(for:index)
        return reply
    case "steer":
        return try live.steer(Steering(action))
    case "flow":
        guard action.args["stopIfStill"] == nil, action.args["motionRegion"] == nil else {
            throw Failure("停滞检测需要通过 phonectl 或 MCP 执行")
        }
        let plan = try Flow(action)
        guard inputLock.try() else { throw Failure("input busy, no commands queued") }
        defer { inputLock.unlock() }
        let controller = try Controller()
        return controller.perform(plan, connected:connected)
    case "observe":
        let token = try live.lease().1
        let request = try ObservationRequest(action)
        let until = now + request.timeout
        live.requestRecognition(for:max(1.2,request.timeout))
        var inspected = request.after
        while live.valid(token) {
            live.waitForRecognition(after:inspected, token:token, until:until)
            var state = live.status(vision:true)
            guard live.valid(token) else { break }
            if let frame = state["ocrFrame"] as? Int, frame > inspected {
                if let boxes = state["elements"] as? [JSON], request.matches(frame:frame, elements:boxes) {
                    return state
                }
                inspected = frame
            }
            if now >= until {
                state.removeValue(forKey:"elements")
                state["timeout"] = true
                return state
            }
        }
        throw Failure("已暂停或设备已断开")
    default:
        guard inputLock.try() else { throw Failure("input busy, no commands queued") }
        defer { inputLock.unlock() }
        let controller = try Controller()
        do { try controller.run(action) } catch {
            hid.releaseAll(controller.peer)
            if action.name == "swipe" { live.invalidatePosition(token:controller.token) }
            throw error
        }
        guard live.valid(controller.token) else { throw Failure("操作期间连接中断，请重新观察画面，不要重复发送") }
        if action.name != "hover" && !video.hasReader { live.requestRecognition() }
        return ["sent":action.name, "after":live.status()["frames"] ?? 0]
    }
}

final class Server {
    private let workers = DispatchSemaphore(value: 10)
    private var lockFD: Int32 = -1
    func start() throws {
        try FileManager.default.createDirectory(at:IPC.directory, withIntermediateDirectories:true,
                    attributes:[.posixPermissions:0o700])
        guard chmod(IPC.directory.path,0o700) == 0 else { throw Failure("private directory unavailable") }
        lockFD = open(IPC.directory.appendingPathComponent("owner").path, O_CREAT|O_RDWR|O_NOFOLLOW, 0o600)
        guard lockFD >= 0, flock(lockFD,LOCK_EX|LOCK_NB) == 0 else { throw Failure("already running") }
        let fd = try IPC.socketFD()
        unlink(IPC.path)
        try IPC.withAddress { bind(fd,$0,$1) }
        guard chmod(IPC.path,0o600) == 0 && listen(fd,8) == 0 else { throw Failure("listen failed") }
        DispatchQueue.global().async {
            while true {
                let c = accept(fd,nil,nil)
                if c < 0 { if errno == EINTR { continue }; return }
                var uid: uid_t = 0, gid: gid_t = 0
                guard getpeereid(c,&uid,&gid) == 0, uid == geteuid(), self.workers.wait(timeout:.now()) == .success
                else { close(c); continue }
                DispatchQueue.global(qos:.userInitiated).async {
                    defer { close(c); self.workers.signal() }
                    IPC.prepare(c)
                    do {
                        let a = try Action(parse(IPC.readLine(c,limit:65536)))
                        if a.name == "video" {
                            let fast = a.args["fast"] as? Bool == true
                            try video.serve(c,token:live.lease().1,fast:fast,
                                            paced:fast && a.args["paced"] as? Bool == true,
                                            local:a.args["local"] as? Bool == true)
                            return
                        }
                        let result = try handle(a) { Self.isConnected(c) }
                        try IPC.write(c,jsonData(result))
                    } catch { try? IPC.write(c,jsonData(["error":String(describing:error)])) }
                }
            }
        }
    }

    static func isConnected(_ fd: Int32) -> Bool {
        var byte: UInt8 = 0
        let n = recv(fd,&byte,1,MSG_PEEK | MSG_DONTWAIT)
        return n < 0 && (errno == EAGAIN || errno == EINTR)
    }
}
