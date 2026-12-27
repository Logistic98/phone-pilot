import Foundation
import CoreGraphics
import StreamCore

private var passed = 0
func expect(_ condition: Bool, _ name: String) {
    guard condition else { fatalError("failed: \(name)") }
    passed += 1
}
func rejects(_ name: String, _ work: () throws -> Void) {
    do { try work(); fatalError("accepted: \(name)") } catch { passed += 1 }
}

let a = try Action(parse(jsonData(["op":"tap","x":0,"y":1,"duration":0.05])))
expect(try a.number("x") == 0, "left edge")
expect(try a.number("y") == 1, "bottom edge")
expect(try a.number("duration",range:0.05...2) == 0.05, "duration minimum")
for v: Any in [true, false, 1.5, -0.1, "0.5", NSNull(), Double.nan, Double.infinity] {
    rejects("invalid coordinate") { _ = try Action(["op":"tap","x":v]).number("x") }
}
rejects("missing op") { _ = try Action([:]) }
rejects("missing field") { _ = try a.number("z") }
rejects("non-object") { _ = try parse(Data("[]".utf8)) }
rejects("empty text") { _ = try Action(["op":"type","text":""]).string("text") }
rejects("input limit") { _ = try Action(["op":"type","text":String(repeating:"a",count:81)]).string("text") }
let defaults = try ObservationRequest(Action(["op":"observe"]))
expect(defaults.after == 0 && defaults.timeout == 2, "observation defaults")
expect(defaults.matches(frame:1, elements:[]), "an empty result is valid without a target")
let requested = try ObservationRequest(Action(["op":"observe", "after":23, "waitForText":"就绪 aB", "timeout":0]))
let labels: [JSON] = [["text":"已经 就 绪Ａｂ！"], ["text":"离开"]]
expect(!requested.matches(frame:23, elements:labels), "never accept the pre-action frame")
expect(!requested.matches(frame:24, elements:[]), "no target on blank screen")
expect(!requested.matches(frame:25, elements:[["text":"就绪"],["text":"AB"]]), "separate boxes")
expect(requested.matches(frame:26, elements:labels), "ignore whitespace, case and width")
for invalid: Any in ["", "  \n", 0, false, NSNull(), String(repeating:"好",count:129)] {
    rejects("invalid observation target") { _ = try ObservationRequest(Action(["op":"observe","waitForText":invalid])) }
}
for bad: Any in [false, -1, 0.3, "1"] {
    rejects("invalid frame number") { _ = try ObservationRequest(Action(["op":"observe","after":bad])) }
}
rejects("invalid observation timeout") { _ = try ObservationRequest(Action(["op":"observe","timeout":10.1])) }
do {
    let plain: JSON = ["op":"tap","x":0.5,"y":0.5]
    let guarded = plain.merging(["requireText":"open","waitForText":"ready"]) { $1 }
    let label: JSON = ["text":"ＯＰＥＮ","x":0.5,"y":0.5,"w":0.2,"h":0.1]
    let state: JSON = ["enabled":true,"pointerReady":true,"frames":5,"size":[300,600],"reconnectCount":0]
    let before: JSON = ["ocrFrame":6,"ocrAgeMs":50,"size":[300,600],"reconnectCount":0,"elements":[label]]
    let after: JSON = ["ocrFrame":9,"elements":[["text":"Now READY"]],"reconnectCount":0]
    var calls = [JSON]()
    func run(_ input: JSON, initial: JSON = [:], end: JSON? = nil, status: JSON = [:]) throws -> JSON {
        calls = []
        return try CheckedTap.run(input) { body in
            calls.append(body)
            switch body["op"] as? String {
            case "status": return state.merging(status) { $1 }
            case "tap": return ["sent":"tap","after":8]
            case "observe" where body["after"] as? Int == 5: return before.merging(initial) { $1 }
            case "observe":
                if end?["disconnect"] != nil { throw Failure("offline") }
                return end ?? after
            default: throw Failure("unknown command")
            }
        }
    }
    _ = try run(plain)
    expect(calls.count == 1 && calls[0]["duration"] == nil, "fast tap has no observation overhead")
    let result = try run(guarded)
    expect(result["verified"] as? Bool == true && result["elements"] == nil,"only report verification")
    expect(calls.count == 4 && calls[2]["duration"] as? Double == 0.12 && calls[3]["after"] as? Int == 8,"observe after tap")
    let pad: JSON = ["deviceFamily":"iPad","assistiveTouchEnabled":false]
    expect(try run(guarded,status:pad)["verified"] as? Bool == true,"native tablet pointer with text verification")
    for invalid: JSON in [["deviceFamily":"iPhone"],["deviceFamily":"unknown"],["pointerReady":false],["multipleDevices":true]] {
        rejects("guarded pointer not ready") { _ = try run(guarded,status:pad.merging(invalid) { $1 }) }
        expect(calls.count == 1,"no input on failed device check")
    }
    _ = try run(plain.merging(["requireText":"open","duration":0.09]) { $1 })
    expect(calls.count == 3 && calls[2]["duration"] as? Double == 0.09,"preserve explicit duration")
    let invalid: [JSON] = [["x":true],["timeout":12],["duration":0],["requireText":" "],["waitForText":""]]
    for change in invalid {
        rejects("validate before dispatch") { _ = try run(guarded.merging(change) { $1 }) }
        expect(calls.isEmpty,"invalid plan sent no input")
    }
    let failures: [JSON] = [["size":[600,300]],["ocrFrame":5],["ocrAgeMs":2000],["reconnectCount":1],
        ["elements":[label,["text":"ready"]]],["elements":[label.merging(["x":0.1]) { $1 }]],
        ["elements":[label.merging(["text":"reopen"]) { $1 }]]]
    for scenario in failures {
        rejects("reject changed target") { _ = try run(guarded,initial:scenario) }
        expect(calls.count == 2,"changed target sent no input")
    }
    for mismatch: JSON in [["timeout":true],["disconnect":true],["error":"paused"],
                           after.merging(["ocrFrame":8]) { $1 }, after.merging(["reconnectCount":1]) { $1 }] {
        let reply = try run(guarded,end:mismatch)
        expect(reply["verified"] as? Bool == false && reply["warning"] != nil && reply["sent"] != nil,"surface uncertainty")
        expect(calls.filter { $0["op"] as? String == "tap" }.count == 1,"never replay")
    }
}

