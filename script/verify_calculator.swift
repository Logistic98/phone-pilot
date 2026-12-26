#!/usr/bin/env swift
import Foundation

// Run on demand only. Never resume a paused session from a script.
typealias Object = [String: Any]
struct Failed: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String) { description = reason }
}
struct Label {
    let text: String
    let x: Double
    let y: Double
    let height: Double
    init?(_ o: Object) {
        guard let t = o["text"] as? String, let x = o["x"] as? Double,
              let y = o["y"] as? Double, let h = o["h"] as? Double else { return nil }
        self.text = t.trimmingCharacters(in:.whitespacesAndNewlines)
        self.x = x
        self.y = y
        self.height = h
    }
}

func call(_ operation: String, _ args: Object = [:]) throws -> Object {
    let client = Process()
    let pipe = Pipe()
    client.executableURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/PhonePilot/bin/phonectl")
    let encoded = try JSONSerialization.data(withJSONObject:args)
    client.arguments = [operation, String(decoding:encoded,as:UTF8.self)]
    client.standardOutput = pipe
    try client.run()
    let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
    client.waitUntilExit()
    guard let reply = try JSONSerialization.jsonObject(with:data) as? Object else { throw Failed("响应格式错误") }
    if let error = reply["error"] as? String { throw Failed(error) }
    guard client.terminationStatus == 0 else { throw Failed("调用失败") }
    return reply
}

func readScreen(delay:Double = 0.45) throws -> [Label] {
    Thread.sleep(forTimeInterval:delay)
    let status = try call("status")
    guard status["enabled"] as? Bool == true, let frame = status["frames"] as? Int else {
        throw Failed("控制已暂停或连接已中断")
    }
    let view = try call("observe",["after":frame,"timeout":4])
    guard let labels = view["elements"] as? [Object] else { throw Failed("未读到新视频内容") }
    return labels.compactMap(Label.init)
}

// A numeric text field or a full-width PIN keypad must not qualify as Calculator.
// Require the 7–9 / 4–6 / 1–3 arrangement, in the left three of four columns.
func calculator(_ screen:[Label]) -> Bool {
    var found = Set<Int>()
    for label in screen {
        guard let n = Int(label.text), (1...9).contains(n), label.text.count == 1 else { continue }
        let x = 0.155 + 0.23 * Double((n-1)%3)
        let y = 0.80 - 0.107 * Double((n-1)/3)
        if abs(label.x-x)<0.073 && abs(label.y-y)<0.084 { found.insert(n) }
    }
    return found.count >= 5
}

func homeScreen(_ screen: [Label]) -> Bool {
    screen.contains { label in
        label.y > 0.78 && label.y < 0.90 && abs(label.x-0.5) < 0.12 &&
        ["搜索","搜尋","Search"].contains(where:label.text.hasSuffix)
    }
}

func findCalculator(_ screen:[Label]) throws -> [Label] {
    if calculator(screen) { return screen }
    guard homeScreen(screen) else {
        throw Failed("未确认主屏幕。请返回主屏幕或在手机上打开基础计算器后重试。")
    }
    _ = try call("key",["key":"space","modifiers":["cmd"]])
    let search = try readScreen(delay:0.85)
    guard search.contains(where: { $0.y > 0.8 && $0.x < 0.42 &&
          ($0.text.contains("搜索") || $0.text.contains("Search") || $0.text.contains("搜尋")) })
    else { throw Failed("未能确认搜索输入框") }
    _ = try call("type",["text":"calculator"])
    let matches = try readScreen(delay:1)
    guard matches.contains(where: { $0.y < 0.27 && $0.x < 0.35 &&
          ["计算器","計算機","Calculator"].contains($0.text) }),
          matches.contains(where: { $0.y < 0.15 &&
          ($0.text.contains("最佳") || $0.text.contains("Top Hit")) })
    else { throw Failed("首项未确认为计算器，已停止") }
    _ = try call("key",["key":"enter"])
    let next = try readScreen(delay:1.15)
    guard calculator(next) else { throw Failed("没有识别到竖屏基础计算器键盘，未输入算式") }
    return next
}

func numbers(_ screen:[Label]) -> [String] {
    screen.filter { $0.y < 0.47 && $0.height >= 0.022 }.map {
        $0.text.filter { $0 != "," && $0 != "，" && !$0.isWhitespace }
    }.filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
}

func verify() throws {
    let status = try call("status")
    guard status["live"] as? Bool == true, status["hidReady"] as? Bool == true,
          status["enabled"] as? Bool == true else {
        throw Failed("需要解锁手机、完成蓝牙配对，并在 PhonePilot 点「允许控制」")
    }
    defer { _ = try? call("pause") }
    _ = try findCalculator(readScreen())
    _ = try call("key",["key":"escape"])
    var labels = try readScreen()
    // Vision may omit the single zero inside the readout.
    let values = numbers(labels)
    guard calculator(labels), values.contains("0") ||
          (values.isEmpty && labels.contains(where:{ $0.text == "AC" }))
    else { throw Failed("未确认清零") }
    let left = Int.random(in: 10...29), right = Int.random(in: 10...29)
    _ = try call("type",["text":"\(left)"])
    labels = try readScreen()
    guard calculator(labels), numbers(labels).contains(String(left)) else { throw Failed("未确认第一个操作数") }
    _ = try call("type",["text":"*\(right)"])
    labels = try readScreen()
    guard calculator(labels), labels.contains(where: {
        let expression = $0.text.lowercased().replacingOccurrences(of:"×",with:"x")
            .replacingOccurrences(of:"*",with:"x").replacingOccurrences(of:" ",with:"")
        return $0.y < 0.47 && expression == "\(left)x\(right)"
    }) else {
        throw Failed("未确认第二个操作数")
    }
    _ = try call("key",["key":"enter"])
    let first = try readScreen(delay:0.65)
    let second = try readScreen(delay:0.2)
    guard calculator(first), calculator(second),
          let observed = numbers(first).first(where: { Int($0) == left * right }),
          numbers(second).contains(observed) else { throw Failed("两次新视频识别未能确认结果") }
    print("真机读数 \(observed)")
    _ = try call("home")
    let home = try readScreen(delay:1.0)
    guard !calculator(home), homeScreen(home)
    else { throw Failed("已发送 Home，未能确认主屏幕") }
    print("已确认主屏幕")
}

if CommandLine.arguments.dropFirst().first == "--run" {
    do { try verify() } catch {
        FileHandle.standardError.write(Data("验证未完成，\(error)\n".utf8))
        exit(1)
    }
} else {
    print("在已解锁的 iPhone 主屏幕或基础计算器中运行 swift script/verify_calculator.swift --run")
}
