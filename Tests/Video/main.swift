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
    var releases = 0
    func releaseAll(_ target: UUID) {
        precondition(target == host)
        releases += 1
    }
    func change(_ link: InputLink) {
        if let old = live.reconcile(link) { releaseAll(old) }
    }
    func send(_ report: ReportID, _ bytes: [UInt8], to peer: UUID, valid: () -> Bool) -> Bool {
        precondition(valid() && peer == host)
        if report == .relativeMouse && bytes[0] == 1 {
            downs += 1
            onDown?()
        }
        return true
    }
    func waitForCapacity(until deadline: Double) { fatalError("unexpected capacity wait") }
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
let initial = try live.lease().1
var pair: [Int32] = [0,0]
precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
IPC.prepare(pair[0])
IPC.prepare(pair[1])
let slow = CommandLine.arguments.contains("--slow")
if slow {
    var capacity: Int32 = 4096
    setsockopt(pair[0],SOL_SOCKET,SO_SNDBUF,&capacity,socklen_t(MemoryLayout<Int32>.size))
}
DispatchQueue.global().async {
    try! video.serve(pair[0],token:initial)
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
if slow {
    DispatchQueue.global().async {
        Thread.sleep(forTimeInterval:0.75)
        readVideo()
        done.signal()
    }
}
for i in 0..<36 {
    var buffer: CVPixelBuffer?
    let landscape = (12..<24).contains(i)
    let (width, height) = landscape ? (720,360) : (360,720)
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
    let time = CMTime(value:CMTimeValue(i),timescale:30)
    if !slow && i == 18 {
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
    Thread.sleep(forTimeInterval:1.0/30)
}
Thread.sleep(forTimeInterval:0.4)
hid.change(InputLink())
live.pause()
hid.change(phone)
precondition(!live.hasGrant && (try? live.lease()) == nil)

if slow {
    precondition(video.skippedFrames > 0, "slow reader did not exercise backpressure")
    precondition(done.wait(timeout:.now()+3) == .success)
} else { readVideo() }
close(pair[1])