do {
    let xy: JSON = ["x":0.25,"y":0.5]
    let color = xy.merging(["rgb":"94AF12","tolerance":4]) { $1 }
    let target = try ColorTarget(color)
    expect(target.matches((148,175,18)) && !target.matches((148,180,18)),"RGB tolerance")
    let path = xy.merging(["duration":0.1,"hold":1.5]) { $1 }
    let move = xy.merging(["path":[path,path],"when":[color],"stopWhen":[color]]) { $1 }
    func plan(_ steps: [JSON]) throws -> Flow { try Flow(Action(["op":"flow","steps":steps])) }
    expect(try plan([xy,move]).steps[1].duration == 3.2,"moves share one press")
    let disappearing = xy.merging(["path":[path],"stopWhenGone":[color]]) { $1 }
    let verified = xy.merging(["verify":[color]]) { $1 }
    expect(try plan([verified]).steps[0].verifyTimeout == 1,"bounded tap verification")
    rejects("no verification on drag") { _ = try plan([move.merging(["verify":[color]]) { $1 }]) }
    rejects("verification only for last tap") { _ = try plan([verified,move]) }
    rejects("no orphan verify timeout") { _ = try plan([xy.merging(["verifyTimeout":1]) { $1 }]) }
    rejects("no unbounded verification") { _ = try plan([verified.merging(["verifyTimeout":7]) { $1 }]) }
    rejects("include verification in overall budget") {
        _ = try plan([verified.merging(["timeout":6,"when":[color],"verifyTimeout":6]) { $1 }])
    }
    expect(try plan([disappearing]).steps[0].stopWhenGone.count == 1,"watch for disappearing marker")
    rejects("no click on disappearance") { _ = try plan([xy.merging(["stopWhenGone":[color]]) { $1 }]) }
    rejects("exclusive stop conditions") { _ = try plan([move.merging(["stopWhenGone":[color]]) { $1 }]) }
    rejects("observe before continuing after disappearance") { _ = try plan([disappearing,move]) }
    rejects("no empty marker") { _ = try plan([disappearing.merging(["stopWhenGone":[]]) { $1 }]) }
    rejects("no blind continuation") { _ = try plan([xy,xy]) }
    rejects("invalid color") { _ = try ColorTarget(color.merging(["rgb":"FFFFFF00"]) { $1 }) }
    rejects("invalid geometry") { _ = try FlowPoint(xy.merging(["y":false]) { $1 }) }
    rejects("unknown keys") { _ = try plan([xy.merging(["delay":1]) { $1 }]) }
    rejects("ambiguous timing") { _ = try plan([move.merging(["duration":1]) { $1 }]) }
    rejects("deadline") { _ = try plan([move.merging(["path":Array(repeating:path,count:8)]) { $1 }]) }
    rejects("step limit") { _ = try plan(Array(repeating:xy,count:9)) }
    rejects("no empty batch") { _ = try plan([]) }
    let active = xy.merging(["path":[path],"steerable":true]) { $1 }
    let guarded = try Action(["op":"flow","steps":[active],"stopIfStill":0.5])
    func sample(_ frame: Int, _ shade: Int) -> JSON {
        ["frame":frame,"rgb":Array(repeating:String(format:"%06X",shade),count:16)]
    }
    var watch = try MotionWatch(guarded)
    let box: JSON = ["x":0.25,"y":0.5,"width":0.5,"height":0.25]
    func area(_ spec: JSON) throws -> MotionWatch {
        try MotionWatch(Action(guarded.args.merging(["motionRegion":spec]) { $1 }))
    }
    let grid = try area(box).points
    expect(grid.count == 16 && grid.first?["x"] as? Double == 0.3125 &&
           grid.last?["y"] as? Double == 0.71875,"motion region cell centers")
    var small = try area(box.merging(["width":0.2]) { $1 })
    for n in 0..<20 {
        let value = n.isMultiple(of:2) ? 0x808080 : 0x898989
        expect(try !small.stalled(sample(n,value),at:Double(n)/10),"subtle localized movement")
    }
    for n in 20...25 {
        _ = try small.stalled(sample(n,0x878989),at:Double(n)/10)
    }
    expect(try small.stalled(sample(26,0x888988),at:2.6),"local color jitter cannot sustain a hold")
    for bad: JSON in [["height":1],["x":false],["width":0],["y": -1],["extra":1]] {
        rejects("invalid motion region") { _ = try area(box.merging(bad) { $1 }) }
    }
    for n in 0..<15 {
        expect(try !watch.stalled(sample(n,n*5),at:Double(n)*0.1),"slow change is not a stall")
    }
    expect(try !watch.stalled(sample(14,70),at:2.0),"old frame cannot confirm a stall")
    expect(try !watch.stalled(sample(19,70),at:2.1),"reset after sample gap")
    for n in 20...25 {
        expect(try !watch.stalled(sample(n,70),at:Double(n)*0.1+0.2),"allow delayed movement after a gap")
    }
    for n in 26...30 {
        expect(try !watch.stalled(sample(n,130),at:Double(n)*0.1+0.2),"movement restarts the still window")
    }
    expect(try watch.stalled(sample(31,130),at:3.31),"stable scene after movement")
    var idle = try MotionWatch(guarded)
    for n in 0...14 {
        expect(try !idle.stalled(sample(n,80),at:Double(n)*0.1),"do not cancel slow starts")
    }
    expect(try idle.stalled(sample(15,80),at:1.5),"unresponsive scene still has a bound")
    var dim = try MotionWatch(guarded)
    for n in 0...23 {
        let rgb = n.isMultiple(of:2) ? 0x101820 : 0x1B2027
        expect(try !dim.stalled(sample(n,rgb),at:Double(n)*0.1),"detect low contrast movement")
    }
    expect(dim.samples == 24 && dim.firstChangeMs == 100,"time first sampled change")
    for n in 24...28 {
        _ = try dim.stalled(sample(n,0x19212A),at:Double(n)*0.1)
    }
    expect(try dim.stalled(sample(29,0x1A2228),at:2.9),"ignore low level noise in dark scenes")
    rejects("out of order") { _ = try watch.stalled(sample(22,70),at:2.8) }
    rejects("invalid monitor") { _ = try MotionWatch(Action(["op":"flow","steps":[xy],"stopIfStill":1])) }
    rejects("no observation") { _ = try watch.stalled([:],at:3) }
    expect(try plan([active]).steps[0].steerable,"opt in to live steering")
    rejects("no steering taps") { _ = try plan([xy.merging(["steerable":true]) { $1 }]) }
    rejects("no steering before another step") { _ = try plan([active,move]) }
    rejects("do not override scripted turns") { _ = try plan([move.merging(["steerable":true]) { $1 }]) }
    rejects("steering is boolean") { _ = try plan([active.merging(["steerable":1]) { $1 }]) }
    let id = UUID().uuidString
    let correction: JSON = ["op":"steer","gesture":id,"frame":1,"x":0.7,"y":0.5]
    expect(try Steering(Action(correction)).duration == 0.08,"default steering interval")
    for invalid: JSON in [["frame":true],["frame":1.5],["gesture":""],["duration":0],["x":2],["release":true]] {
        rejects("invalid steering request") { _ = try Steering(Action(correction.merging(invalid) { $1 })) }
    }
}

