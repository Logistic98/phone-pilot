import VideoToolbox
import StreamCore
import Foundation

// Replace the hardware edge only. Exercise the actual input controller, session
// invalidation, OCR cache and H.264 encoder together on one socket.
enum Permissions { static let granted = true }
struct DiagnosticSnapshot { var status: JSON { live.status() } }
final class USBMonitor {
    static let shared = USBMonitor()
    var snapshot = USBReading()
}
final class HIDPeripheral {
    static let shared = HIDPeripheral()
    let host = UUID()
    let status = "test"
    var pointerReady: UUID? { host }
    var consumerReady: UUID? { host }
    var onDown: (() -> Void)?
    var downs = 0
    var presses = 0
    var lifts = 0
    var releases = 0
    var rejectedUps = 0
    var moves = [[UInt8]]()
    var absoluteReports = 0
    var absolutePackets = [[UInt8]]()
    func releaseAll(_ target: UUID) {
        precondition(target == host)
        releases += 1
    }
    func change(_ link: InputLink) {
        if let old = live.reconcile(link) { releaseAll(old) }
    }
    func send(_ report: ReportID, _ bytes: [UInt8], to peer: UUID, valid: () -> Bool) -> Bool {
        precondition(valid() && peer == host)
        if report == .absolutePointer {
            absoluteReports += 1
            absolutePackets.append(bytes)
        }
        if report == .relativeMouse && bytes[0] == 0 && rejectedUps > 0 {
            rejectedUps -= 1
            return false
        }
        if report == .relativeMouse {
            if bytes[1] != 0 || bytes[2] != 0 { moves.append(bytes) }
            if bytes[0] == 0 { lifts += 1 }
            if bytes == [1,0,0,0] { presses += 1 }
        }
        if report == .relativeMouse && bytes[0] == 1 {
            downs += 1
            onDown?()
        }
        return true
    }
    func waitForCapacity(until deadline: Double) {
        Thread.sleep(forTimeInterval:max(0,min(0.01,deadline-now)))
    }
}
let phone = InputLink(hosts:[hid.host],keyboard:true,pointer:true)
USBMonitor.shared.snapshot.attach([1])
live.reset("test",active:true)
_ = live.record(360,720)
hid.change(phone)
live.enable()
// A later frame can still show the previous page. Return only a matching
// observation, never its predecessor or the contents of a timed-out wait.
live.requestRecognition()
let oldFrame = live.record(360,720)!
live.recognize([["text":"loading"]],oldFrame)
let miss = try handle(Action(["op":"observe","waitForText":"ready","timeout":0]))
precondition(miss["timeout"] as? Bool == true && miss["elements"] == nil)
DispatchQueue.global().asyncAfter(deadline:.now() + 0.04) {
    let next = live.record(360,720)!
    live.recognize([["text":"Ready"],["text":"Other"]],next)
    live.recognize([["text":"late"]],oldFrame)
}
let found = try handle(Action(["op":"observe","waitForText":"ready","timeout":1]))
precondition((found["elements"] as? [JSON])?.count == 2 && found["ocrFrame"] as? Int == oldFrame.1 + 1)
let same = try handle(Action(["op":"observe","after":oldFrame.1 + 1,"waitForText":"ready","timeout":0.02]))
precondition(same["timeout"] as? Bool == true && same["elements"] == nil)
let started = now
DispatchQueue.global().asyncAfter(deadline:.now() + 0.04) { live.pause() }
let interrupted = try? handle(Action(["op":"observe","waitForText":"pending","timeout":2]))
precondition(interrupted == nil && now - started < 1 && !live.hasGrant)
live.enable()
func publish(_ value: Int32, rotate: Bool = false) {
    var pixel: CVPixelBuffer?
    let w = rotate ? 24 : 12, h = rotate ? 12 : 24
    precondition(CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_32BGRA,nil,&pixel) == noErr)
    let image = pixel!
    CVPixelBufferLockBaseAddress(image, [])
    memset(CVPixelBufferGetBaseAddress(image),value,CVPixelBufferGetBytesPerRow(image)*h)
    CVPixelBufferUnlockBaseAddress(image, [])
    _ = live.record(w,h,buffer:image)
}
do {
    publish(0)
    let point: JSON = ["x":0.0,"y":1.0]
    let sample = try handle(Action(["op":"sample","points":[point]]))
    precondition(sample["rgb"] as? [String] == ["000000"])
    let white: JSON = ["x":0.5,"y":0.5,"rgb":"FFFFFF"]
    let segment: JSON = ["x":0.1,"y":0.9,"duration":0.05,"hold":0.03]
    let segment2: JSON = ["x":0.2,"y":0.9,"duration":0.05,"hold":0.03]
    let motion = point.merging(["path":[segment,segment2]]) { $1 }
    let swipe = try Action(["op":"flow","steps":[motion]])
    let moved = try handle(swipe)
    precondition(moved["sent"] != nil && hid.presses == 1 && hid.lifts == 1)
    let gated = point.merging(["when":[white],"timeout":0.15]) { $1 }
    let two = try Action(["op":"flow","steps":[point,gated]])
    var checks = 0
    publish(0)
    let miss = try handle(two) {
        if hid.lifts == 2 && checks == 0 { publish(255); checks += 1 }
        return true
    }
    precondition(miss["error"] != nil && hid.presses == 2, "do not count one frame twice")
    publish(0)
    let pair = try handle(two) {
        if hid.lifts == 3 { publish(255) }
        return true
    }
    precondition(pair["sent"] != nil && hid.presses == 4 && hid.lifts == 4)
    let already = try handle(two)
    precondition(already["error"] != nil && hid.presses == 4)
    let stop = motion.merging(["stopWhen":[white]]) { $1 }
    publish(0)
    let early = try handle(Action(["op":"flow","steps":[stop]])) {
        if hid.presses == 5 { publish(255) }
        return true
    }
    precondition((early["events"] as? [JSON])?.first?["stopped"] as? Bool == true && hid.lifts == 5)
    let old = hid.releases
    let offline = try handle(swipe) { hid.presses < 6 }
    precondition(offline["error"] != nil && hid.releases > old)
    hid.onDown = { publish(0,rotate:true) }
    let rotated = try handle(swipe)
    precondition(rotated["error"] != nil && hid.presses == 7)
    hid.onDown = { live.pause() }
    let paused = try handle(swipe)
    precondition(paused["error"] != nil && !live.hasGrant)
    precondition((try? handle(Action(["op":"sample","points":[point]]))) == nil)
    hid.onDown = nil
    hid.downs = 0
    live.enable()
}
// A rejected release may be submitted later. A completed down must never
// be repeated, even if the link never becomes writable again.
do {
    publish(0)
    let a = try Action(["op":"tap","x":0.3,"y":0.2,"duration":0.05])
    let presses = hid.presses, lifts = hid.lifts
    hid.rejectedUps = 2
    let resumed = try handle(a)
    precondition(resumed["sent"] as? String == "tap")
    precondition(hid.presses == presses+1 && hid.lifts == lifts+1)
    let positioned = hid.absoluteReports
    let plain = try handle(a)
    precondition(plain["sent"] != nil && hid.absoluteReports == positioned+1)
    let released = hid.releases
    hid.rejectedUps = 100
    precondition((try? handle(a)) == nil)
    precondition(hid.releases > released && hid.presses == presses+3)
    let counts = live.status()["hidBackpressure"] as? [String:Int]
    precondition(counts?["waits"] == 2 && counts?["timeouts"] == 1)
    hid.rejectedUps = 0
    hid.downs = 0
}
if CommandLine.arguments.contains("--local") {
    publish(0)
    let point: JSON = ["x":0.5,"y":0.5]
    let step: JSON = ["x":0.5,"y":0.5,"steerable":true,
                      "path":[["x":0.5,"y":0.4,"duration":0.08,"hold":2.0]]]
    let input = try Action(["op":"flow","steps":[step]])
    let presses = hid.presses, lifts = hid.lifts
    hid.moves.removeAll()
    let done = DispatchSemaphore(value:0)
    DispatchQueue.global().async {
        defer { done.signal() }
        var id: String?
        for _ in 0..<100 {
            publish(0)
            let info = try! handle(Action(["op":"sample","points":[point]]))
            id = (info["steering"] as? JSON)?["gesture"] as? String
            if id != nil { break }
            Thread.sleep(forTimeInterval:0.005)
        }
        let gesture = id!
        Thread.sleep(forTimeInterval:0.13)
        let frame = live.status()["frames"] as! Int
        let update: JSON = ["op":"steer","gesture":gesture,"frame":frame,"x":0.6,"y":0.4]
        let wrong = update.merging(["gesture":UUID().uuidString]) { $1 }
        precondition((try? handle(Action(wrong))) == nil)
        _ = try! handle(Action(update))
        precondition((try? handle(Action(update))) == nil)
        Thread.sleep(forTimeInterval:0.13)
        publish(0)
        _ = try! handle(Action(["op":"steer","gesture":gesture,"release":true]))
    }
    let result = try handle(input)
    precondition(done.wait(timeout:.now()+1) == .success)
    let event = (result["events"] as! [JSON])[0]
    precondition(event["corrections"] as? Int == 1 && event["released"] as? Bool == true)
    precondition(hid.presses == presses+1 && hid.lifts == lifts+1 && live.status()["steering"] == nil)
    precondition(hid.moves.contains { Int8(bitPattern:$0[2]) < 0 } && hid.moves.contains { Int8(bitPattern:$0[1]) > 0 })
    precondition((result["elapsedMs"] as! Int) < 900)
    let origin = hid.absolutePackets.dropLast().last!
    let lifted = hid.absolutePackets.last!
    precondition(lifted[0] == 0 && lifted[1...2] != origin[1...2] && lifted[3...4] != origin[3...4])
    publish(0)
    _ = try handle(Action(["op":"hover","x":0.5,"y":0.5]))
    precondition(hid.absolutePackets.last == origin && hid.presses == presses+1 && hid.lifts == lifts+1)
    let white: JSON = ["x":0.5,"y":0.5,"rgb":"FFFFFF"]
    let until: JSON = ["x":0.5,"y":0.5,"path":[["x":0.6,"y":0.4,"duration":0.1]],"stopWhen":[white]]
    let next: JSON = ["x":0.1,"y":0.9,"when":[white],"timeout":0.2]
    let plan = try Action(["op":"flow","steps":[until,next]])
    let miss = try handle(plan)
    precondition(miss["error"] != nil && hid.presses == presses+2 && hid.lifts == lifts+2)
    publish(0)
    let chained = try handle(plan) {
        if hid.presses == presses+3 { publish(255) }
        return true
    }
    precondition(chained["sent"] != nil && hid.presses == presses+4 && hid.lifts == lifts+4)
    // Publish targets faster than the report cadence. Motion must continue
    // under pressure and release must supersede any pending target.
    publish(0)
    hid.moves.removeAll()
    let sent = 45
    DispatchQueue.global().async {
        defer { done.signal() }
        for _ in 0..<100 {
            if let id = (live.status()["steering"] as? JSON)?["gesture"] as? String {
                for _ in 0..<sent {
                    publish(0)
                    let frame = live.status()["frames"] as! Int
                    _ = try! handle(Action(["op":"steer","gesture":id,"frame":frame,"x":0.85,"y":0.5]))
                    Thread.sleep(forTimeInterval:0.002)
                }
                let release = try! Action(["op":"steer","gesture":id,"release":true])
                _ = try! handle(release)
                precondition((try? handle(release)) == nil)
                return
            }
            Thread.sleep(forTimeInterval:0.005)
        }
        preconditionFailure("Missing steering handle")
    }
    let flood = try handle(input)
    precondition(done.wait(timeout:.now()+1) == .success)
    let last = (flood["events"] as! [JSON])[0]
    let applied = last["corrections"] as! Int
    precondition(applied > 0 && applied < sent)
    precondition(last["released"] as? Bool == true && hid.moves.contains { Int8(bitPattern:$0[1]) > 0 })
    precondition(hid.presses == presses+5 && hid.lifts == lifts+5)
    let raw = try Action(["op":"flow","steps":[step],"stopIfStill":0.6])
    precondition((try? handle(raw)) == nil)
    print("Coalesced \(sent) updates into \(applied) corrections with a single press")
    // A valid target can expire in the mailbox. Changing horizontal axes
    // must also discard the old gesture before a new frame arrives.
    publish(0,rotate:true)
    let owner = try Controller()
    try live.beginSteering(owner.token,size:owner.firstFrameAtSize,until:now+2)
    let state = live.status()
    let gesture = (state["steering"] as! JSON)["gesture"] as! String
    func turn(_ frame: Int) throws -> JSON {
        try handle(Action(["op":"steer","gesture":gesture,"frame":frame,"x":0.1,"y":0.2]))
    }
    let frame = state["frames"] as! Int
    precondition((try? turn(frame+1)) == nil)
    _ = try turn(frame)
    publish(0,rotate:true)
    Thread.sleep(forTimeInterval:0.27)
    publish(0,rotate:true)
    precondition(live.takeSteering(acceptTarget:true) == nil && (try? turn(frame+1)) == nil)
    _ = try turn(frame+2)
    precondition(live.reverseLandscape())
    precondition((try? Controller()) == nil && live.takeSteering(acceptTarget:true) == nil)
    publish(0,rotate:true)
    precondition((try? owner.latestPixels()) == nil && (try? turn(frame+3)) == nil)
    precondition(!live.reverseLandscape())
    publish(0)
    // Run the CLI monitor with real Unix sockets, synthetic frames and the
    // actual controller. No network, device permissions or phone are needed.
    func openTestSocket() throws -> Int32 {
        var pair: [Int32] = [-1,-1]
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let server = pair[0], client = pair[1]
        IPC.prepare(server)
        IPC.prepare(client)
        DispatchQueue.global().async {
            defer { close(server) }
            let action = try! Action(parse(IPC.readLine(server)))
            if action.name == "sample" { publish(255) }
            let reply = try! handle(action) { Server.isConnected(server) }
            try! IPC.write(server,jsonData(reply))
        }
        return client
    }
    let releases = hid.releases
    let failed = try? monitoredFlow(raw.args) { throw Failure("no baseline") }
    precondition(failed == nil && hid.presses == presses+5)
    let still = try monitoredFlow(raw.args,openSocket:openTestSocket)
    precondition(still["monitor"] as? String == "still" && still["interruptedPress"] as? Bool == true)
    precondition((still["motionSamples"] as! Int) >= 5 && still["firstChangeMs"] == nil)
    precondition(hid.releases == releases+1 && hid.presses == presses+6 && live.hasGrant)
    print("Stale targets, rotation and socket cancellation verified")
    let beforeHover = hid.absoluteReports
    let previous = hid.absolutePackets.last!
    let sameOrigin = try Action(["op":"hover","x":0.5,"y":0.5])
    let hover = try handle(sameOrigin)
    precondition(hover["sent"] as? String == "hover" && hid.absoluteReports == beforeHover+2)
    let wake = hid.absolutePackets[beforeHover]
    precondition(wake[0] == 0 && wake != previous && hid.absolutePackets.last == previous)
    _ = try handle(sameOrigin)
    precondition(hid.absoluteReports == beforeHover+3)
    precondition(hid.presses == presses+6 && hid.lifts == lifts+5)
    USBMonitor.shared.snapshot.update([1:.phone,2:.pad])
    live.check()
    live.enable()
    precondition(!live.hasGrant && (try? Controller()) == nil)
    USBMonitor.shared.snapshot.update([2:.pad])
    live.check()
    precondition(!live.hasGrant)
    live.enable()
    publish(0)
    precondition(live.hasGrant)
    publish(0,rotate:true)
    let tablet = try Controller()
    precondition(tablet.axes == .portrait && live.status()["pointerMapping"] as? String == "display")
    precondition(live.reverseLandscape())
    precondition(!live.valid(tablet.token,atSize:tablet.firstFrameAtSize))
    publish(0,rotate:true)
    let inverted = try Controller()
    precondition(inverted.axes == .inverted)
    precondition(!live.reverseLandscape())
    publish(0)
    print("Hover and mixed USB handoff verified")
    let features = live.status()["flowFeatures"] as? [String] ?? []
    precondition(features.contains("stopWhenGone") && features.contains("steerable") && features.contains("verify"))
    // A partial match before pressing is unsafe. Once pressed, ignore
    // occlusion of just one point and a single transient blank frame.
    let markers: [JSON] = [["x":0.2,"y":0.3,"rgb":"AAAAAA","tolerance":40],
                           ["x":0.7,"y":0.9,"rgb":"EEEEEE","tolerance":40]]
    let watched: JSON = ["x":0.1,"y":0.1,"stopWhenGone":markers,
                         "path":[["x":0.3,"y":0.2,"duration":0.1,"hold":0.6]]]
    let action = try Action(["op":"flow","steps":[watched]])
    let priorDowns = hid.presses, priorUps = hid.lifts
    publish(240)
    let missing = try handle(action)
    precondition(missing["error"] != nil && hid.presses == priorDowns)
    publish(204)
    var sequence: [Int32] = [240,240,0,204,0,0]
    let gone = try handle(action) {
        if hid.presses > priorDowns, !sequence.isEmpty { publish(sequence.removeFirst()) }
        return true
    }
    precondition(sequence.isEmpty && hid.presses == priorDowns+1 && hid.lifts == priorUps+1)
    precondition((gone["events"] as? [JSON])?.first?["stopped"] as? Bool == true)
    print("Marker disappearance and transient occlusion verified")
    let verify = try Action(["op":"flow","steps":[["x":0.2,"y":0.2,"duration":0.05,
                               "verify":[["x":0.7,"y":0.9,"rgb":"FFFFFF"]],"verifyTimeout":0.13] as JSON]])
    let initialTaps = hid.presses, initialLifts = hid.lifts
    publish(255)
    let skip = try handle(verify)
    precondition(skip["error"] != nil && hid.presses == initialTaps)
    publish(0)
    var updates: [Int32] = [255,0,255,255]
    let confirmed = try handle(verify) {
        if hid.lifts > initialLifts && !updates.isEmpty { publish(updates.removeFirst()) }
        return true
    }
    precondition(updates.isEmpty && confirmed["verified"] as? Bool == true)
    precondition((confirmed["verifiedFrame"] as! Int) > (confirmed["after"] as! Int))
    publish(0)
    var flicker = true
    let uncertain = try handle(verify) {
        if hid.lifts == initialLifts+2 && flicker { publish(255); flicker = false }
        return true
    }
    precondition(uncertain["sent"] != nil && uncertain["verified"] as? Bool == false && uncertain["timeout"] as? Bool == true)
    publish(0)
    let lost = try handle(verify) { hid.lifts < initialLifts+3 }
    precondition(lost["sent"] != nil && lost["verified"] as? Bool == false && lost["observationError"] != nil)
    precondition(hid.presses == initialTaps+3 && hid.lifts == initialLifts+3)
    print("Post-tap feedback, timeout and interruption verified")
    hid.downs = 0
    print("Live correction, release and conditional handoff verified")
}
let initial = try live.lease().1
var pair: [Int32] = [0,0]
precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
IPC.prepare(pair[0])
IPC.prepare(pair[1])
let local = CommandLine.arguments.contains("--local")
let tabletStream = CommandLine.arguments.contains("--tablet")
let paced = local || CommandLine.arguments.contains("--paced")
let fast = paced || CommandLine.arguments.contains("--fast")
let slow = CommandLine.arguments.contains("--slow")
if slow {
    var capacity: Int32 = 4096
    setsockopt(pair[0],SOL_SOCKET,SO_SNDBUF,&capacity,socklen_t(MemoryLayout<Int32>.size))
}
DispatchQueue.global().async {
    try! video.serve(pair[0],token:initial,fast:fast,paced:paced,local:local)
    close(pair[0])
}
Thread.sleep(forTimeInterval:0.2)
func readVideo() {
    var bytes = [UInt8](repeating:0,count:65536)
    while true {
        let n = Darwin.read(pair[1],&bytes,bytes.count)
        guard n > 0 else { break }
        try! IPC.write(STDOUT_FILENO,Data(bytes[..<n]))
    }
}
let done = DispatchSemaphore(value:0)
let firstFrame = DispatchSemaphore(value:0)
let resume = DispatchSemaphore(value:0)
if paced {
    // Even a frame that fits in the kernel pipe must wait for the reader.
    var fds: [Int32] = [-1,-1]
    precondition(pipe(&fds) == 0)
    let input = fds[0], output = fds[1]
    let flushed = DispatchSemaphore(value:0)
    let flags = fcntl(output,F_GETFL)
    DispatchQueue.global().async {
        try! VideoRelay.writeFrame(Data(repeating:13,count:128),to:output)
        flushed.signal()
    }
    var poller = pollfd(fd:input,events:Int16(POLLIN),revents:0)
    precondition(Darwin.poll(&poller,1,1500) == 1)
    precondition(flushed.wait(timeout:.now()+0.1) == .timedOut)
    var chunk = [UInt8](repeating:0,count:128)
    precondition(Darwin.read(input,&chunk,128) == 128 && chunk.allSatisfy { $0 == 13 })
    precondition(flushed.wait(timeout:.now()+1) == .success)
    // Darwin can add status bits on the first write.
    precondition((fcntl(output,F_GETFL) & O_NONBLOCK) == (flags & O_NONBLOCK))
    close(input)
    close(output)
    DispatchQueue.global().async {
        var count = 0, orientations = [Int]()
        try! VideoRelay.receive(pair[1]) { frame in
            if count == 0 {
                firstFrame.signal()
                precondition(resume.wait(timeout:.now()+5) == .success)
            }
            count += 1
            if local {
                precondition(frame.prefix(4) == Data("BGRA".utf8))
                let w = Int(frame[4])*256 + Int(frame[5])
                let h = Int(frame[6])*256 + Int(frame[7])
                precondition(min(w,h) == (tabletStream ? 480 : 320) && max(w,h) == 640 && frame.count == 8+w*h*4)
                if orientations.last != w { orientations.append(w) }
                if count == 1 { precondition(frame[8] == 0) }
                if count == 2 { precondition(frame[8] >= 40) }
            } else { try IPC.write(STDOUT_FILENO,frame) }
        }
        if local { precondition(orientations == (tabletStream ? [480,640,480] : [320,640,320])) }
        precondition(count > 2)
        done.signal()
    }
} else if slow {
    DispatchQueue.global().async {
        // Wait for the first actual skipped frame. On a busy machine, the
        // encoder itself can take longer to start than a fixed reader delay.
        let deadline = now + 6
        while video.skippedFrames == 0 && now < deadline {
            Thread.sleep(forTimeInterval:0.005)
        }
        readVideo()
        done.signal()
    }
}
for i in 0..<36 {
    var buffer: CVPixelBuffer?
    let landscape = (12..<24).contains(i)
    let short = tabletStream ? 1200 : (fast ? 600 : 360)
    let long = tabletStream ? 1600 : short*2
    let (width, height) = landscape ? (long,short) : (short,long)
    let rc = CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]] as CFDictionary,&buffer)
    guard rc == noErr, let image = buffer else { fatalError("pixel buffer") }
    CVPixelBufferLockBaseAddress(image, [])
    memset(CVPixelBufferGetBaseAddress(image),Int32(i*6),CVPixelBufferGetBytesPerRow(image)*height)
    if slow && i == 0 {
        // Force the first keyframe to exceed the socket buffer.
        arc4random_buf(CVPixelBufferGetBaseAddress(image)!,CVPixelBufferGetBytesPerRow(image)*height)
    }
    CVPixelBufferUnlockBaseAddress(image, [])
    if local && i == 0 {
        var activity = VideoActivity()
        func send(_ step: Int64, _ active: Bool = false) -> Bool {
            activity.shouldSend(image,at:CMTime(value:step,timescale:60),interacting:active)
        }
        precondition(send(0) && !send(1) && !send(2) && !send(11) && send(12))
        precondition(!send(13,true) && send(14,true) && send(16) && !send(18))
        CVPixelBufferLockBaseAddress(image,[])
        memset(CVPixelBufferGetBaseAddress(image),45,CVPixelBufferGetBytesPerRow(image)*height)
        CVPixelBufferUnlockBaseAddress(image,[])
        precondition(send(19) && !send(21))
        // A small change may miss the grid. Even then the very next input
        // bypasses idle suppression, as does the periodic refresh.
        CVPixelBufferLockBaseAddress(image,[])
        CVPixelBufferGetBaseAddress(image)!.storeBytes(of:UInt32(0),as:UInt32.self)
        CVPixelBufferUnlockBaseAddress(image,[])
        precondition(!send(23) && send(25,true))
        let scaler = VideoScale()
        var held = (0..<4).map { _ in scaler.resize(image,width:320,height:640)! }
        precondition(scaler.rebuilds == 1 && scaler.resize(image,width:320,height:640) == nil)
        held.removeAll()
        precondition(scaler.resize(image,width:320,height:640) != nil && scaler.rebuilds == 1)
        precondition(scaler.resize(image,width:640,height:320) != nil && scaler.rebuilds == 2)
        CVPixelBufferLockBaseAddress(image,[])
        memset(CVPixelBufferGetBaseAddress(image),0,CVPixelBufferGetBytesPerRow(image)*height)
        CVPixelBufferUnlockBaseAddress(image,[])
    }
    let time = CMTime(value:CMTimeValue(i),timescale:fast ? 60 : 30)
    if !slow && !paced && i == 18 {
        // Hold the same reader through a dropout, discard old frames on both sides.
        Thread.sleep(forTimeInterval:0.2)
        let old = live.record(width,height)!
        let action = try Action(["op":"tap","x":0.4,"y":0.5])
        let stale = try Controller()
        hid.onDown = { hid.change(InputLink()) }
        precondition((try? handle(action)) == nil, "interrupted input reported success")
        precondition(hid.releases > 0 && !live.valid(initial))
        precondition(live.status()["reconnecting"] as? Bool == true)
        precondition((try? handle(action)) == nil)
        video.feed(image,time:time,generation:initial)
        Thread.sleep(forTimeInterval:0.25)
        hid.change(InputLink(hosts:[hid.host],keyboard:true))
        precondition((try? live.lease()) == nil)
        hid.onDown = nil
        hid.change(phone)
        precondition(live.status()["reconnectCount"] as? Int == 1)
        precondition((try? stale.run(action)) == nil && hid.downs == 1, "stale input replayed")
        live.recognize([["text":"old"]],old)
        precondition(live.status(vision:true)["elements"] == nil)
        video.feed(image,time:time,generation:initial)
        let response = try handle(action)
        precondition(response["sent"] as? String == "tap" && hid.downs == 2)
        precondition(live.status()["lastMouseDispatch"] != nil)
    }
    let frame = live.record(width,height)!
    video.feed(image,time:time,generation:frame.0)
    if paced {
        if i == 0 { precondition(firstFrame.wait(timeout:.now()+3) == .success) }
        if i == 7 {
            precondition(video.relayStatus["pending"] == 1 && video.relayStatus["delivered"] == 0)
            precondition(video.skippedFrames >= 7)
            resume.signal()
        }
        if i >= 7 {
            let end = now + 1
            while video.relayStatus["pending"] == 1 && now < end { Thread.sleep(forTimeInterval:0.003) }
            precondition(video.relayStatus["pending"] == 0)
        }
    }
    Thread.sleep(forTimeInterval:1.0/30)
}
Thread.sleep(forTimeInterval:0.4)
hid.change(InputLink())
live.pause()
hid.change(phone)
precondition(!live.hasGrant && (try? live.lease()) == nil)

if paced {
    precondition(done.wait(timeout:.now()+3) == .success)
    precondition((video.relayStatus["slowWrites"] ?? 0) >= 1)
    precondition(video.relayStatus["pending"] == 0)
} else if slow {
    precondition(video.skippedFrames > 0, "slow reader did not exercise backpressure")
    precondition(done.wait(timeout:.now()+3) == .success)
} else { readVideo() }
close(pair[1])
