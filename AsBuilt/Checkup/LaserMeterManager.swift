import Foundation
import CoreBluetooth
import AsBuiltCore

struct MeterReading: Equatable {
    let id = UUID()
    let metres: Double
    let date: Date
}

/// Connects to a Bluetooth laser meter (Leica DISTO, Bosch GLM) and publishes each distance.
/// Every raw packet is logged so unknown meters can be decoded after the first field test.
@MainActor
final class LaserMeterManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var status = "Not connected"
    @Published var scanning = false
    @Published var devices: [CBPeripheral] = []
    @Published var connected: CBPeripheral?
    @Published var lastReading: MeterReading?
    @Published var log: [String] = []
    private var central: CBCentralManager?
    private var wantScan = false
    private var stopTask: Task<Void, Never>?

    func startScan() {
        guard let central else {
            wantScan = true
            central = CBCentralManager(delegate: self, queue: nil) // created lazily: asks Bluetooth permission here
            return
        }
        guard central.state == .poweredOn else { status = "Turn on Bluetooth"; return }
        devices = connected.map { [$0] } ?? []
        central.scanForPeripherals(withServices: nil)
        scanning = true
        status = "Searching for 20 seconds. Press the Bluetooth button on your laser meter."
        stopTask?.cancel()
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { self?.stopScan() }
        }
    }

    func stopScan() {
        central?.stopScan()
        scanning = false
        if connected == nil { status = devices.isEmpty ? "No laser meter found. Turn it on and try again." : "Tap your laser meter in the list" }
    }

    func connect(_ p: CBPeripheral) {
        stopScan()
        if let c = connected { central?.cancelPeripheralConnection(c) }
        p.delegate = self
        central?.connect(p)
        status = "Connecting to \(p.name ?? "device")…"
    }

    func disconnect() {
        if let c = connected { central?.cancelPeripheralConnection(c) }
    }

    private func addLog(_ s: String) {
        log.append("\(Date().formatted(date: .omitted, time: .standard)) \(s)")
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    private func received(_ c: CBCharacteristic) {
        guard let data = c.value else { return }
        let bytes = [UInt8](data)
        addLog("\(c.uuid.uuidString.prefix(8)) \(bytes.map { String(format: "%02X", $0) }.joined(separator: " "))")
        guard let d = LaserMeterBLE.parse(characteristic: c.uuid.uuidString, bytes: bytes), d > 0, d < 300 else { return }
        if let last = lastReading, abs(last.metres - d) < 1e-6, Date().timeIntervalSince(last.date) < 0.5 { return }
        lastReading = MeterReading(metres: d, date: Date())
        addLog("→ \(String(format: "%.4f", d)) m")
    }

    // MARK: CBCentralManagerDelegate (main queue)

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            if state == .poweredOn, wantScan { wantScan = false; startScan() }
            else if state != .poweredOn { status = state == .unauthorized ? "Bluetooth is not allowed. Allow it in Settings, AsBuilt." : "Bluetooth is off" }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        MainActor.assumeIsolated {
            guard name != nil, !devices.contains(where: { $0.identifier == peripheral.identifier }) else { return }
            devices.append(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            connected = peripheral
            status = "Connected: \(peripheral.name ?? "meter")"
            addLog("connected \(peripheral.name ?? "")")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let msg = error?.localizedDescription ?? ""
        MainActor.assumeIsolated { status = "Connection failed \(msg)" }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if connected?.identifier == peripheral.identifier { connected = nil }
            status = "Disconnected"
            addLog("disconnected")
        }
    }

    // MARK: CBPeripheralDelegate

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for s in peripheral.services ?? [] {
                addLog("service \(s.uuid.uuidString)")
                peripheral.discoverCharacteristics(nil, for: s)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for c in service.characteristics ?? [] {
                addLog("char \(c.uuid.uuidString) props \(c.properties.rawValue)")
                if c.properties.contains(.notify) || c.properties.contains(.indicate) { peripheral.setNotifyValue(true, for: c) }
                if c.uuid.uuidString.uppercased() == LaserMeterBLE.boschCharacteristic {
                    peripheral.writeValue(Data(LaserMeterBLE.boschEnableSync), for: c, type: .withResponse)
                    addLog("bosch sync enabled")
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated { received(characteristic) }
    }
}
