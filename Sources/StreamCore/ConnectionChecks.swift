import Foundation

public enum Access: String {
    case allowed, pending, denied, restricted, unavailable
}

public struct Check: Equatable {
    public enum Level: String { case ready, waiting, blocked, manual }
    public let id: String
    public let name: String
    public let level: Level
    public let label: String
    public let help: String
    public var json: JSON { ["id":id, "name":name, "level":level.rawValue, "status":label, "help":help] }
    init(_ id: String, _ name: String, _ level: Level, _ label: String, _ help: String) {
        self.id = id
        self.name = name
        self.level = level
        self.label = label
        self.help = help
    }
}

public struct ConnectionChecks {
    public let camera, radio, usb, pairing, touch, control: Check
    public var items: [Check] { [camera, radio, usb, pairing, touch, control] }
    public var blocker: Check? { items.prefix(4).first { $0.level != .ready } }

    public init(cameraAccess: Access, bluetoothAccess: Access, radioState: String,
                cable: Bool?, info: JSON, touchPage: TouchPage = .unknown, usbTouch: Bool? = nil) {
        func permission(_ title: String, _ id: String, _ access: Access, _ ok: String) -> Check {
            let name = "Mac " + title
            switch access {
            case .allowed: return Check(id,name,.ready,"已允许",ok)
            case .pending: return Check(id,name,.waiting,"等待授权","在 Mac 弹窗点“允许”。也可在“系统设置 → 隐私与安全性 → \(title)”中允许 PhonePilot。")
            case .denied: return Check(id,name,.blocked,"未允许","在“系统设置 → 隐私与安全性 → \(title)”中允许 PhonePilot，然后重新打开应用。")
            case .restricted: return Check(id,name,.blocked,"受限制","请在 Mac“系统设置 → 屏幕使用时间 → 内容与隐私”检查限制。若设备受管理，请联系管理员。")
            case .unavailable: return Check(id,name,.blocked,"无法确认","在“系统设置 → 隐私与安全性 → \(title)”中检查 PhonePilot。")
            }
        }
        camera = permission("相机","camera",cameraAccess,"Mac“系统设置 → 隐私与安全性 → 相机”中允许 PhonePilot，用于读取 USB 视频。")
        let bluetooth = permission("蓝牙","bluetooth",bluetoothAccess,"Mac“系统设置 → 蓝牙”中打开蓝牙，在“隐私与安全性 → 蓝牙”中允许 PhonePilot。")
        if bluetoothAccess != .allowed { radio = bluetooth }
        else if radioState == "off" {
            radio = Check("bluetooth","Mac 蓝牙",.blocked,"蓝牙已关闭","在 Mac“系统设置 → 蓝牙”中打开蓝牙，并在“隐私与安全性 → 蓝牙”中允许 PhonePilot。")
        } else if radioState == "unsupported" {
            radio = Check("bluetooth","Mac 蓝牙",.blocked,"不可用","当前 Mac 不支持所需的低功耗蓝牙外设功能。")
        } else if radioState == "failed" {
            radio = Check("bluetooth","Mac 蓝牙",.blocked,"启动失败","请检查 Mac 蓝牙状态，退出其他蓝牙键盘模拟工具，再重启 PhonePilot。")
        } else if radioState != "on" {
            radio = Check("bluetooth","Mac 蓝牙",.waiting,"正在启动","请等待蓝牙服务启动。若一直未就绪，请检查“系统设置 → 蓝牙”。")
        } else { radio = bluetooth }

        let family = (info["deviceFamily"] as? String).flatMap(DeviceFamily.init(rawValue:))
        let name = "iPhone 或 iPad"
        let source = info["usb"] as? String ?? ""
        let connected = info["live"] as? Bool == true
        if cameraAccess != .allowed {
            usb = Check("usb","USB 屏幕视频",.waiting,"等待相机权限","允许 Mac 相机权限后，连接并解锁 iPhone 或 iPad。")
        } else if info["multipleDevices"] as? Bool == true || source == "请只连接一台设备" {
            usb = Check("usb","USB 屏幕视频",.blocked,"多台设备","请只保留一台 iPhone 或 iPad 连接到 Mac。")
        } else if connected {
            usb = Check("usb","USB 屏幕视频",.ready,"画面正常","USB 视频已连接。首次连接时，若 Mac 询问配件权限请点“允许”，若 iPhone 或 iPad 询问信任请点“信任”。")
        } else if source.hasPrefix("USB 服务不可用") || source.hasPrefix("USB 连接失败") {
            usb = Check("usb","USB 屏幕视频",.blocked,"采集失败","请退出占用设备视频的应用，拔插数据线后重试。")
        } else if cable == false {
            usb = Check("usb","USB 屏幕视频",.waiting,"未检测到设备","用支持数据传输的 USB 线连接 iPhone 或 iPad。若 Mac 询问是否允许配件连接，请点“允许”。")
        } else if (info["frameAgeMs"] as? Int ?? -1) >= 0 {
            usb = Check("usb","USB 屏幕视频",.waiting,"视频已暂停","正在自动重连。请保持设备解锁，若仍无画面，请重新打开 PhonePilot。")
        } else if cable == true && info["usbVideoInterrupted"] as? Bool == true {
            usb = Check("usb","USB 屏幕视频",.waiting,"画面已中断",
                        "Mac 仍能检测到设备，正在重新查找视频源。请保持设备解锁，若画面未恢复，请重新插拔数据线。")
        } else if usbTouch != nil && cable == true {
            usb = Check("usb","USB 屏幕视频",.waiting,"已信任，正在恢复视频",
                        "已确认设备信任这台 Mac。请保持设备解锁，若仍无画面，请重新打开 PhonePilot。")
        } else {
            usb = Check("usb","USB 屏幕视频",.waiting,cable == true ? "已接线，等待画面" : "等待画面",
                        "请解锁设备。仅在出现提示时，才需在 Mac 点“允许”或在设备上点“信任”。已信任的设备无需重复操作。")
        }
        let reconnecting = info["reconnecting"] as? Bool == true
        let remaining = info["reconnectSeconds"] as? Int ?? 0
        let recovery = "正在等待原设备恢复蓝牙连接，剩余 \(remaining) 秒。保持 USB 连接，按 Esc 可取消自动恢复。"
        if reconnecting {
            pairing = Check("pairing","\(name) 蓝牙",.waiting,"重连中",recovery)
        } else if radio.level != .ready {
            pairing = Check("pairing","\(name) 蓝牙",.waiting,"等待 Mac 蓝牙","打开 Mac 蓝牙后，在 iPhone 或 iPad 的“设置 → 蓝牙”中选择 PhonePilot 或 Mac 名称并确认配对。")
        } else if (info["peers"] as? Int ?? 0) > 1 {
            pairing = Check("pairing","\(name) 蓝牙",.blocked,"多台设备","请断开其他已连接 PhonePilot 的蓝牙设备。")
        } else if info["hidReady"] as? Bool == true {
            pairing = Check("pairing","\(name) 蓝牙",.ready,"已连接","在 iPhone 或 iPad 的“设置 → 蓝牙”中选择 PhonePilot 或 Mac 名称并确认配对。请核对 USB 与蓝牙设备。")
        } else {
            pairing = Check("pairing","\(name) 蓝牙",.waiting,"等待配对","在 iPhone 或 iPad 的“设置 → 蓝牙”中选择 PhonePilot 或这台 Mac 的名称，并确认配对。")
        }
        let path = family == .pad ?
            "iPhone 或 iPad 的“设置 → 辅助功能 → 触控 → 辅助触控”。iPad 可先使用系统指针，若无响应再开启。" :
            "在 iPhone 或 iPad 的“设置 → 辅助功能 → 触控 → 辅助触控”。点击和滑动需要开启，键盘输入可跳过。"
        let observed: Bool?
        if case let .row(_,_,flag) = touchPage { observed = flag } else { observed = nil }
        if family == .pad && (usbTouch ?? observed) != true {
            touch = Check("assistiveTouch","辅助触控",.manual,(usbTouch ?? observed) == false ? "已关闭，可选" : "可选",path)
        } else if let enabled = usbTouch ?? observed {
            let label = usbTouch == nil ? (enabled ? "画面显示开启" : "画面显示关闭") :
                                          (enabled ? "已开启" : "已关闭")
            touch = Check("assistiveTouch","辅助触控",enabled ? .ready : .blocked,label,path)
        } else if cable == false {
            touch = Check("assistiveTouch","辅助触控",.manual,"等待 USB 连接",path)
        } else {
            touch = Check("assistiveTouch","辅助触控",.manual,"暂未读到",path)
        }
        let active = info["enabled"] as? Bool == true
        if reconnecting {
            control = Check("control","Codex 控制",.waiting,"等待自动恢复",recovery)
            return
        }
        let instructions = active ?
            "在 Mac 主窗口点“暂停并接管”或按 Esc。蓝牙短暂断连时会等待原设备自动恢复。" :
            "确认 USB 和蓝牙连接同一台 iPhone 或 iPad 后，在 Mac 主窗口右上角点“允许控制”。按 Esc 可暂停。"
        control = Check("control","Codex 控制",active ? .ready : .manual,
                        active ? "已允许" : "仅预览",instructions)
    }
}