var fds: [Int32] = [-1,-1]
expect(socketpair(AF_UNIX,SOCK_STREAM,0,&fds) == 0,"local socket pair")
defer { close(fds[0]); close(fds[1]) }
let line = try jsonData(["op":"type","text":"hello\n你好"])
try IPC.write(fds[0],line.prefix(4))
try IPC.write(fds[0],line.suffix(from:4))
let read = try parse(IPC.readLine(fds[1]))
expect(read["text"] as? String == "hello\n你好","split writes, escaped newline and Unicode")
try IPC.write(fds[0],line)
rejects("oversized request") { _ = try IPC.readLine(fds[1],limit:8) }

// Permission checks must distinguish an unavailable device, a missing grant,
// and an optional iPhone setting. Use synthetic OCR observations only.
let readyInfo: JSON = ["live":true,"hidReady":true,"pointerReady":true,"peers":1]
func checks(_ info:JSON = readyInfo, camera:Access = .allowed, blue:Access = .allowed,
            radio:String = "on", cable:Bool? = true, page:TouchPage = .unknown) -> ConnectionChecks {
    ConnectionChecks(cameraAccess:camera,bluetoothAccess:blue,radioState:radio,cable:cable,info:info,touchPage:page)
}
expect(checks().blocker == nil, "working keyboard does not require touch")
expect(checks().touch.level == .manual, "HID alone never verifies AssistiveTouch")
expect(checks(camera:.denied).blocker?.id == "camera","camera denied")
expect(checks(camera:.pending).camera.level == .waiting,"camera pending")
expect(checks(camera:.restricted).camera.level == .blocked,"restricted access")
expect(checks(blue:.denied).blocker?.id == "bluetooth","Bluetooth permission")
expect(checks(radio:"off").radio.label == "蓝牙已关闭","Bluetooth power")
expect(checks(radio:"failed").blocker?.id == "bluetooth","failed HID service")
expect(checks([:],cable:false).usb.label == "未检测到设备","missing USB cable")
do {
    var discovery = VideoDiscovery()
    expect(discovery.poll(missing:nil, now:0) == .scan,"no reset without single trusted attachment")
    expect(discovery.poll(missing:1, now:1) == .scan,"allow initial discovery")
    expect(discovery.poll(missing:1, now:5.99) == .scan,"wait for video before retry")
    expect(discovery.poll(missing:1, now:6) == .suspend,"begin re-discovery")
    expect(discovery.poll(missing:1, now:6.1) == .wait,"ignore immediate disconnect callback")
    expect(discovery.poll(missing:1, now:6.5) == .resume,"resume after quiet interval")
    expect(discovery.poll(missing:1, now:20.99) == .scan,"throttle persistent failure")
    expect(discovery.poll(missing:1, now:21) == .suspend,"retry if still missing")
    expect(discovery.poll(missing:nil, now:21.3) == .wait,"unplug during suspension")
    expect(discovery.poll(missing:nil, now:21.5) == .resume,"restore discovery after unplug")
    expect(discovery.poll(missing:2, now:22) == .scan,"new attachment gets its own timer")
    expect(discovery.poll(missing:2, now:27) == .suspend,"replacement does not inherit backoff")
    expect(discovery.poll(missing:2, now:27.6) == .resume,"late callback")
    expect(discovery.poll(missing:nil, now:30) == .scan,"healthy video clears retry")
    expect(discovery.poll(missing:nil, now:90) == .scan,"leave healthy video untouched")
}
expect(DeviceFamily(product:"iPad") == .pad && DeviceFamily(product:"iPhone") == .phone,"supported USB products")
expect(DeviceFamily(product:"USB Camera") == nil && !DeviceFamily.isScreen(model:"USB Camera"),"ignore cameras")
expect(DeviceFamily.isScreen(model:"iOS Device") && DeviceFamily.isScreen(model:"iPadOS Device"),"muxed screen models")
expect(DeviceFamily.phone.landscapeKey != DeviceFamily.pad.landscapeKey,"independent orientation")
expect(checks(readyInfo.merging(["multipleDevices":true]) { $1 }).blocker?.id == "usb","mixed USB blocks input")
expect(checks([:]).usb.label == "已接线，等待画面","connected but no video")
do {
    var connection = USBReading()
    var discovery = VideoDiscovery()
    connection.update([1:.phone])
    expect(connection.missingVideo(active:false, at:1) == nil,"no hint before first video")
    connection.recordVideo(for:1, at:2)
    connection.record(nil,for:1,now:3)
    expect(connection.missingVideo(active:true, at:4) == nil,"healthy capture needs no discovery reset")
    func checkDiscovery(_ stamp: Double) -> VideoDiscovery.Step {
        discovery.poll(missing:connection.missingVideo(active:false,at:stamp),now:stamp)
    }
    expect(checkDiscovery(5) == .scan && checkDiscovery(10) == .suspend,"retry after simultaneous video and settings loss")
    expect(checkDiscovery(10.5) == .resume && checkDiscovery(25) == .suspend,"second discovery retry")
    expect(checkDiscovery(25.5) == .resume && checkDiscovery(40) == .scan,"bounded discovery after losing settings")
    expect(connection.current(at:40) == nil && connection.missingVideo(active:false,at:40) == nil,"video history grants no trust")
    let lost: JSON = ["usbVideoInterrupted":true,"live":false,"frameAgeMs":-1]
    expect(checks(lost).usb.label == "画面已中断" && checks(lost).blocker?.id == "usb","distinguish interrupted video")
    expect(checks(lost,cable:false).usb.label == "未检测到设备","unplug overrides history")
    connection.recordVideo(for:1, at:42)
    connection.update([2:.pad])
    connection.recordVideo(for:1, at:43)
    expect(connection.lastVideoAt == nil && connection.missingVideo(active:false,at:44) == nil,"new device rejects late frame")
    connection.recordVideo(for:2, at:45)
    connection.update([1:.phone,2:.pad])
    expect(connection.lastVideoAt == nil && connection.missingVideo(active:false,at:46) == nil,"ambiguous attachment clears video")
}
for flag in [true,false] {
    let trusted = ConnectionChecks(cameraAccess:.allowed,bluetoothAccess:.allowed,radioState:"on",
                                   cable:true,info:["live":false],usbTouch:flag)
    expect(trusted.usb.label == "已信任，正在恢复视频" && !trusted.usb.help.contains("点“信任”"),
           "valid USB session independent of switch value")
    expect(trusted.blocker?.id == "usb","a trusted phone still needs live video")
}
expect(checks(["frameAgeMs":4500]).usb.label == "视频已暂停","stale stream")
expect(checks(["live":true,"peers":2]).pairing.level == .blocked,"multiple BLE hosts")
expect(checks(["live":true,"hidReady":false]).blocker?.id == "pairing","pairing pending")
expect(checks(["live":true,"hidReady":true,"pointerReady":false]).blocker == nil,"keyboard only host")
func box(_ text:String,_ x:Double,_ y:Double) -> JSON {
    ["text":text,"x":x,"y":y,"confidence":0.97]
}
let title = box("触控",0.5,0.069), row = box("辅助触控",0.16,0.18)
let neighbor = box("触控调节",0.16,0.38)
func screen(_ items: [JSON],age:Int = 120,enabled:Bool = true) -> TouchPage {
    var info:JSON = ["live":true,"enabled":enabled,"ocrAgeMs":age,"size":[1200,2400],"elements":items]
    info = (try! parse(jsonData(info)))
    return TouchPage.inspect(info)
}
let off = screen([title,row,neighbor,box("关",0.88,0.18)])
let split: JSON = ["live":true,"enabled":true,"deviceFamily":"iPad","ocrAgeMs":75,"size":[2732,2048],
                   "elements":[box("触控",0.68,0.06),box("辅助触控",0.42,0.17),box("触控调节",0.42,0.28),
                               box("开",0.91,0.17),box("关",0.26,0.17)]]
