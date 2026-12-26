import AppKit
import StreamCore

private final class DiagnosticRow: NSView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString:"")
    private let label = NSTextField(labelWithString:"")
    private let instruction = NSTextField(wrappingLabelWithString:"")
    private let action = NSButton(title:"打开设置", target:nil, action:nil)
    private var destination: String?
    private var previous: Check?

    init() {
        super.init(frame:.zero)
        name.font = .systemFont(ofSize:13,weight:.semibold)
        label.font = .systemFont(ofSize:12,weight:.medium)
        instruction.font = .systemFont(ofSize:12)
        instruction.textColor = .secondaryLabelColor
        instruction.maximumNumberOfLines = 3
        instruction.preferredMaxLayoutWidth = 390
        action.target = self
        action.action = #selector(openSettings)
        action.bezelStyle = .rounded
        action.controlSize = .small
        action.isHidden = true
        let header = NSStackView(views:[icon,name,NSView(),label,action])
        header.spacing = 7
        header.alignment = .centerY
        for view in [header,instruction] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant:78),
            header.leadingAnchor.constraint(equalTo:leadingAnchor),
            header.trailingAnchor.constraint(equalTo:trailingAnchor),
            header.topAnchor.constraint(equalTo:topAnchor,constant:9),
            header.heightAnchor.constraint(equalToConstant:21),
            icon.widthAnchor.constraint(equalToConstant:18),
            instruction.leadingAnchor.constraint(equalTo:leadingAnchor,constant:25),
            instruction.trailingAnchor.constraint(equalTo:trailingAnchor),
            instruction.topAnchor.constraint(equalTo:header.bottomAnchor,constant:3)
        ])
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }

    func update(_ check: Check, destination: String?) {
        guard check != previous || self.destination != destination else { return }
        previous = check
        self.destination = destination
        name.stringValue = check.name
        instruction.stringValue = check.help
        label.stringValue = check.label
        action.isHidden = destination == nil
        let style: (String, NSColor)
        switch check.level {
        case .ready: style = ("checkmark.circle.fill",.systemGreen)
        case .waiting: style = ("clock.fill",.systemOrange)
        case .blocked: style = ("exclamationmark.circle.fill",.systemRed)
        case .manual: style = ("info.circle.fill",.systemBlue)
        }
        label.textColor = style.1
        icon.contentTintColor = style.1
        icon.image = NSImage(systemSymbolName:style.0,accessibilityDescription:nil)
    }
    @objc private func openSettings() {
        guard let destination, let url = URL(string:"x-apple.systempreferences:" + destination) else { return }
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/System Settings.app"))
        }
    }
}

final class CheckPanel {
    private let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:462,height:1),
                                styleMask:[.titled,.closable], backing:.buffered, defer:false)
    private let fields: [KeyPath<ConnectionChecks, Check>] = [\.camera, \.radio, \.usb, \.pairing, \.touch]
    private lazy var rows = fields.map { _ in DiagnosticRow() }
    init() {
        panel.title = "权限与连接"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        let heading = NSTextField(labelWithString:"连接检查")
        heading.font = .systemFont(ofSize:19,weight:.semibold)
        let liveText = NSTextField(labelWithString:"状态自动更新")
        liveText.textColor = .secondaryLabelColor
        liveText.font = .systemFont(ofSize:12)
        let top = NSStackView(views:[heading,NSView(),liveText])
        top.alignment = .centerY
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let root = panel.contentView else { return }
        root.addSubview(stack)
        stack.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20).isActive = true
        stack.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20).isActive = true
        let topInset: CGFloat = 12
        stack.topAnchor.constraint(equalTo:root.topAnchor,constant:topInset).isActive = true
        func add(_ view:NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
        }
        add(top)
        top.heightAnchor.constraint(equalToConstant:35).isActive = true
        for row in rows {
            let line = NSBox()
            line.boxType = .separator
            add(line)
            add(row)
        }
        panel.setContentSize(NSSize(width:root.bounds.width, height:topInset + stack.fittingSize.height + 8))
    }

    func show(nextTo parent:NSWindow) {
        if !panel.isVisible { position(nextTo:parent) }
        panel.makeKeyAndOrderFront(nil)
        update(DiagnosticSnapshot())
    }

    func visibleWidth(on screen: NSScreen) -> CGFloat? {
        panel.isVisible && panel.screen == screen ? panel.frame.width : nil
    }

    func followRotation(of parent: NSWindow) {
        if panel.isVisible && panel.screen == parent.screen { position(nextTo:parent) }
    }

    private func position(nextTo parent: NSWindow) {
        guard let screen = parent.screen else { return }
        let frames = PreviewLayout.arrange(main:parent.frame, panel:panel.frame.size, visible:screen.visibleFrame)
        if frames.main.origin != parent.frame.origin && !parent.styleMask.contains(.fullScreen) {
            parent.setFrameOrigin(frames.main.origin)
        }
        panel.setFrameOrigin(frames.panel.origin)
    }

    func update(_ diagnostics: DiagnosticSnapshot) {
        USBMonitor.shared.setInspecting(panel.isVisible)
        guard panel.isVisible else { return }
        let checks = diagnostics.checks
        let info = diagnostics.status
        for (row,field) in zip(rows,fields) {
            let check = checks[keyPath:field]
            var target: String?
            if check.level == .blocked {
                if check.id == "camera" { target = "com.apple.preference.security?Privacy_Camera" }
                if check.id == "bluetooth" {
                    target = info["bluetoothPower"] as? String == "off" ?
                        "com.apple.BluetoothSettings" : "com.apple.preference.security?Privacy_Bluetooth"
                }
            }
            row.update(check,destination:target)
        }
    }
}