// Only inspect current video OCR. A subscribed HID report does not prove that
// AssistiveTouch is enabled. Unknown text and unrelated settings fail closed.
public enum TouchPage: Equatable {
    case unknown, detail
    case row(Double,Double,Bool?)

    public static func inspect(_ info: JSON) -> TouchPage {
        let pad = info["deviceFamily"] as? String == DeviceFamily.pad.rawValue
        guard info["enabled"] as? Bool == true, info["live"] as? Bool == true,
              let age = info["ocrAgeMs"] as? Int, (0...1250).contains(age),
              let size = info["size"] as? [Int], size.count == 2, size[0] > 0, size[1] > 0, pad || size[1] > size[0],
              let items = info["elements"] as? [JSON] else { return .unknown }
        let labels = items.compactMap { d -> (String,Double,Double)? in
            guard let t = d["text"] as? String, let x = d["x"] as? Double, let y = d["y"] as? Double,
                  let c = d["confidence"] as? Double, c >= 0.65 else { return nil }
            return (t.filter { !$0.isWhitespace && !"〉›>》".contains($0) },x,y)
        }
        let titles = labels.filter { $0.2 < 0.23 }
        if titles.contains(where: { $0.0 == "辅助触控" }) &&
           labels.contains(where: { ["自定顶层菜单","自定操作","闲置时不透明度","始终显示菜单"].contains($0.0) }) {
            return .detail
        }
        guard titles.contains(where: { $0.0 == "触控" }),
              labels.contains(where: { ["触控调节","便捷访问","轻点背面","触感触控","轻点或轻扫唤醒"].contains($0.0) })
        else { return .unknown }
        let split = pad && titles.contains { $0.0 == "触控" && $0.1 > 0.55 }
        let horizontal = split ? 0.30...0.67 : 0.05...0.38
        let rows = labels.filter { $0.0 == "辅助触控" && horizontal.contains($0.1) && (0.10...0.48).contains($0.2) }
        guard rows.count == 1, let row = rows.first else { return .unknown }
        let values = labels.filter { $0.1 > max(0.65,row.1+0.12) && abs($0.2-row.2) < 0.014 && ["开","关","开启","关闭"].contains($0.0) }
        let on = values.count == 1 ? values[0].0.hasPrefix("开") : nil
        return .row(row.1,row.2,on)
    }
}
