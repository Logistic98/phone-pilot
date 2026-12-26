import Foundation
import Darwin
import StreamCore

func connected() throws -> Int32 {
    let fd = try IPC.socketFD()
    do { try IPC.withAddress { Darwin.connect(fd,$0,$1) } }
    catch { close(fd); throw error }
    return fd
}

func request(_ command: JSON) throws -> JSON {
    try CheckedTap.run(command, exchange:sendRequest)
}

private func sendRequest(_ command: JSON) throws -> JSON {
    var fd: Int32
    do { fd = try connected() } catch {
        guard command["op"] as? String == "status" else { throw Failure("PhonePilot 未运行，请先调用 iphone_status") }
        let task = Process()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/open")
        let root = FileManager.default.homeDirectoryForCurrentUser
        task.arguments = [root.appendingPathComponent("Applications/PhonePilot.app").path]
        task.standardOutput = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Failure("无法启动 PhonePilot.app") }
        var opened: Int32?
        for _ in 0..<40 {
            Thread.sleep(forTimeInterval:0.1)
            if let value = try? connected() { opened = value; break }
        }
        guard let value = opened else { throw Failure("PhonePilot 未就绪") }
        fd = value
    }
    defer { close(fd) }
    try IPC.write(fd,jsonData(command))
    return try parse(IPC.readLine(fd,limit:256*1024))
}

func stream(fast: Bool, local: Bool) throws {
    guard isatty(STDOUT_FILENO) == 0 else { throw Failure("请将视频标准输出接入读取程序") }
    let fd = try connected()
    defer { close(fd) }
    // A subscribed stream can be silent during the bounded BLE recovery window.
    var limit = timeval(tv_sec: Int(ControlSession.reconnectWindow) + 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    try IPC.write(fd,jsonData(["op":"video","fast":fast,"paced":fast || local,"local":local]))
    if fast || local {
        try VideoRelay.receive(fd) { try VideoRelay.writeFrame($0,to:STDOUT_FILENO) }
        return
    }
    var bytes = [UInt8](repeating:0,count:65536)
    var started = false
    while true {
        let n = Darwin.read(fd,&bytes,bytes.count)
        if n < 0 && errno == EINTR { continue }
        if n == 0 && started { return }
        guard n > 0 else { throw Failure("没有视频数据") }
        if !started && bytes[0] == 123 { throw Failure(String(decoding:bytes[..<n],as:UTF8.self)) }
        started = true
        try IPC.write(STDOUT_FILENO,Data(bytes[..<n]))
    }
}
