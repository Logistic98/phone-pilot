import Foundation
import Darwin

public struct Failure: Error, CustomStringConvertible {
    public let description: String
    public init(_ message: String) { description = message }
}

public typealias JSON = [String: Any]

public func jsonData(_ value: JSON) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) + Data([10])
}

public func parse(_ data: Data) throws -> JSON {
    guard let result = try JSONSerialization.jsonObject(with: data) as? JSON else { throw Failure("expected object") }
    return result
}

public enum IPC {
    public static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/PhonePilot", isDirectory: true)
    public static let path = directory.appendingPathComponent("control.sock").path

    public static func socketFD() throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure("socket unavailable") }
        prepare(fd)
        return fd
    }

    public static func prepare(_ fd: Int32) {
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
        var limit = timeval(tv_sec: 18, tv_usec: 0)
        for flag in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(fd, SOL_SOCKET, flag, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    public static func withAddress(_ f: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
        var address = sockaddr_un()
        let len = MemoryLayout<sockaddr_un>.size
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(len)
        let bytes = path.utf8CString.map { UInt8(bitPattern: $0) }
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure("socket path too long") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let ret = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(len)) }
        }
        guard ret == 0 else { throw Failure(String(cString: strerror(errno))) }
    }

    public static func write(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var i = 0
            while i < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: i), bytes.count - i)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure("socket closed") }
                i += n
            }
        }
    }

    public static func readLine(_ fd: Int32, limit: Int = 65536) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while result.count < limit {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw Failure("no response") }
            if let end = buffer[..<n].firstIndex(of: 10) {
                result.append(contentsOf: buffer[..<end])
                guard result.count <= limit else { break }
                return result
            }
            result.append(contentsOf: buffer[..<n])
        }
        throw Failure("request too large")
    }
}

public struct Action {
    public let name: String
    public let args: JSON
    public init(_ args: JSON) throws {
        guard let name = args["op"] as? String else { throw Failure("expected op") }
        self.name = name
        self.args = args
    }
    public func number(_ key: String, range: ClosedRange<Double> = 0...1) throws -> Double {
        guard let value = args[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              range.contains(value.doubleValue) else { throw Failure("invalid \(key), expected \(range)") }
        return value.doubleValue
    }
    public func scrollReport() throws -> [UInt8] {
        let steps = try number("steps", range: -12...12)
        guard steps != 0, steps.rounded() == steps else { throw Failure("滚动步数必须是非零整数") }
        return [0, 0, 0, UInt8(bitPattern: -Int8(steps))]
    }

    public func string(_ key: String, max: Int = 80) throws -> String {
        guard let value = args[key] as? String, !value.isEmpty, value.utf8.count <= max else {
            throw Failure("invalid \(key) (1...\(max) bytes)")
        }
        return value
    }
}
