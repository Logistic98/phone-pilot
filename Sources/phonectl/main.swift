import Foundation
import StreamCore

let args = CommandLine.arguments
do {
    guard args.count >= 2 else {
        throw Failure("phonectl status | observe | home | pause | video | mcp | tap|swipe|scroll|key|type|sample|flow|steer|hover '<json>'")
    }
    switch args[1] {
    case "--read-assistive-touch":
        guard let enabled = AssistiveTouchProbe.read() else { exit(2) }
        print(enabled ? "1" : "0")
    case "mcp": try mcp()
    case "video":
        guard args.count == 2 || (args.count == 3 && ["--fast","--local"].contains(args[2])) else {
            throw Failure("phonectl video [--fast|--local]")
        }
        try stream(fast:args.last == "--fast",local:args.last == "--local")
    default:
        guard ["status","observe","sample","flow","steer","hover","tap","swipe","scroll","type","key","home","pause"].contains(args[1]), args.count <= 3 else {
            throw Failure("invalid command")
        }
        var body = args.count == 3 ? try parse(Data(args[2].utf8)) : [:]
        body["op"] = args[1]
        let response = try request(body)
        try IPC.write(1,jsonData(response))
        if response["error"] != nil { exit(1) }
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
