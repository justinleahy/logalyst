import CoreBluetooth
import Foundation
import Observation

/// A foreground, read-only connection to the tape selected for this measurement session.
/// The central is created only in response to Connect, so manual entry never asks for Bluetooth.
@MainActor @Observable
final class SmartTape: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    static let service = CBUUID(string: "0783b03e-8535-b5a0-7140-a304d2495cb7")
    static let notifications = CBUUID(string: "0783b03e-8535-b5a0-7140-a304d2495cb8")

    enum State: Equatable {
        case idle, starting, scanning, choosing, connecting, connected, reconnecting(Int)
        case denied, failed(String)
    }

    struct Device: Identifiable {
        let id: UUID
        let name: String
        let signal: Int
    }

    private(set) var state = State.idle
    private(set) var devices: [Device] = []
    private(set) var reading = TapeReading()
    private var central: CBCentralManager?
    private var discovered: [UUID: CBPeripheral] = [:]
    private var selected: CBPeripheral?
    private var resumeID: UUID?
    private var timer: Task<Void, Never>?
    private var retries = 0

    /// An idle disconnect mustn't discard a measurement the user already held for review.
    var isMeasuring: Bool {
        switch state {
        case .idle, .denied, .failed: reading.held != nil
        default: true
        }
    }

    func start() {
        stop()
        startCentral()
    }

    private func startCentral() {
        state = .starting
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func select(_ device: Device) {
        guard let peripheral = discovered[device.id] else { return }
        central?.stopScan()
        devices.removeAll()
        discovered.removeAll()
        selected = peripheral
        connect()
    }

    func hold() { reading.hold() }
    func clear() { reading.clear() }

    func stop() {
        close()
        resumeID = nil
        state = .idle
    }

    func suspend() {
        guard central != nil else { return }
        resumeID = selected?.identifier
        close()
        state = .idle
    }

    func resume() {
        if resumeID != nil, central == nil { startCentral() }
    }

    private func close() {
        timer?.cancel()
        timer = nil
        central?.delegate = nil
        if central?.isScanning == true { central?.stopScan() }
        if let selected {
            selected.delegate = nil
            central?.cancelPeripheralConnection(selected)
        }
        selected = nil
        central = nil
        devices.removeAll()
        discovered.removeAll()
        reading.disconnected()
        retries = 0
    }

    private func fail(_ message: String) {
        stop()
        state = .failed(message)
    }

    private func schedule(after delay: Duration, _ action: @escaping @MainActor (SmartTape) -> Void) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            action(self)
        }
    }

    // MARK: Discovery

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .poweredOn:
            if let id = resumeID {
                resumeID = nil
                if let peripheral = central.retrievePeripherals(withIdentifiers: [id]).first {
                    selected = peripheral
                    connect()
                    return
                }
            }
            // Some tapes advertise only their name. Filter locally and never connect until selected.
            state = .scanning
            central.scanForPeripherals(withServices: nil)
            schedule(after: .seconds(15)) { tape in
                tape.central?.stopScan()
                if tape.devices.isEmpty {
                    tape.fail("No tape found. Wake your ES-Tape, disconnect it from other apps and try again.")
                } else {
                    tape.state = .choosing
                }
            }
        case .unauthorized:
            stop()
            state = .denied
        case .poweredOff:
            fail("Turn on Bluetooth in Settings, then try again.")
        case .unsupported:
            fail("Bluetooth is unavailable on this device. You can enter the measurement by hand.")
        case .resetting:
            fail("Bluetooth is restarting. Try again in a moment.")
        case .unknown:
            break
        @unknown default:
            fail("Bluetooth is unavailable. Try again later.")
        }
    }

    static func matches(name: String?, services: [CBUUID]) -> Bool {
        name?.caseInsensitiveCompare("ES-Tape") == .orderedSame || services.contains(service)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, state == .scanning, discovered[peripheral.identifier] == nil else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard Self.matches(name: name, services: services) else { return }
        discovered[peripheral.identifier] = peripheral
        devices.append(Device(id: peripheral.identifier, name: name ?? "Smart Tape", signal: RSSI.intValue))
    }

    // MARK: Connection and recovery

    private func connect() {
        guard let selected else { return }
        state = .connecting
        central?.connect(selected)
        // Core Bluetooth can leave a connection pending indefinitely when the tape is asleep.
        schedule(after: .seconds(10)) { $0.retry() }
    }

    static func reconnectDelay(attempt: Int) -> Duration? {
        switch attempt {
        case 1: .milliseconds(500)
        case 2: .seconds(1)
        case 3: .seconds(2)
        case 4...12: .seconds(5)
        default: nil
        }
    }

    private func retry() {
        guard state == .connecting || state == .connected else { return }
        selected?.delegate = nil
        if let selected, selected.state != .disconnected {
            central?.cancelPeripheralConnection(selected)
        }
        reading.disconnected()
        retries += 1
        guard let delay = Self.reconnectDelay(attempt: retries) else {
            fail("Lost connection. Wake the tape and connect again.")
            return
        }
        state = .reconnecting(retries)
        schedule(after: delay) { $0.connect() }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === self.central, peripheral === selected else { return }
        retry()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === self.central, peripheral === selected else { return }
        retry()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === selected, state == .connecting else { return }
        peripheral.delegate = self
        peripheral.discoverServices([Self.service])
    }

    // MARK: Notifications

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === selected, state == .connecting else { return }
        guard error == nil else { retry(); return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            fail("Couldn't find the ES-Tape service. Check the tape model and try again.")
            return
        }
        peripheral.discoverCharacteristics([Self.notifications], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === selected, state == .connecting, service.uuid == Self.service else { return }
        guard error == nil else { retry(); return }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.notifications }),
              characteristic.properties.contains(.notify) else {
            fail("This tape doesn't support ES-Tape measurement notifications.")
            return
        }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === selected, characteristic.uuid == Self.notifications,
              state == .connecting || state == .connected else { return }
        guard error == nil, characteristic.isNotifying else { retry(); return }
        timer?.cancel()
        state = .connected
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === selected, state == .connected, characteristic.uuid == Self.notifications else { return }
        guard error == nil, let data = characteristic.value else { retry(); return }
        // A connection that drops before sending any notifications still counts toward the retry limit.
        retries = 0
        reading.receive(TapePacket(data))
    }
}
