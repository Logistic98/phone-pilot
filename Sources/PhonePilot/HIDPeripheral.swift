import CoreBluetooth
import StreamCore
import Foundation

/// The Mac as a BLE keyboard + pointer (HID over GATT). Classic Bluetooth HID is out:
/// bluetoothd owns L2CAP PSM 17 and 19 on current macOS.
final class HIDPeripheral: NSObject, CBPeripheralManagerDelegate {
    static let shared = HIDPeripheral()

    let localName = "PhonePilot"

    private let queue = DispatchQueue(label: "PhonePilot.bluetooth",qos:.userInitiated)
    private let capacity = DispatchSemaphore(value:0)
    private var waitingForCapacity = false
    private var manager: CBPeripheralManager!
    private var servicesToAdd: [CBMutableService] = []
    private var published = false

    private var inputs: [ReportID: CBMutableCharacteristic] = [:]
    private var keyboardOutput: CBMutableCharacteristic!
    private var controlPoint: CBMutableCharacteristic!
    private var protocolMode: CBMutableCharacteristic!
    private var batteryLevel: CBMutableCharacteristic!
    private var serviceChanged: CBMutableCharacteristic!

    private var centrals: [UUID: CBCentral] = [:]
    private var subscriptions: [UUID: Set<ObjectIdentifier>] = [:]
    private var serviceChangedSent = Set<UUID>()
    private var outbox: [(CBMutableCharacteristic, Data, [CBCentral]?)] = []
    private var pressedPointer: (host: UUID, position: Data)?

    private var state: String = "starting"

    /// Called on the Bluetooth queue when a phone starts or stops listening for input.
    var onHostsChanged: ((InputLink) -> UUID?)?
    private var retry: DispatchWorkItem?

    private func notifyLink() {
        let hosts = hostsWithInput
        func subscribed(_ id: ReportID) -> Bool {
            guard hosts.count == 1, let host = hosts.first, let input = inputs[id] else { return false }
            return subscriptions[host]?.contains(ObjectIdentifier(input)) == true
        }
        let link = InputLink(hosts:hosts, keyboard:subscribed(.keyboard),
                             pointer:subscribed(.absolutePointer) && subscribed(.relativeMouse))
        if let peer = onHostsChanged?(link) { releaseOnQueue(peer) }
    }

    func start() {
        queue.async {
            self.manager = CBPeripheralManager(delegate: self, queue: self.queue)
        }
    }

    /// Phones subscribed to at least one input report.
    var connectedHosts: [UUID] {
        queue.sync { hostsWithInput }
    }

    private var hostsWithInput: [UUID] {
        let ids = Set(inputs.values.map(ObjectIdentifier.init))
        return subscriptions.filter { !$0.value.isDisjoint(with: ids) }.map(\.key)
    }

    var status: String { queue.sync { state } }
    var radioState: String {
        queue.sync {
            guard let manager else { return "starting" }
            switch manager.state {
            case .poweredOff: return "off"
            case .poweredOn: return state.hasPrefix("failed") || state.contains("advertising failed") ? "failed" : "on"
            case .unsupported: return "unsupported"
            case .unauthorized: return "denied"
            default: return "starting"
            }
        }
    }
    var ready: UUID? { subscribed(to: [.keyboard]) }
    var pointerReady: UUID? { subscribed(to: [.keyboard, .absolutePointer, .relativeMouse]) }
    var consumerReady: UUID? { subscribed(to: [.consumer]) }

    private func subscribed(to reports: [ReportID]) -> UUID? {
        queue.sync {
            let connected = hostsWithInput
            guard connected.count == 1, let peer = connected.first,
                  let ids = subscriptions[peer] else { return nil }
            for report in reports {
                guard let input = inputs[report], ids.contains(ObjectIdentifier(input)) else { return nil }
            }
            return peer
        }
    }

    func send(_ id: ReportID, _ bytes: [UInt8], to host: UUID, valid: () -> Bool) -> Bool {
        queue.sync {
            guard valid(), let c = inputs[id], let central = centrals[host], manager.state == .poweredOn,
                  subscriptions[host]?.contains(ObjectIdentifier(c)) == true else { return false }
            if !outbox.isEmpty { drain() }
            guard outbox.isEmpty, manager.updateValue(Data(bytes), for:c, onSubscribedCentrals:[central]) else {
                waitingForCapacity = true
                return false
            }
            if id == .absolutePointer {
                pressedPointer = bytes[0] == 0 ? nil : (host, Data([0] + bytes.dropFirst()))
            }
            return true
        }
    }

    // Only the worker holding inputLock waits here. Never wait on the Bluetooth queue.
    func waitForCapacity(until deadline: Double) {
        let remaining = deadline - now
        guard remaining > 0 else { return }
        _ = capacity.wait(timeout:.now() + min(remaining,0.02))
    }

