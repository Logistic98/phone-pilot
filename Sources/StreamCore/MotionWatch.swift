import Foundation

/// An optional client-side guard for sustained movement. Compare against a
/// fixed reference so slow movement accumulates instead of looking stationary.
public struct MotionWatch {
    private static let defaults: [JSON] = [0.26,0.39,0.55,0.68].flatMap { y in
        [0.24,0.37,0.63,0.76].map { x in ["x":x,"y":y] }
    }
    public let points: [JSON]
    private let interval: Double
    private let thresholdCap: Int
    private var reference: [Int] = []
    private var frame = -1
    private var since = 0.0, previous = 0.0
    private var observations = 0
    private var sawMovement = false
    public private(set) var samples = 0
    public private(set) var firstChangeMs: Int?

    public init(_ action: Action) throws {
        interval = try action.number("stopIfStill",range:0.5...3)
        let steps = try Flow(action).steps
        guard steps.count == 1, let step = steps.first, step.when.isEmpty,
              step.path.count == 1, step.path[0].hold >= interval else {
            throw Failure("停滞检测只适用于无起始等待的单段拖动，保持时间不能短于检测窗口")
        }
        if let raw = action.args["motionRegion"] {
            guard let box = raw as? JSON, box.keys.allSatisfy(["x","y","width","height"].contains) else {
                throw Failure("请指定有效的观察区域")
            }
            let start = try FlowPoint(box)
            let region = try Action(box.merging(["op":"flow"]) { $1 })
            let width = try region.number("width",range:0.02...1)
            let height = try region.number("height",range:0.02...1)
            guard start.x + width <= 1, start.y + height <= 1 else { throw Failure("观察区域超出画面") }
            // A compact position indicator can scroll by less than one
            // pixel per sample. Its averaged colors change more gradually.
            thresholdCap = max(width,height) <= 0.25 ? 7 : 14
            let offsets = [0.125,0.375,0.625,0.875]
            points = offsets.flatMap { y in
                offsets.map { x in ["x":start.x + x * width, "y":start.y + y * height] }
            }
        } else {
            points = Self.defaults
            thresholdCap = 14
        }
    }

    public mutating func stalled(_ sample: JSON, at time: Double) throws -> Bool {
        guard let next = sample["frame"] as? Int, next >= frame,
              let hex = sample["rgb"] as? [String], hex.count == points.count else {
            throw Failure("未收到有效的画面采样")
        }
        if next == frame { return false }
        let colors = try hex.map { word -> Int in
            guard word.utf8.count == 6, let value = Int(word,radix:16) else { throw Failure("颜色采样无效") }
            return value
        }
        // Dark scenes have less contrast. A lower noise floor still requires
        // a spatially distributed change, not one animated cursor or label.
        let changes = zip(colors,reference).filter { a,b in
            let peak = max(b & 255, (b >> 8) & 255, b >> 16)
            let threshold = min(thresholdCap, 5 + peak / 10)
            return [0,8,16].contains { shift in abs(((a >> shift) & 255) - ((b >> shift) & 255)) > threshold }
        }.count
        let reset = reference.isEmpty || time - previous > 0.24
        if reset {
            sawMovement = false
        } else if changes >= 4 {
            sawMovement = true
            if firstChangeMs == nil { firstChangeMs = Int(time * 1000) }
        }
        if reset || changes >= 4 {
            reference = colors
            since = time
            observations = 0
        }
        frame = next
        previous = time
        observations += 1
        samples += 1
        // A cloud-rendered scene may not have started moving yet. Allow an
        // initial response window, without delaying movement or button-up.
        return observations >= 5 && time - since >= (sawMovement ? interval : max(interval,1.5))
    }
}
