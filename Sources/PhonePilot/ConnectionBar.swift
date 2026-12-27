import AppKit
import StreamCore

final class ConnectionBar: NSView {
    let settings = NSButton(title:"权限与连接",target:nil,action:nil)
    private let cable = NSImageView()
    private let usb = NSTextField(labelWithString:"")
    private let divider = NSBox()
    private let indicator = NSImageView()
    private let bluetooth = NSTextField(labelWithString:"")
    private let hint = NSTextField(labelWithString:"")
    private var fullHint = "", shortHint = ""
    private var notice: (message:String, until:Double)?

    init() {
        super.init(frame:.zero)
        cable.image = NSImage(systemSymbolName:"display",accessibilityDescription:nil)
        indicator.image = NSImage(systemSymbolName:"circle.fill",accessibilityDescription:nil)
        indicator.imageScaling = .scaleProportionallyUpOrDown
        divider.boxType = .separator
        usb.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        bluetooth.font = .systemFont(ofSize:12,weight:.medium)
        hint.font = .systemFont(ofSize:12)
        for text in [usb,bluetooth,hint] {
            text.textColor = .secondaryLabelColor
            text.lineBreakMode = .byTruncatingTail
        }
        settings.bezelStyle = .rounded
        settings.font = .systemFont(ofSize:12,weight:.medium)
        settings.image = NSImage(systemSymbolName:"slider.horizontal.3",accessibilityDescription:nil)
        settings.imagePosition = .imageLeading
        for item in [cable,usb,divider,indicator,bluetooth,hint,settings] { addSubview(item) }
        heightAnchor.constraint(equalToConstant:46).isActive = true
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }

    func showNotice(_ message: String) {
        notice = (message,now + 2.5)
    }

    func update(checks: ConnectionChecks, video: CGSize, fps: Double, active: Bool, pointer: Bool) {
        let streaming = video != .zero
        let source = checks.camera.level == .ready ? checks.usb : checks.camera
        let radio = checks.radio.level == .ready ? checks.pairing : checks.radio
        let rate = String(format:fps.rounded() == fps ? "%.0f" : "%.1f",fps)
        usb.stringValue = streaming ? "USB  \(Int(video.width)) × \(Int(video.height))  ·  \(rate) fps" : source.label
        cable.contentTintColor = streaming ? .secondaryLabelColor : .systemOrange
        bluetooth.stringValue = radio.level == .ready ? "蓝牙已连接" :
            (radio.label.contains("蓝牙") ? radio.label : "蓝牙" + radio.label)
        indicator.contentTintColor = radio.level == .ready ? .systemGreen :
            (radio.level == .blocked ? .systemRed : .systemOrange)
        usb.toolTip = source.help
        bluetooth.toolTip = radio.help
        hint.textColor = .secondaryLabelColor
        if checks.control.level == .waiting {
            fullHint = checks.control.help
            shortHint = "等待原设备，Esc 取消"
        } else if let issue = checks.blocker {
            fullHint = issue.help
            shortHint = "打开「权限与连接」查看设置方法"
        } else if checks.touch.level == .blocked {
            fullHint = checks.touch.help
            shortHint = "点击需要开启辅助触控"
            hint.textColor = .systemOrange
        } else if !pointer {
            fullHint = "蓝牙指针未就绪，请在 iPhone 或 iPad 的「设置 → 蓝牙」中重新连接"
            shortHint = "请重新连接蓝牙指针"
        } else if !active {
            fullHint = "确认 USB 和蓝牙连接同一台 iPhone 或 iPad 后，点「允许控制」"
            shortHint = "核对设备后点「允许控制」"
        } else if let notice, now < notice.until {
            fullHint = notice.message
            shortHint = fullHint
            hint.textColor = .systemOrange
        } else {
            fullHint = "点击或拖动可操作 iPhone 或 iPad，按 Esc 暂停"
            shortHint = "点击或拖动，按 Esc 暂停"
        }
        hint.toolTip = fullHint
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let button = max(106,ceil(settings.fittingSize.width))
        let usbWidth = max(183,ceil(usb.intrinsicContentSize.width) + 6)
        let btWidth = ceil(bluetooth.intrinsicContentSize.width) + 6
        let wide = w >= usbWidth + btWidth + button + 315
        let y: CGFloat = wide ? 23 : 34
        func place(_ v:NSView,_ x:CGFloat,_ center:CGFloat,_ width:CGFloat,_ height:CGFloat) {
            v.frame = NSRect(x:x,y:floor(center-height/2),width:max(0,width),height:height)
        }
        place(settings,w-button,y,button,wide ? 30 : 24)
        place(cable,0,y,16,16)
        place(usb,22,y,min(usbWidth,w-button-28),17)
        let x: CGFloat = wide ? usb.frame.maxX + 23 : 4
        let lower: CGFloat = wide ? y : 11
        place(indicator,x,lower,8,8)
        place(bluetooth,x+13,lower,btWidth,17)
        place(divider,wide ? x-15 : bluetooth.frame.maxX+10,lower,1,12)
        let start = bluetooth.frame.maxX + (wide ? 24 : 20)
        let room = (wide ? settings.frame.minX - 12 : w) - start
        let available = ceil(fullHint.size(withAttributes:[.font:hint.font!]).width) + 6
        let message = wide && room >= available ? fullHint : shortHint
        if hint.stringValue != message { hint.stringValue = message }
        hint.alignment = wide ? .right : .left
        place(hint,start,lower,room,17)
    }
}