    private func notifyCapacity() {
        guard waitingForCapacity else { return }
        waitingForCapacity = false
        capacity.signal()
    }

    func releaseAll(_ host: UUID) {
        queue.sync { releaseOnQueue(host) }
    }

    private func releaseOnQueue(_ host: UUID) {
        outbox.removeAll { $0.2?.first?.identifier == host }
        guard let central = centrals[host], manager.state == .poweredOn else { return }
        for id in [ReportID.relativeMouse, .keyboard, .consumer] {
            if let c = inputs[id], subscriptions[host]?.contains(ObjectIdentifier(c)) == true {
                outbox.append((c, Data(count: Self.length(id)), [central]))
            }
        }
        // A drag holds both HID reports. Release the absolute one at its last position.
        if let held = pressedPointer, held.host == host, let c = inputs[.absolutePointer],
           subscriptions[host]?.contains(ObjectIdentifier(c)) == true {
            outbox.append((c,held.position,[central]))
        }
        drain()
    }

    // MARK: GATT database

    private static func sig(_ short: String) -> CBUUID {
        CBUUID(string: "0000\(short)-0000-1000-8000-00805F9B34FB")
    }

    private func buildServices() -> [CBMutableService] {
        serviceChanged = CBMutableCharacteristic(
            type: CBUUID(string: "2A05"), properties: [.indicate], value: nil, permissions: [.readable])
        let gatt = CBMutableService(type: Self.sig("1801"), primary: true)
        gatt.characteristics = [serviceChanged]

        let info = CBMutableCharacteristic(
            type: CBUUID(string: "2A4A"), properties: [.read],
            value: Data([0x11, 0x01, 0x00, 0x02]), permissions: [.readable])
        let reportMap = CBMutableCharacteristic(
            type: CBUUID(string: "2A4B"), properties: [.read],
            value: Data(HIDReportMap.descriptor), permissions: [.readEncryptionRequired])
        controlPoint = CBMutableCharacteristic(
            type: CBUUID(string: "2A4C"), properties: [.writeWithoutResponse],
            value: nil, permissions: [.writeEncryptionRequired])
        protocolMode = CBMutableCharacteristic(
            type: CBUUID(string: "2A4E"), properties: [.read, .writeWithoutResponse],
            value: nil, permissions: [.readable, .writeable])

        var characteristics: [CBMutableCharacteristic] = [info, reportMap, controlPoint, protocolMode]
        for id in [ReportID.keyboard, .absolutePointer, .relativeMouse, .consumer] {
            let report = CBMutableCharacteristic(
                type: CBUUID(string: "2A4D"), properties: [.read, .notify],
                value: nil, permissions: [.readEncryptionRequired])
            report.descriptors = [CBMutableDescriptor(type: CBUUID(string: "2908"), value: Data([id.rawValue, 1]))]
            inputs[id] = report
            characteristics.append(report)
        }
        keyboardOutput = CBMutableCharacteristic(
            type: CBUUID(string: "2A4D"), properties: [.read, .write, .writeWithoutResponse],
            value: nil, permissions: [.readEncryptionRequired, .writeEncryptionRequired])
        keyboardOutput.descriptors = [
            CBMutableDescriptor(type: CBUUID(string: "2908"), value: Data([ReportID.keyboard.rawValue, 2]))
        ]
        characteristics.append(keyboardOutput)

        let hid = CBMutableService(type: Self.sig("1812"), primary: true)
        hid.characteristics = characteristics

        let device = CBMutableService(type: Self.sig("180A"), primary: true)
        device.characteristics = [
            CBMutableCharacteristic(
                type: CBUUID(string: "2A29"), properties: [.read],
                value: Data("PhonePilot".utf8), permissions: [.readable]),
            CBMutableCharacteristic(
                type: CBUUID(string: "2A50"), properties: [.read],
                value: Data([0x02, 0xFF, 0xFF, 0x00, 0x01, 0x00, 0x01]), permissions: [.readable]),
        ]

        batteryLevel = CBMutableCharacteristic(
            type: CBUUID(string: "2A19"), properties: [.read, .notify], value: nil, permissions: [.readable])
        let battery = CBMutableService(type: Self.sig("180F"), primary: true)
        battery.characteristics = [batteryLevel]

        return [gatt, hid, device, battery]
    }

    private func addNextService() {
        guard !servicesToAdd.isEmpty else {
            published = true
            advertise()
            return
        }
        manager.add(servicesToAdd.removeFirst())
    }

