import AppKit
import AVFoundation
import StreamCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let server = Server()
    private let capture = Capture()
    private var window: NSWindow!
    private let picture = PreviewView()
    private let preview = AVCaptureVideoPreviewLayer()
    private var layout = PreviewLayout()
    private var family: DeviceFamily?
    private var reverse: NSMenuItem!
    private var transitioningFullScreen = false
    private let bar = ConnectionBar()
    private let state = NSTextField(labelWithString:"")
    private let toggle = NSButton(title:"允许控制",target:nil, action:nil)
    private let inspector = CheckPanel()
    private let emptyIcon = NSImageView()
    private let emptyTitle = NSTextField(labelWithString:"")
    private let emptyDetail = NSTextField(wrappingLabelWithString:"")
    private let empty = NSStackView()
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { try server.start() } catch {
            NSLog("PhonePilot: %@",String(describing:error))
            NSApp.terminate(nil)
            return
        }
        let menu = NSMenu()
        let item = menu.addItem(withTitle:"PhonePilot", action:nil, keyEquivalent:"")
        let sub = NSMenu()
        sub.addItem(withTitle:"暂停控制", action:#selector(stopControl), keyEquivalent:".").target = self
        sub.addItem(withTitle:"退出 PhonePilot",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        item.submenu = sub
        let connection = menu.addItem(withTitle:"连接",action:nil,keyEquivalent:"")
        let checkMenu = NSMenu()
        checkMenu.addItem(withTitle:"权限与连接…",action:#selector(showChecks),keyEquivalent:",").target = self
        reverse = checkMenu.addItem(withTitle:"反转横屏指针方向",action:#selector(reverseLandscape(_:)),keyEquivalent:"")
        reverse.target = self
        connection.submenu = checkMenu
        NSApp.mainMenu = menu

        let h = min(820, (NSScreen.main?.visibleFrame.height ?? 830)-55)
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:380,height:h),
            styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title = "PhonePilot"
        window.minSize = NSSize(width:350,height:320)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let root = window.contentView!
        picture.wantsLayer = true
        picture.layer?.backgroundColor = NSColor(white:0.07,alpha:1).cgColor
        picture.layer?.cornerRadius = 14
        picture.layer?.masksToBounds = true
        preview.videoGravity = .resizeAspect
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        picture.layer?.addSublayer(preview)

        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = 10
        empty.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.contentTintColor = .init(white:0.83,alpha:1)
        emptyIcon.symbolConfiguration = .init(pointSize:36,weight:.regular)
        emptyTitle.font = .systemFont(ofSize:17,weight:.semibold)
        emptyTitle.textColor = .white
        emptyDetail.font = .systemFont(ofSize:13)
        emptyDetail.textColor = .init(white:0.78,alpha:1)
        emptyDetail.alignment = .center
        emptyDetail.preferredMaxLayoutWidth = 260
        for v in [emptyIcon,emptyTitle,emptyDetail] { empty.addArrangedSubview(v) }
        picture.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo:picture.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo:picture.centerYAnchor),
            emptyDetail.widthAnchor.constraint(equalToConstant:260)
        ])
        state.font = .systemFont(ofSize:15,weight:.semibold)
        picture.notice = { [weak self] text in
            self?.bar.showNotice(text)
            self?.update()
        }
        toggle.target = self
        toggle.action = #selector(changeControl)
        toggle.bezelStyle = .rounded
        toggle.controlSize = .large
        let row = NSStackView(views:[state,NSView(),toggle])
        bar.settings.target = self
        bar.settings.action = #selector(showChecks)
        let stack = NSStackView(views:[row,picture,bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:16),
            stack.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-16),
            stack.topAnchor.constraint(equalTo:root.topAnchor,constant:10),
            stack.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-6),
            bar.widthAnchor.constraint(equalTo:stack.widthAnchor),
            row.widthAnchor.constraint(equalTo:stack.widthAnchor),
            picture.widthAnchor.constraint(equalTo:stack.widthAnchor)
        ])

        row.setContentHuggingPriority(.required,for:.vertical)
        picture.setContentHuggingPriority(.defaultLow,for:.vertical)
        root.layoutSubtreeIfNeeded()
        preview.frame = picture.bounds
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        capture.display = { [weak self] session in self?.preview.session = session }
        hid.onHostsChanged = { live.reconcile($0) }
        USBMonitor.shared.start()
        capture.start()
        hid.start()
        update()
        timer = Timer.scheduledTimer(withTimeInterval:0.35,repeats:true) { [weak self] _ in self?.update() }
        NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
            if event.keyCode == 53 { self.stopControl(); return nil }
            return event
        }
    }

    @objc private func showChecks() { inspector.show(nextTo:window) }
    @objc private func reverseLandscape(_ item:NSMenuItem) {
        picture.cancelPress()
        item.state = live.reverseLandscape() ? .on : .off
        if let family { UserDefaults.standard.set(item.state == .on,forKey:family.landscapeKey) }
    }
    @objc private func stopControl() { live.pause(); update() }
    @objc private func changeControl() {
        if live.hasGrant { live.pause() } else { live.enable() }
        update()
    }

    private func update() {
        let diagnostics = DiagnosticSnapshot()
        let info = diagnostics.status
        let checks = diagnostics.checks
        if let kind = (info["deviceFamily"] as? String).flatMap(DeviceFamily.init(rawValue:)), family != kind {
            picture.cancelPress()
            family = kind
            layout = PreviewLayout()
            let saved = UserDefaults.standard.bool(forKey:kind.landscapeKey)
            if saved != (info["reverseLandscape"] as? Bool == true) {
                reverse.state = live.reverseLandscape() ? .on : .off
            }
        }
        inspector.update(diagnostics)
        let active = info["enabled"] as? Bool == true
        let waiting = info["reconnecting"] as? Bool == true
        let stream = info["live"] as? Bool == true && checks.camera.level == .ready
        let size = info["size"] as? [Int] ?? [0,0]
        state.stringValue = active ? "已允许本机控制" : waiting ? "蓝牙重连中" : stream ? "仅预览" : "等待 iPhone 或 iPad"
        state.textColor = active ? .systemGreen : waiting ? .systemOrange : .labelColor
        toggle.title = active ? "暂停并接管" : waiting ? "取消重连" : "允许控制"
        toggle.isEnabled = active || waiting || checks.blocker == nil
        toggle.bezelColor = active ? .systemRed : .controlAccentColor
        let usbCheck = checks.camera.level == .ready ? checks.usb : checks.camera
        let video = stream ? CGSize(width:size[0],height:size[1]) : .zero
        let pointer = info["pointerReady"] as? Bool == true
        bar.update(checks:checks, video:video, fps:info["fps"] as? Double ?? 0, active:active, pointer:pointer)
        picture.configure(video:video,enabled:stream && active && pointer && checks.touch.level != .blocked)
        empty.isHidden = stream
        preview.isHidden = !stream
        if !stream {
            if emptyTitle.stringValue != usbCheck.label {
                emptyIcon.image = NSImage(systemSymbolName:usbCheck.id == "camera" ? "camera" : (family == .pad ? "ipad" : "iphone"),
                                          accessibilityDescription:nil)
                emptyTitle.stringValue = usbCheck.label
            }
            emptyDetail.stringValue = usbCheck.help
        }
        if stream { fitPreview(video) }
    }

    func windowDidResignKey(_ notification: Notification) { picture.cancelPress() }
    func windowWillStartLiveResize(_ notification: Notification) { picture.cancelPress() }

    private func fitPreview(_ video: CGSize) {
        guard !window.inLiveResize, !window.isMiniaturized, !transitioningFullScreen,
              !window.styleMask.contains(.fullScreen), let screen = window.screen else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        guard let frame = layout.fit(video: video, current: window.frame, preview: picture.bounds.size,
                                     minimum: window.minSize, visible: screen.visibleFrame,
                                     panelWidth: inspector.visibleWidth(on: screen)) else { return }
        picture.cancelPress()
        window.setFrame(frame, display:true)
        inspector.followRotation(of: window)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard !transitioningFullScreen, !window.styleMask.contains(.fullScreen) else { return }
        layout.rememberResize(picture.bounds.size)
    }

    func windowWillEnterFullScreen(_ notification: Notification) { transitioningFullScreen = true }
    func windowDidEnterFullScreen(_ notification: Notification) { transitioningFullScreen = false }
    func windowWillExitFullScreen(_ notification: Notification) { transitioningFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { transitioningFullScreen = false; update() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { transitioningFullScreen = false }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { transitioningFullScreen = false }

    func windowWillClose(_ notification: Notification) { live.pause(); NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { live.pause(); unlink(IPC.path) }
}

_ = Capture.allowUSB()
let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