expect(TouchPage.inspect(split) == .row(0.42,0.17,true),"tablet split settings ignores sidebar")
expect(TouchPage.inspect(split.merging(["deviceFamily":"iPhone"]) { $1 }) == .unknown,"no landscape phone false positive")
expect(checks(split,page:off).touch.level == .manual,"tablet native mouse is independent of AssistiveTouch")
expect(off == .row(0.16,0.18,false),"off on correct row")
expect(checks(page:off).touch.level == .blocked && checks(page:off).blocker == nil,"touch optional if off")
expect(screen([title,row,neighbor,box("开 〉",0.88,0.184)]) == .row(0.16,0.18,true),"on label")
expect(screen([title,row,neighbor,box("开",0.88,0.38)]) == .row(0.16,0.18,nil),"different row ignored")
expect(screen([row,neighbor]) == .unknown, "no settings title")
expect(screen([title,row,row,neighbor]) == .unknown, "ambiguous target")
expect(screen([title,row,neighbor],age:2200) == .unknown, "stale observations")
expect(screen([title,row,neighbor],enabled:false) == .unknown, "no analysis when paused")
expect(screen([box("辅助触控",0.5,0.08),box("自定顶层菜单",0.25,0.35)]) == .detail,"detail page confirmation")

// Unavailable or unexpected values must never be interpreted as an off switch.
expect(AssistiveTouchState.decode(NSNumber(value:1)) == true, "numeric on")
expect(AssistiveTouchState.decode(NSNumber(value:0)) == false, "numeric off")
expect(AssistiveTouchState.decode(NSNumber(value:false)) == nil, "unsupported Boolean")
expect(AssistiveTouchState.decode(NSNumber(value:3)) == nil, "unknown state")
expect(AssistiveTouchState.decode("1" as NSString) == nil, "wrong type")
var usbReading = USBReading()
usbReading.update([1:.phone])
usbReading.record(true,for:1,now:1)
usbReading.update([1:.phone,2:.pad])
expect(usbReading.multiple && usbReading.family == nil && usbReading.current(at:2) == nil,"mixed devices invalidate cache")
usbReading.update([2:.pad])
expect(!usbReading.multiple && usbReading.family == .pad && usbReading.current(at:2) == nil,"switch to tablet")
usbReading.attach([45])
expect(usbReading.due(at:1,inspecting:false) == 45,"initial query")
usbReading.record(true,for:45,now:1)
expect(usbReading.current(at:1.5) == true,"read when preview only")
expect(usbReading.due(at:2,inspecting:true) == nil,"no duplicate read")
expect(usbReading.due(at:3,inspecting:true) == 45,"panel refresh")
expect(usbReading.due(at:3,inspecting:false) == nil,"background stays idle")
usbReading.record(false,for:45,now:3)
expect(usbReading.current(at:4) == false,"switch changed")
expect(usbReading.current(at:24) == nil,"stale state expires")
usbReading.attach([46])
expect(usbReading.current(at:4) == nil,"replacement invalidates old state")
usbReading.record(true,for:45,now:5)
expect(usbReading.current(at:5) == nil,"discard obsolete probe")
usbReading.attach([46,48])
expect(usbReading.due(at:6,inspecting:true) == nil,"skip ambiguous USB devices")
usbReading.attach([46])
usbReading.record(true,for:46,now:7)
usbReading.record(nil,for:46,now:9)
expect(usbReading.current(at:10) == nil,"do not retain stale state after a failed query")
usbReading.attach([])
expect(usbReading.due(at:12,inspecting:true) == nil,"skip disconnected phones")
let previewChecks = ConnectionChecks(cameraAccess:.allowed,bluetoothAccess:.allowed,radioState:"on",
                                     cable:true,info:readyInfo,touchPage:off,usbTouch:true)