    private func advertise() {
        guard published, manager.state == .poweredOn, hostsWithInput.isEmpty,
              !manager.isAdvertising else { return }
        manager.startAdvertising([
            CBAdvertisementDataLocalNameKey: localName,
            CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: "1812")],
        ])
    }

    // MARK: CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        retry?.cancel()
        retry = nil
        published = false
        subscriptions.removeAll()
        centrals.removeAll()
        serviceChangedSent.removeAll()
        outbox.removeAll()
        pressedPointer = nil
        notifyCapacity()
        notifyLink()
        switch peripheral.state {
        case .poweredOn:
            state = "powered on"
            peripheral.removeAllServices()
            inputs = [:]
            published = false
            servicesToAdd = buildServices()
            addNextService()
        case .unauthorized:
            state = "bluetooth not allowed (System Settings > Privacy & Security > Bluetooth)"
        case .poweredOff:
            state = "bluetooth off"
        default:
            state = "bluetooth unavailable (\(peripheral.state.rawValue))"
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            state = "failed to add \(service.uuid): \(error.localizedDescription)"
            return
        }
        addNextService()
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error, (error as? CBError)?.code != .alreadyAdvertising {
            state = "advertising failed: \(error.localizedDescription)"
            retry?.cancel()
            let job = DispatchWorkItem { [weak self] in self?.advertise() }
            retry = job
            queue.asyncAfter(deadline:.now() + 2, execute:job)
        } else {
            if hostsWithInput.isEmpty { state = "advertising as \(localName)" }
            else { manager.stopAdvertising() }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let value: Data
        switch request.characteristic.uuid {
        case CBUUID(string: "2A4E"): value = Data([0x01])
        case CBUUID(string: "2A19"): value = Data([100])
        case CBUUID(string: "2A4D"): value = Data(count: reportLength(request.characteristic))
        default:
            peripheral.respond(to: request, withResult: .attributeNotFound)
            return
        }
        guard request.offset <= value.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = value.subdata(in: request.offset..<value.count)
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            remember(request.central)
            if request.characteristic.uuid == controlPoint.uuid {
                recoverStaleCacheIfNeeded(request.central)
            }
        }
        if let first = requests.first {
            peripheral.respond(to: first, withResult: .success)
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic
    ) {
        remember(central)
        subscriptions[central.identifier, default: []].insert(ObjectIdentifier(characteristic))
        if let (id, input) = inputs.first(where: { $0.value === characteristic }) {
            if id == .absolutePointer { peripheral.setDesiredConnectionLatency(.low,for:central) }
            outbox.append((input, Data(count: Self.length(id)), [central]))
            drain()
            hostsChanged()
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        let host = central.identifier
        subscriptions[host]?.remove(ObjectIdentifier(characteristic))
        outbox.removeAll { $0.0 === characteristic && $0.2?.first?.identifier == host }
        if characteristic === inputs[.absolutePointer], pressedPointer?.host == host { pressedPointer = nil }
        if subscriptions[host]?.isEmpty == true {
            subscriptions.removeValue(forKey:host)
            centrals.removeValue(forKey:host)
            serviceChangedSent.remove(host)
        }
        if outbox.isEmpty { notifyCapacity() }
        hostsChanged()
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        drain()
        if outbox.isEmpty { notifyCapacity() }
    }

    // MARK: Helpers


    private func hostsChanged() {
        let count = hostsWithInput.count
        outbox.removeAll { $0.2?.first.map { subscriptions[$0.identifier]?.isEmpty != false } ?? false }
        state = count == 0 ? "advertising as \(localName)" : "\(count) connected"
        if count == 0 {
            advertise()
        } else {
            retry?.cancel()
            retry = nil
            manager.stopAdvertising()
        }
        notifyLink()
    }

    private func drain() {
        while let (characteristic, data, targets) = outbox.first {
            guard manager.updateValue(data, for: characteristic, onSubscribedCentrals: targets) else { return }
            if characteristic === inputs[.absolutePointer] { pressedPointer = nil }
            outbox.removeFirst()
        }
    }

    private func remember(_ central: CBCentral) {
        centrals[central.identifier] = central
    }

    /// A bonded host that trusts a stale cache writes the Control Point but never subscribes.
    /// Service Changed makes it rediscover.
    private func recoverStaleCacheIfNeeded(_ central: CBCentral) {
        let subscribed = subscriptions[central.identifier] ?? []
        let hasInput = !subscribed.isDisjoint(with: inputs.values.map(ObjectIdentifier.init))
        guard !hasInput, subscribed.contains(ObjectIdentifier(serviceChanged)),
            !serviceChangedSent.contains(central.identifier)
        else { return }
        serviceChangedSent.insert(central.identifier)
        outbox.insert((serviceChanged, Data([0x10, 0x00, 0xFF, 0xFF]), [central]), at: 0)
        drain()
    }

    private func reportLength(_ characteristic: CBCharacteristic) -> Int {
        if characteristic === keyboardOutput { return 1 }
        if let id = inputs.first(where: { $0.value === characteristic })?.key { return Self.length(id) }
        return 0
    }

    private static func length(_ id: ReportID) -> Int {
        switch id {
        case .keyboard: 8
        case .absolutePointer: 5
        case .relativeMouse: 4
        case .consumer: 2
        }
    }

}
