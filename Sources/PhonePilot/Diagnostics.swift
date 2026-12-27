import AVFoundation
import CoreBluetooth
import StreamCore

enum Permissions {
    static var camera: Access {
        switch AVCaptureDevice.authorizationStatus(for:.video) {
        case .authorized: return .allowed
        case .notDetermined: return .pending
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .unavailable
        }
    }
    static var bluetooth: Access {
        switch CBManager.authorization {
        case .allowedAlways: return .allowed
        case .notDetermined: return .pending
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .unavailable
        }
    }
    static var granted: Bool { camera == .allowed && bluetooth == .allowed }
}

struct DiagnosticSnapshot {
    let status: JSON
    let checks: ConnectionChecks

    init() {
        var info = live.status(vision:true)
        let usb = USBMonitor.shared.snapshot
        info["multipleDevices"] = usb.multiple
        info["usbVideoInterrupted"] = usb.lastVideoAt != nil && info["live"] as? Bool == false
        info["deviceFamily"] = usb.family?.rawValue
        if let family = usb.family, info["live"] as? Bool == true {
            info["usb"] = family.rawValue + " · USB"
        }
        let page = TouchPage.inspect(info)
        info.removeValue(forKey:"elements")
        let camera = Permissions.camera
        let bluetooth = Permissions.bluetooth
        let radio = hid.radioState
        let plugged = info["live"] as? Bool == true ? true : usb.devices.map { !$0.isEmpty }
        let direct = usb.current(at:now)
        if direct == nil && plugged == true { live.requestRecognition() }
        let fallback: Bool?
        if case let .row(_,_,value) = page { fallback = value } else { fallback = nil }
        info["assistiveTouchEnabled"] = direct ?? fallback
        info["assistiveTouchSource"] = direct != nil ? "usb" : (fallback != nil ? "video" : "unknown")
        checks = ConnectionChecks(cameraAccess:camera, bluetoothAccess:bluetooth, radioState:radio,
                                  cable:plugged, info:info, touchPage:page, usbTouch:direct)
        info["permissions"] = ["camera":camera.rawValue,"bluetooth":bluetooth.rawValue]
        info["checks"] = checks.items.map(\.json)
        info["videoFramesSkipped"] = video.skippedFrames
        info["videoRelay"] = video.relayStatus
        info["bluetoothPower"] = radio
        info["usbConnected"] = plugged
        info["nextStep"] = checks.blocker?.help ?? (checks.control.level == .ready ? nil : checks.control.help)
        status = info
    }
}