expect(previewChecks.touch.label == "已开启" && previewChecks.control.label == "仅预览","USB overrides OCR independently of control")
let noRadio = ConnectionChecks(cameraAccess:.pending,bluetoothAccess:.denied,radioState:"off",
                               cable:true,info:[:],usbTouch:false)
expect(noRadio.touch.label == "已关闭","independent of Bluetooth and camera")
expect(previewChecks.items.map { $0.id } == ["camera","bluetooth","usb","pairing","assistiveTouch","control"], "all checks present")
expect(previewChecks.items.allSatisfy { !$0.help.isEmpty && !$0.help.contains("测试点击") },"setup help on every row")
expect(previewChecks.camera.help.contains("隐私与安全性") && previewChecks.radio.help.contains("蓝牙"),"Mac configuration paths")
expect(previewChecks.touch.help.contains("辅助功能") && previewChecks.pairing.help.contains("设置") && previewChecks.usb.help.contains("信任"), "iPhone configuration paths")
expect(previewChecks.control.help.contains("允许控制"), "manual authorization explained")

// The video changes orientation while the title bar, status controls and inspector stay upright.
do {
    var layout = PreviewLayout()
    let visible = CGRect(x:-1440, y:24, width:1440, height:900)
    let minimum = CGSize(width:350, height:320)
    let portrait = CGSize(width:1200, height:2400)
    let landscape = CGSize(width:portrait.height, height:portrait.width)
    expect(PointerAxes.portrait.devicePoint(0.25,0.75) == (0.25,0.75), "native portrait HID")
    expect(PointerAxes.landscape.devicePoint(0.25,0.75) == (0.25,0.25), "landscape HID")
    expect(PointerAxes.oppositeLandscape.devicePoint(0.25,0.75) == (0.75,0.75), "opposite landscape HID")
    let testPoint = CGPoint(x:landscape.width / 3, y:landscape.height * 0.65)
    let (u,v) = PointerAxes.landscape.devicePoint(testPoint.x/landscape.width, testPoint.y/landscape.height)
    expect(abs(v*landscape.width-testPoint.x)<0.01 && abs((1-u)*landscape.height-testPoint.y)<0.01,
           "landscape track round trip")
    let square = CGRect(x:0, y:0, width:500, height:500)
    let center = CGPoint(x:250, y:250)
    let tablet = CGSize(width:1200,height:1600)
    let wideTablet = CGSize(width:1600,height:1200)
    let tabletPro = CGSize(width:2420,height:1668)
    for video in [portrait,landscape,tablet,wideTablet,tabletPro] {
        let image = PreviewLayout.videoRect(in:square,video:video)
        let middle = PreviewLayout.phonePoint(center,in:square,video:video)!
        expect(abs(middle.x-0.5) < 1e-10 && abs(middle.y-0.5) < 1e-10, "center tap")
        let p = CGPoint(x:image.minX + image.width/4, y:image.maxY - image.height/4)
        let tap = PreviewLayout.phonePoint(p,in:square,video:video)!
        expect(abs(tap.x - 0.25) < 0.0001 && abs(tap.y - 0.25) < 0.0001, "top-left phone coordinates")
    }
    expect(PreviewLayout.phonePoint(CGPoint(x:20,y:250),in:square,video:portrait) == nil, "ignore pillarbox")
    expect(PreviewLayout.phonePoint(CGPoint(x:250,y:20),in:square,video:landscape) == nil, "ignore letterbox")
    expect(PreviewLayout.phonePoint(center,in:square,video:.zero) == nil, "ignore missing feed")
    let panel = CGSize(width:462, height:478)
    let initial = CGRect(x:-1420, y:60, width:380, height:848)
    func fit(_ video: CGSize, _ frame: CGRect, screen: CGRect = visible) -> CGRect? {
        layout.fit(video:video, current:frame, preview:CGSize(width:frame.width-32, height:frame.height-149),
                   minimum:minimum, visible:screen, panelWidth:panel.width)
    }
    func matches(_ video: CGSize, _ frame: CGRect) -> Bool {
        abs((frame.width-32) / (frame.height-149) - video.width/video.height) < 0.005
    }
    expect(fit(.zero,initial) == nil, "no resize while USB is waiting")
    let wide = fit(landscape,initial)!
    expect(visible.contains(wide) && matches(landscape,wide), "start directly in landscape")
    var tabletLayout = PreviewLayout()
    var previous = initial
    for video in [tablet,wideTablet,tabletPro,portrait,tablet] {
        let rect = tabletLayout.fit(video:video,current:previous,
                                    preview:CGSize(width:previous.width-32,height:previous.height-149),
                                    minimum:minimum,visible:visible)!
        expect(visible.contains(rect) && matches(video,rect),"tablet window preserves aspect after device change")
        previous = rect
    }
    let neighbors = PreviewLayout.arrange(main:wide,panel:panel,visible:visible)
    expect(!neighbors.main.intersects(neighbors.panel) && visible.contains(neighbors.panel), "no inspector overlap")
    expect(fit(landscape,wide) == nil, "steady video leaves window alone")
    expect(fit(CGSize(width:landscape.width/2,height:landscape.height/2),wide) == nil, "same aspect at lower resolution")
    layout.rememberResize(CGSize(width:800,height:400))
    let tall = fit(portrait,wide)!
    expect(visible.contains(tall) && matches(portrait,tall), "landscape to portrait")
    let again = fit(landscape,tall)!
    expect(again.width == 832 && matches(landscape,again), "restore manual landscape size")
    expect(fit(portrait,again) == tall, "portrait size and position stay independent")
    let small = CGRect(x:0,y:23,width:1280,height:690)
    let smallWide = fit(landscape,tall,screen:small)!
    let pair = PreviewLayout.arrange(main:smallWide,panel:panel,visible:small)
    expect(small.contains(pair.main) && small.contains(pair.panel) && !pair.main.intersects(pair.panel), "smaller screen")
    expect(small.contains(fit(portrait,smallWide,screen:small)!), "portrait on a short screen")
    var startup = PreviewLayout()
    let withoutPanel = startup.fit(video:landscape,current:initial,preview:CGSize(width:348,height:699),
                                   minimum:minimum,visible:small)!
    let withPanel = startup.fit(video:landscape,current:withoutPanel,
                                preview:CGSize(width:withoutPanel.width-32,height:withoutPanel.height-149),
                                minimum:minimum,visible:small,panelWidth:panel.width)!
    expect(withPanel.width + panel.width + 10 <= small.width, "opening the inspector after rotation")
}

