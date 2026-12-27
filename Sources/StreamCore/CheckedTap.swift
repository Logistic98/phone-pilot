import Foundation

/// Shared by the CLI and MCP. Only the caller may decide to retry an input.
public enum CheckedTap {
    public static func run(_ body: JSON, exchange: (JSON) throws -> JSON) throws -> JSON {
        guard body["op"] as? String == "tap" else { return try exchange(body) }
        let required = try ObservationRequest.phrase(in:body, key:"requireText")
        let target = body["waitForText"]
        guard target != nil || body["timeout"] == nil else {
            throw Failure("点击的 timeout 需要与 waitForText 一起使用")
        }
        guard required != nil || target != nil else { return try exchange(body) }

        // Validate every parameter before dispatching a potentially irreversible tap.
        let action = try Action(body)
        let x = try action.number("x"), y = try action.number("y")
        let duration = body["duration"] == nil ? 0.12 : try action.number("duration", range:0.05...2)
        var observation: JSON = ["op":"observe"]
        observation["waitForText"] = target
        observation["timeout"] = body["timeout"]
        let check = try ObservationRequest(Action(observation))

        let status = try exchange(["op":"status"])
        let tablet = status["deviceFamily"] as? String == DeviceFamily.pad.rawValue
        guard status["enabled"] as? Bool == true, status["pointerReady"] as? Bool == true,
              status["multipleDevices"] as? Bool != true,
              tablet || status["assistiveTouchEnabled"] as? Bool != false, let frame = status["frames"] as? Int,
              let size = status["size"] as? [Int], let recoveries = status["reconnectCount"] as? Int else {
            throw Failure("控制会话未就绪，未发送点击")
        }
        let before = try exchange(["op":"observe","after":frame,"timeout":2])
        guard before["error"] == nil, before["timeout"] as? Bool != true,
              let observed = before["ocrFrame"] as? Int, observed > frame,
              let age = before["ocrAgeMs"] as? Int, (0...1500).contains(age),
              before["size"] as? [Int] == size, before["reconnectCount"] as? Int == recoveries,
              let boxes = before["elements"] as? [JSON] else {
            throw Failure("未能取得同一会话的新画面，未发送点击")
        }
        if let required, !boxes.contains(where:{ contains($0, text:required, x:x, y:y) }) {
            throw Failure("未能在指定坐标核实目标文字，未发送点击，请重新观察")
        }
        if target != nil && check.matches(frame:observed, elements:boxes) {
            throw Failure("页面已包含预期结果文字，未发送点击，请重新观察")
        }

        var result = try exchange(["op":"tap","x":x,"y":y,"duration":duration])
        guard target != nil, result["sent"] as? String == "tap", result["error"] == nil else { return result }
        // Failure to observe the result must never look like failure to send.
        result["verified"] = false
        result["warning"] = "点击已发送，页面变化未确认。请重新观察，不要自动重复点击。"
        guard let after = result["after"] as? Int else { return result }
        observation["after"] = after
        do {
            let next = try exchange(observation)
            if let error = next["error"] { result["observationError"] = error }
            if next["timeout"] as? Bool == true { result["timeout"] = true }
            guard next["error"] == nil, next["timeout"] as? Bool != true,
                  next["reconnectCount"] as? Int == recoveries,
                  let frame = next["ocrFrame"] as? Int, frame > after,
                  let boxes = next["elements"] as? [JSON],
                  check.matches(frame:frame, elements:boxes) else { return result }
            result["verified"] = true
            result["ocrFrame"] = frame
            result.removeValue(forKey:"warning")
        } catch {
            result["observationError"] = "读取点击结果时连接中断"
        }
        return result
    }

    private static func contains(_ box: JSON, text: String, x: Double, y: Double) -> Bool {
        guard let raw = box["text"] as? String, ObservationRequest.normalize(raw) == text,
              let cx = box["x"] as? Double, let cy = box["y"] as? Double,
              let w = box["w"] as? Double, let h = box["h"] as? Double, w > 0, h > 0 else { return false }
        return abs(cx - x) <= w/2 && abs(cy - y) <= h/2
    }
}
