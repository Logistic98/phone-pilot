import Foundation
import Darwin
import StreamCore

// A private system framework can change independently of the app. Keep it
// out of the UI process, load symbols optionally and never pair or write.
enum AssistiveTouchProbe {
    private typealias Device = UnsafeRawPointer
    private typealias List = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Call = @convention(c) (Device) -> Int32
    private typealias Read = @convention(c) (Device,CFString?,CFString?) -> Unmanaged<CFTypeRef>?

    static func read() -> Bool? {
        guard let library = dlopen("/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice",
                                   RTLD_LAZY | RTLD_LOCAL) else { return nil }
        func symbol<T>(_ name:String, _ type:T.Type) -> T? {
            guard let address = dlsym(library,name) else { return nil }
            return unsafeBitCast(address,to:T.self)
        }
        guard let list = symbol("AMDCreateDeviceList",List.self),
              let interface = symbol("AMDeviceGetInterfaceType",Call.self),
              let connect = symbol("AMDeviceConnect",Call.self),
              let disconnect = symbol("AMDeviceDisconnect",Call.self),
              let paired = symbol("AMDeviceIsPaired",Call.self),
              let trusted = symbol("AMDeviceValidatePairing",Call.self),
              let begin = symbol("AMDeviceStartSession",Call.self),
              let end = symbol("AMDeviceStopSession",Call.self),
              let value = symbol("AMDeviceCopyValue",Read.self),
              let devices = list()?.takeRetainedValue() else { return nil }

        return withExtendedLifetime(devices) {
            let usb = (0..<CFArrayGetCount(devices))
                .compactMap { CFArrayGetValueAtIndex(devices,$0) }.filter { interface($0) == 1 }
            guard usb.count == 1, let phone = usb.first, connect(phone) == 0 else { return nil }
            defer { _ = disconnect(phone) }
            guard paired(phone) == 1, trusted(phone) == 0, begin(phone) == 0 else { return nil }
            defer { _ = end(phone) }
            guard let raw = value(phone,"com.apple.Accessibility" as CFString,
                                  "AssistiveTouchEnabledByiTunes" as CFString)?.takeRetainedValue()
            else { return nil }
            return AssistiveTouchState.decode(raw)
        }
    }
}
