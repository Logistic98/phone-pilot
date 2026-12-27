import AVFoundation
import CoreMediaIO
import StreamCore
import Vision

final class Capture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let control = DispatchQueue(label: "stream.setup")
    private let frames = DispatchQueue(label: "stream.frames", qos: .userInteractive)
    private let analysis = DispatchQueue(label: "stream.vision", qos: .userInitiated)
    private let slot = DispatchSemaphore(value: 1)
    private var session: AVCaptureSession?
    private var device: String?
    private var output: AVCaptureVideoDataOutput?
    private var lastAnalysis = 0.0
    var display: ((AVCaptureSession?) -> Void)?
    private var timer: DispatchSourceTimer?
    private var discovery = VideoDiscovery()
    private var sessionStarted = 0.0
    private var sessionAttachment: UInt64?

    // Opt into muxed device discovery before AVFoundation initializes its device cache.
    static func allowUSB(_ enabled: Bool = true) -> OSStatus {
        var address = CMIOObjectPropertyAddress(mSelector: UInt32(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: UInt32(kCMIOObjectPropertyElementMain))
        var flag: UInt32 = enabled ? 1 : 0
        return CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, 4, &flag)
    }

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { allowed in
            guard allowed else { live.reset("请在系统设置允许相机权限后重启"); return }
            self.control.async {
                // An authorization prompt may have delayed the initial opt-in.
                _ = Self.allowUSB()
                for event in [Notification.Name.AVCaptureDeviceWasConnected, Notification.Name.AVCaptureDeviceWasDisconnected] {
                    NotificationCenter.default.addObserver(forName: event, object: nil, queue: nil) { _ in
                        self.control.async { self.refresh() }
                    }
                }
                let timer = DispatchSource.makeTimerSource(queue: self.control)
                timer.setEventHandler { self.refresh() }
                timer.schedule(deadline: .now(), repeating: .seconds(3))
                timer.resume()
                self.timer = timer
            }
        }
    }

    private func refresh() {
        let lastFrame = live.lastFrameTime
        if let id = sessionAttachment, lastFrame > sessionStarted {
            USBMonitor.shared.recordVideo(for:id, at:lastFrame)
        }
        let usb = USBMonitor.shared.snapshot
        let trusted = usb.current(at:now) != nil
        let active = session?.isRunning == true && now - max(sessionStarted,lastFrame) < 8
        let missing = usb.missingVideo(active:active, at:now)
        let restored: OSStatus?
        switch discovery.poll(missing:missing, now:now) {
        case .suspend:
            _ = Self.allowUSB(false)
            control.asyncAfter(deadline:.now() + 0.5) { self.refresh() }
            return
        case .wait: return
        case .resume: restored = Self.allowUSB()
        case .scan: restored = nil
        }
        let candidates = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: nil,
                    position: .unspecified).devices
        let devices = candidates.filter { $0.isConnected && $0.hasMediaType(.muxed) && DeviceFamily.isScreen(model:$0.modelID) }
        if active, !usb.multiple, devices.count == 1, devices[0].uniqueID == device { return }
        if session != nil {
            live.reset("连接已断开")
            output?.setSampleBufferDelegate(nil, queue: nil)
            frames.sync {
                output = nil
                video.resetFormat()
            }
            DispatchQueue.main.async { self.display?(nil) }
            session?.stopRunning()
            session = nil
            sessionAttachment = nil
            device = nil
        }
        guard !usb.multiple, devices.count <= 1 else { live.reset("请只连接一台设备"); return }
        if devices.isEmpty {
            let rc = restored ?? Self.allowUSB()
            if rc != 0 { live.reset("USB 服务不可用 (\(rc))"); return }
            live.reset(trusted ? "已信任，正在恢复视频" : "等待 USB 视频源")
            return
        }
        do {
            let s = AVCaptureSession()
            let input = try AVCaptureDeviceInput(device: devices[0])
            guard s.canAddInput(input) else { throw Failure("USB 输入不可用") }
            s.addInput(input)
            let out = AVCaptureVideoDataOutput()
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            out.alwaysDiscardsLateVideoFrames = true
            guard s.canAddOutput(out) else { throw Failure("视频输出不可用") }
            s.addOutput(out)
            frames.sync { output = out }
            out.setSampleBufferDelegate(self, queue: frames)
            device = devices[0].uniqueID
            session = s
            sessionAttachment = usb.devices?.first
            sessionStarted = now
            live.reset("USB 屏幕视频", active: true)
            s.startRunning()
            DispatchQueue.main.async { self.display?(s) }
        } catch { live.reset("USB 连接失败 \(error.localizedDescription)") }
    }

    func captureOutput(_ sender: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sender === output, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        guard let token = live.record(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), buffer:buffer) else {
            video.resetFormat()
            return
        }
        video.feed(buffer, time: CMSampleBufferGetPresentationTimeStamp(sample), generation: token.0)
        guard now - lastAnalysis > 0.24, live.needsRecognition,
              slot.wait(timeout: .now()) == .success else { return }
        lastAnalysis = now
        analysis.async {
            defer { self.slot.signal() }
            autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["zh-Hans","en-US"]
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                request.minimumTextHeight = 0.01
                let handler = VNImageRequestHandler(cvPixelBuffer: buffer, options: [:])
                do { try handler.perform([request]) } catch { return }
                let results = (request.results ?? []).prefix(100).compactMap { item -> JSON? in
                    guard let text = item.topCandidates(1).first else { return nil }
                    let box = item.boundingBox
                    func rounded(_ n: CGFloat) -> Double { Double((n * 10000).rounded()) / 10000 }
                    return ["text":String(text.string.prefix(160)), "x":rounded(box.midX), "y":rounded(1-box.midY),
                            "w":rounded(box.width), "h":rounded(box.height), "confidence":rounded(CGFloat(text.confidence))]
                }
                live.recognize(results, token)
            }
        }
    }
}