// A link interruption revokes input tokens immediately without losing the stream grant.
do {
    let host = UUID()
    let phone = InputLink(hosts:[host],keyboard:true,pointer:true)
    let keyboard = InputLink(hosts:[host],keyboard:true)
    let down = InputLink()
    var session = ControlSession()
    func update(_ link: InputLink, _ t: Double, usb: UInt64? = 45, video: Bool = true, access: Bool = true) {
        session.update(link,usb:usb,videoValid:video,access:access,now:t)
    }
    update(phone,0)
    expect(!session.enabled, "first connection requires consent")
    session.enable(phone,usb:45)
    let start = session.generation, grant = session.grant
    update(down,1)
    expect(session.reconnecting && !session.enabled && session.generation != start,"drop invalidates old input")
    expect(session.keepsStream(grant,now:5),"reader can wait through a short interruption")
    update(keyboard,15)
    expect(session.reconnecting && session.deadline == 61,"incomplete pointer does not extend recovery")
    update(phone,22)
    expect(session.enabled && session.recoveries == 1 && session.grant == grant,"same host reconnected")
    let recovered = session.generation
    update(phone,23)
    expect(session.generation == recovered && session.recoveries == 1,"steady connection does not regenerate")
    update(keyboard,25)
    expect(session.reconnecting && !session.enabled,"pointer-only drop is detected")
    session.pause()
    update(phone,26)
    expect(!session.enabled && !session.keepsStream(grant,now:26),"manual pause cancels recovery")
    for reason in ["late","USB","missing","peer","multiple","video","access"] {
        session.enable(phone,usb:45)
        let active = session.grant
        update(down,30)
        switch reason {
        case "late": update(phone,90)
        case "USB": update(phone,31,usb:46)
        case "missing": update(phone,31,usb:nil)
        case "peer": update(InputLink(hosts:[UUID()],keyboard:true,pointer:true),31)
        case "multiple": update(InputLink(hosts:[host,UUID()]),31)
        case "video": update(phone,31,video:false)
        default: update(phone,31,access:false)
        }
        update(phone,92)
        expect(!session.enabled && !session.reconnecting && !session.keepsStream(active,now:92),"revoke: " + reason)
    }
    session.enable(keyboard,usb:45)
    update(down,93)
    update(keyboard,94)
    expect(session.enabled,"keyboard-only grant recovers")
    session.pause()
    session.enable(phone,usb:nil)
    update(down,96,usb:nil)
    update(phone,97,usb:nil)
    expect(!session.enabled,"no recovery when USB identity is unknown")
    let checks = ConnectionChecks(cameraAccess:.allowed,bluetoothAccess:.allowed,radioState:"on",
        cable:true,info:["live":true,"reconnecting":true,"reconnectSeconds":23])
    expect(checks.pairing.label == "重连中" && checks.control.level == .waiting &&
           checks.pairing.help.contains("23"),"recovery UI reports pending rather than requesting consent")
}
for n in [-12,-1,1,12] {
    let report = try Action(["op":"scroll","steps":n]).scrollReport()
    expect(report == [0,0,0,UInt8(bitPattern:Int8(-n))],"signed vertical wheel")
}
for invalid: Any in [0,true,1.2,-13,13,"-1"] {
    rejects("invalid wheel steps") { _ = try Action(["op":"scroll","steps":invalid]).scrollReport() }
}

