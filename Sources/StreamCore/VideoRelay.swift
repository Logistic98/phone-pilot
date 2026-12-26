import Foundation
import Darwin

/// Private socket framing for the low-latency relay. The public stream format is independent.
/// Acknowledge only after the downstream write has actually completed.
public enum VideoRelay {
    private static let maximum = 8 * 1024 * 1024

    public static func send(_ data: Data, fd: Int32, active: () -> Bool) throws {
        guard (5...maximum).contains(data.count) else { throw Failure("视频帧长度无效") }
        let header = withUnsafeBytes(of:UInt32(data.count).bigEndian) { Data($0) }
        try IPC.write(fd,header)
        try IPC.write(fd,data)
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        var poller = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
        while active() && ProcessInfo.processInfo.systemUptime < deadline {
            let rc = Darwin.poll(&poller,1,60)
            if rc == 0 || (rc < 0 && errno == EINTR) { continue }
            var ack: UInt8 = 0
            guard rc > 0, Darwin.read(fd,&ack,1) == 1, ack == 1 else { break }
            return
        }
        throw Failure("视频接收端超时或断开")
    }

    // A successful write can leave hundreds of small P-frames in a Darwin
    // pipe. Its writer reports buffered bytes in st_size, not FIONREAD.
    // Keep the relay busy until the reader has actually consumed the frame.
    public static func writeFrame(_ data: Data, to fd: Int32) throws {
        var info = stat()
        guard fstat(fd,&info) == 0 else { throw Failure("无法检查视频输出") }
        guard (info.st_mode & S_IFMT) == S_IFIFO else { return try IPC.write(fd,data) }
        let flags = fcntl(fd,F_GETFL)
        guard flags >= 0, fcntl(fd,F_SETFL,flags | O_NONBLOCK) == 0 else {
            throw Failure("无法设置视频管道")
        }
        defer { _ = fcntl(fd,F_SETFL,flags) }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        try data.withUnsafeBytes { raw in
            var offset = 0
            while ProcessInfo.processInfo.systemUptime < deadline {
                if offset < raw.count {
                    let n = Darwin.write(fd,raw.baseAddress!.advanced(by:offset),raw.count-offset)
                    if n > 0 { offset += n; continue }
                    if n < 0 && errno == EINTR { continue }
                    guard n < 0, errno == EAGAIN else { throw Failure("视频管道中断") }
                    var poller = pollfd(fd:fd,events:Int16(POLLOUT),revents:0)
                    _ = Darwin.poll(&poller,1,25)
                    continue
                } else {
                    guard fstat(fd,&info) == 0 else { throw Failure("无法检查视频输出") }
                    if info.st_size == 0 { return }
                }
                Thread.sleep(forTimeInterval:0.002)
            }
            throw Failure("视频管道读取超时")
        }
    }

    public static func receive(_ fd: Int32, output: (Data) throws -> Void) throws {
        func read(_ length: Int) throws -> Data? {
            var data = Data(count:length)
            let n = try data.withUnsafeMutableBytes { bytes -> Int in
                var offset = 0
                while offset < length {
                    let n = Darwin.read(fd,bytes.baseAddress!.advanced(by:offset),length-offset)
                    if n < 0 && errno == EINTR { continue }
                    if n == 0 && offset == 0 { return 0 }
                    guard n > 0 else { throw Failure("视频帧中断") }
                    offset += n
                }
                return offset
            }
            return n == 0 ? nil : data
        }
        var started = false
        while let header = try read(4) {
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard (5...maximum).contains(length) else {
                throw Failure("低延迟视频不可用，请检查版本、控制授权和视频占用情况")
            }
            guard let frame = try read(length) else { throw Failure("视频帧中断") }
            try output(frame)
            started = true
            try IPC.write(fd,Data([1]))
        }
        if !started { throw Failure("没有视频数据") }
    }
}
