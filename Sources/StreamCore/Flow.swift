import Foundation

public struct FlowPoint {
    public let x, y: Double

    public init(_ spec: JSON) throws {
        let args = try Action(spec.merging(["op":"flow"]) { _, value in value })
        x = try args.number("x")
        y = try args.number("y")
    }
}

public struct ColorTarget {
    public let point: FlowPoint
    let red, green, blue, tolerance: Int

    public init(_ spec: JSON) throws {
        guard spec.keys.allSatisfy(["x","y","rgb","tolerance"].contains),
              let hex = spec["rgb"] as? String, hex.utf8.count == 6, hex.allSatisfy(\.isHexDigit),
              let rgb = Int(hex, radix:16) else { throw Failure("rgb 需要 6 位十六进制颜色值") }
        red = rgb >> 16
        green = (rgb >> 8) & 255
        blue = rgb & 255
        point = try FlowPoint(spec)
        let args = try Action(spec.merging(["op":"flow"]) { _, value in value })
        let limit = spec["tolerance"] == nil ? 20 : try args.number("tolerance", range:0...64)
        guard let value = Int(exactly:limit) else { throw Failure("tolerance 需要整数") }
        tolerance = value
    }

    public func matches(_ sample: (Int,Int,Int)) -> Bool {
        abs(sample.0 - red) <= tolerance && abs(sample.1 - green) <= tolerance &&
            abs(sample.2 - blue) <= tolerance
    }
}

/// Parse the entire plan before the first input. A path owns a single press.
public struct Flow {
    public struct Segment {
        public let end: FlowPoint
        public let duration, hold: Double

        init(_ spec: JSON) throws {
            guard spec.keys.allSatisfy(["x","y","duration","hold"].contains) else {
                throw Failure("未知的路径参数")
            }
            end = try FlowPoint(spec)
            let args = try Action(spec.merging(["op":"flow"]) { _, value in value })
            duration = try args.number("duration", range:0.05...2)
            hold = spec["hold"] == nil ? 0 : try args.number("hold", range:0...8)
        }
    }

    public struct Step {
        public let start: FlowPoint
        public let path: [Segment]
        public let when, stopWhen, stopWhenGone, verify: [ColorTarget]
        public let duration, timeout, verifyTimeout: Double
        public let steerable: Bool

        init(_ spec: JSON) throws {
            guard spec.keys.allSatisfy(["x","y","duration","path","when","stopWhen","stopWhenGone","timeout","steerable","verify","verifyTimeout"].contains) else {
                throw Failure("未知的动作参数")
            }
            if let option = spec["steerable"] {
                guard let flag = option as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
                    throw Failure("steerable 需要布尔值")
                }
                steerable = flag.boolValue
            } else { steerable = false }
            start = try FlowPoint(spec)
            let args = try Action(spec.merging(["op":"flow"]) { _, value in value })
            func targets(_ key: String) throws -> [ColorTarget] {
                guard let value = spec[key] else { return [] }
                guard let rows = value as? [JSON], (1...6).contains(rows.count) else {
                    throw Failure("每组条件需要 1 至 6 个采样点")
                }
                return try rows.map(ColorTarget.init)
            }
            when = try targets("when")
            verify = try targets("verify")
            guard !verify.isEmpty || spec["verifyTimeout"] == nil else { throw Failure("verifyTimeout 需要搭配 verify") }
            verifyTimeout = verify.isEmpty ? 0 : try (spec["verifyTimeout"] == nil ? 1 : args.number("verifyTimeout",range:0.1...6))
            stopWhen = try targets("stopWhen")
            stopWhenGone = try targets("stopWhenGone")
            guard stopWhen.isEmpty || stopWhenGone.isEmpty else {
                throw Failure("stopWhen 和 stopWhenGone 不能同时指定")
            }
            guard !when.isEmpty || spec["timeout"] == nil else { throw Failure("timeout 需要搭配 when") }
            timeout = when.isEmpty ? 0 : try (spec["timeout"] == nil ? 2 : args.number("timeout", range:0.1...6))
            if let raw = spec["path"] {
                guard verify.isEmpty else { throw Failure("verify 仅用于点击") }
                guard let rows = raw as? [JSON], (1...16).contains(rows.count), spec["duration"] == nil else {
                    throw Failure("连续拖动需要 1 至 16 段，时长在每段内指定")
                }
                path = try rows.map(Segment.init)
                duration = path.reduce(0) { $0 + $1.duration + $1.hold }
            } else {
                guard stopWhen.isEmpty && stopWhenGone.isEmpty else { throw Failure("停止条件仅用于连续拖动") }
                path = []
                duration = spec["duration"] == nil ? 0.075 : try args.number("duration", range:0.05...2)
            }
            guard !steerable || (path.count == 1 && path[0].hold > 0) else {
                throw Failure("实时转向需要一段带保持时间的拖动")
            }
        }
    }

    public let steps: [Step]
    public init(_ action: Action) throws {
        guard let rows = action.args["steps"] as? [JSON], (1...8).contains(rows.count) else {
            throw Failure("flow 需要 1 至 8 个动作")
        }
        steps = try rows.map(Step.init)
        guard steps.dropLast().allSatisfy({ $0.verify.isEmpty }) else {
            throw Failure("verify 仅用于末步点击，中间步骤请使用下一步的 when")
        }
        guard steps.dropLast().allSatisfy({ $0.stopWhenGone.isEmpty }) else {
            throw Failure("stopWhenGone 仅用于最后一步，界面变化后请重新观察")
        }
        guard steps.dropFirst().allSatisfy({ !$0.when.isEmpty }),
              steps.dropLast().allSatisfy({ !$0.steerable }) else {
            throw Failure("后续动作必须指定 when，实时转向仅用于最后一步")
        }
        guard steps.reduce(0.0, { $0 + $1.duration + $1.timeout + $1.verifyTimeout }) <= 12 else {
            throw Failure("动作与等待时长合计不能超过 12 秒")
        }
    }
}

/// A correction applies only to a currently held, explicitly steerable path.
/// Release does not require fresh vision. Neither operation can start a press.
public struct Steering {
    public let gesture: String
    public let target: FlowPoint?
    public let frame: Int
    public let duration: Double

    public init(_ action: Action) throws {
        gesture = try action.string("gesture",max:36)
        guard UUID(uuidString:gesture) != nil else { throw Failure("手势编号无效") }
        if let release = action.args["release"] {
            guard let flag = release as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
                  action.args.keys.allSatisfy(["op","gesture","release"].contains) else {
                throw Failure("松开时仅指定 gesture 和 release:true")
            }
            target = nil
            frame = 0
            duration = 0
        } else {
            guard action.args.keys.allSatisfy(["op","gesture","frame","x","y","duration"].contains),
                  let value = Int(exactly:try action.number("frame",range:1...Double(Int.max))) else {
                throw Failure("转向需要当前视频帧号")
            }
            frame = value
            target = try FlowPoint(action.args)
            duration = action.args["duration"] == nil ? 0.08 : try action.number("duration",range:0.05...0.5)
        }
    }
}