do {
    let tablet = PointerAxes.resolve(family:.pad,landscape:true,reversed:false)
    let inverted = PointerAxes.resolve(family:.pad,landscape:true,reversed:true)
    expect(tablet.devicePoint(0.25,0.625) == (0.25,0.625),"iPad follows displayed coordinates")
    expect(inverted.devicePoint(0.25,0.625) == (0.75,0.375),"inverted iPad rotates both axes")
    for family: DeviceFamily? in [.phone,.pad,nil] {
        expect(PointerAxes.resolve(family:family,landscape:false,reversed:true) == .portrait,"ignore override when upright")
        if family != .pad {
            expect(PointerAxes.resolve(family:family,landscape:true,reversed:false) == .landscape,"retain phone rotation")
            expect(PointerAxes.resolve(family:family,landscape:true,reversed:true) == .oppositeLandscape,"retain reverse rotation")
        }
    }
    var padDrag = PointerDrag(width:1600,height:1200,axes:tablet)
    var invertedDrag = PointerDrag(width:1600,height:1200,axes:inverted)
    expect(padDrag.move(dx:0.05,dy:-0.1) == [[1,42,193,0]],"tablet up and right")
    expect(invertedDrag.move(dx:0.05,dy:-0.1) == [[1,214,63,0]],"inverted tablet up and right")
    var drag = PointerDrag(width:1200,height:2400,axes:.portrait)
    var landscapeDrag = PointerDrag(width:2400,height:1200,axes:.landscape)
    var reversedDrag = PointerDrag(width:2400,height:1200,axes:.oppositeLandscape)
    expect(landscapeDrag.move(dx:0,dy:-0.1) == [[1,63,0,0]],"landscape up moves positive native x")
    expect(reversedDrag.move(dx:0,dy:-0.1) == [[1,193,0,0]],"reversed landscape up moves negative native x")
    expect(landscapeDrag.move(dx:0.05,dy:0) == [[1,0,63,0]],"landscape right moves positive native y")
    expect(reversedDrag.move(dx:0.05,dy:0) == [[1,0,193,0]],"reversed right moves negative native y")
    expect(drag.move(dx:0,dy:0).isEmpty,"stationary pointer")
    var packets = [[UInt8]]()
    for _ in 0..<128 { packets += drag.move(dx:0.5/128,dy:-0.25/128) }
    expect(packets.allSatisfy { $0[0] == 1 && $0[3] == 0 },"drag retains mouse down")
    expect(packets.reduce(0) { $0 + Int(Int8(bitPattern:$1[1])) } == 315,"preserve subpixel movement")
    expect(packets.reduce(0) { $0 + Int(Int8(bitPattern:$1[2])) } == -315,"upward drag")
    expect(drag.move(dx:1,dy:0).count == 5,"split long drags into valid signed distances")
}

// Check the actual MCP process without generating any HID input.
let binary = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("phonectl")
let child = Process()
let stdin = Pipe(), stdout = Pipe()
child.executableURL = binary
child.arguments = ["mcp"]
child.standardInput = stdin
child.standardOutput = stdout
try child.run()
let messages: [JSON] = [
    ["jsonrpc":"2.0","id":1,"method":"initialize","params":["protocolVersion":"2025-06-18"]],
    ["jsonrpc":"2.0","method":"notifications/initialized"],
    ["jsonrpc":"2.0","id":2,"method":"tools/list"],
    ["jsonrpc":"2.0","id":3,"method":"tools/call","params":["name":"iphone_tap","arguments":["x":0.5]] as JSON],
    ["jsonrpc":"2.0","id":4,"method":"tools/call","params":["name":"iphone_status","arguments":["op":"home"]] as JSON],
    ["jsonrpc":"2.0","id":5,"method":"tools/call","params":["name":"iphone_resume"]],
    ["jsonrpc":"2.0","id":6,"method":"ping"]
]
for m in messages { try stdin.fileHandleForWriting.write(contentsOf:jsonData(m)) }
try stdin.fileHandleForWriting.close()
let result = try stdout.fileHandleForReading.readToEnd() ?? Data()
child.waitUntilExit()
let replies = try result.split(separator:10).map { try parse(Data($0)) }
expect(replies.count == 6 && child.terminationStatus == 0, "notification is silent")
expect((replies[0]["result"] as? JSON)?["protocolVersion"] as? String == "2025-06-18", "MCP handshake")
let defs = (replies[1]["result"] as? JSON)?["tools"] as? [JSON] ?? []
expect(Set(defs.compactMap{$0["name"] as? String}) == Set(["status","observe","flow","steer","hover","sample","tap","swipe","scroll","type","key","home","pause"].map{"iphone_"+$0}),"MCP surface")
let tapSchema = defs.first { $0["name"] as? String == "iphone_tap" }?["inputSchema"] as? JSON
let tapProps = tapSchema?["properties"] as? JSON
expect(["requireText","waitForText","timeout"].allSatisfy { tapProps?[$0] != nil },"guarded tap schema")
for reply in replies[2...4] { expect((reply["error"] as? JSON)?["code"] as? Int == -32602, "reject malformed tools") }
expect(replies[5]["result"] != nil, "MCP ping")
print("\(passed) checks passed")
