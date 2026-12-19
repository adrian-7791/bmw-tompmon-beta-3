import Foundation
import CoreBluetooth
import ActivityKit
import UserNotifications

enum ConnState { case disconnected, connecting, connected }

final class OBDManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var conn: ConnState = .disconnected {
        didSet { if conn != oldValue { pushActivity(force: true) } }
    }
    @Published var detail = "Pornesc Bluetooth..."
    @Published var ecuOK = false
    @Published var coolant = -1
    @Published var oil = -1
    @Published var trans = -1
    @Published var voltage: Double? = nil
    @Published var boost: Double? = nil
    @Published var boostNA = false
    @Published var warm = false
    @Published var paused = false
    @Published var terminalLog = ""
    @Published var oilTarget: Int { didSet { UserDefaults.standard.set(oilTarget, forKey: "oilTarget") } }
    @Published var coolantTarget: Int { didSet { UserDefaults.standard.set(coolantTarget, forKey: "coolantTarget") } }
    @Published var transTarget: Int { didSet { UserDefaults.standard.set(transTarget, forKey: "transTarget") } }

    var statusLine: String {
        if conn == .connected {
            return ecuOK ? "Adaptor OK · mașina răspunde" : "Adaptor OK · mașina nu răspunde (contact oprit?)"
        }
        return detail
    }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var buffer = ""
    private var current = ""
    private var rawPending: String?
    private var initQueue: [String] = []
    private var queue: [String] = []
    private var lastSent = Date()
    private var lastResponse = Date()
    private var lastUpdate = Date.distantPast
    private var initStarted = false
    private var keepAlive = false
    private var watchdog: Timer?
    private var activity: Activity<OBDAttributes>?
    private var baro = 101
    private var lastMap = -1

    private let roundInterval = 1.0      // secunde intre doua runde complete de citire
    private var roundStart = Date.distantPast
    private var roundCount = 0
    private var waiting = false

    // DID-uri specifice BMW F31 B47 (DDE 0x12) si ZF 8HP50 (EGS 0x18) - cadre complete de 8 octeti
    private var oilDidIndex = 0
    private var transDidIndex = 0
    private let oilCommands = ["1203225807000000", "120322D90A000000", "1203224817000000"]
    private let transCommands = ["1803223C0B000000", "180322D106000000", "1803222001000000"]

    private var bmwBlock: [String] {
        [
            "ATCAF0", "ATSH6F1",
            "ATCRA618", transCommands[transDidIndex],
            "ATCRA612", oilCommands[oilDidIndex],
            "ATCRA", "ATCAF1", "ATSH7DF"
        ]
    }

    private func buildRound() -> [String] {
        roundCount += 1
        var r = ["0105"]
        if roundCount % 5 == 1 { r += ["ATRV", "010B", "0133"] }
        return r + bmwBlock
    }

    override init() {
        let d = UserDefaults.standard
        oilTarget = d.object(forKey: "oilTarget") as? Int ?? 100
        coolantTarget = d.object(forKey: "coolantTarget") as? Int ?? 91
        transTarget = d.object(forKey: "transTarget") as? Int ?? 40
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        activity = Activity<OBDAttributes>.activities.first
        startWatchdog()
    }

    // MARK: conectare
    func startScan() {
        guard central.state == .poweredOn else {
            conn = .disconnected
            detail = "Bluetooth oprit"
            return
        }
        conn = .connecting
        if let idStr = UserDefaults.standard.string(forKey: "adapterID"),
           let uuid = UUID(uuidString: idStr),
           let known = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            peripheral = known
            known.delegate = self
            detail = "Conectare la adaptorul salvat..."
            central.connect(known, options: nil)
        } else {
            detail = "Caut vLinker..."
        }
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    func reconnect() {
        oilDidIndex = 0
        transDidIndex = 0
        oil = -1
        trans = -1
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.startScan() }
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn { startScan() }
        else { conn = .disconnected; detail = "Bluetooth oprit" }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        guard name.lowercased().contains("vlinker") || name.lowercased().contains("vgate") else { return }
        if let cur = peripheral, cur.state == .connected || cur.state == .connecting { return }
        c.stopScan()
        peripheral = p
        p.delegate = self
        conn = .connecting
        detail = "Conectare la \(name)..."
        c.connect(p, options: nil)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        UserDefaults.standard.set(p.identifier.uuidString, forKey: "adapterID")
        c.stopScan()
        conn = .connecting
        detail = "Adaptor găsit, caut serviciile..."
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        let why = error?.localizedDescription ?? "fără eroare"
        terminalLog += "Deconectat: \(why)\n"
        writeChar = nil
        current = ""
        initQueue = []
        queue = []
        rawPending = nil
        keepAlive = false
        initStarted = false
        waiting = false
        buffer = ""
        ecuOK = false
        conn = .disconnected
        detail = "Deconectat (\(why)), reconectez..."
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.conn = .connecting
            c.connect(p, options: nil)
        }
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        conn = .connecting
        detail = "Conectare eșuată, reîncerc..."
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { c.connect(p, options: nil) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] {
            if s.uuid.uuidString.count == 4 && s.uuid.uuidString.hasPrefix("18") { continue }
            p.discoverCharacteristics(nil, for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for ch in s.characteristics ?? [] {
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                p.setNotifyValue(true, for: ch)
            }
            if writeChar == nil && (ch.properties.contains(.write) || ch.properties.contains(.writeWithoutResponse)) {
                writeChar = ch
            }
        }
        if writeChar != nil && !initStarted {
            initStarted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.beginInit() }
        }
    }

    // MARK: ELM327
    private func write(_ s: String) {
        guard let p = peripheral, let w = writeChar else { return }
        let type: CBCharacteristicWriteType = w.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        p.writeValue((s + "\r").data(using: .ascii)!, for: w, type: type)
        lastSent = Date()
    }

    private func beginInit() {
        guard writeChar != nil else { return }
        detail = "Inițializare adaptor..."
        initQueue = ["ATZ", "ATE0", "ATL0", "ATS0", "ATH0", "ATSP6"]
        buffer = ""
        lastResponse = Date()
        sendNext()
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.writeChar != nil else { return }
            if self.keepAlive && Date().timeIntervalSince(self.lastSent) > 4 { self.keepAlive = false }
            if self.paused {
                if self.rawPending == nil && !self.keepAlive && Date().timeIntervalSince(self.lastSent) > 4 {
                    self.keepAlive = true
                    self.buffer = ""
                    self.write("ATI")
                }
                return
            }
            if self.conn == .connected && Date().timeIntervalSince(self.lastResponse) > 8 {
                self.conn = .connecting
                self.detail = "Fără răspuns de la adaptor..."
            }
            guard Date().timeIntervalSince(self.lastSent) > 4 else { return }
            self.buffer = ""
            self.sendNext()
        }
    }

    private func sendNext() {
        guard !paused, !waiting else { return }
        if !initQueue.isEmpty {
            current = initQueue.removeFirst()
        } else {
            if queue.isEmpty {
                let wait = roundInterval - Date().timeIntervalSince(roundStart)
                if wait > 0.02 {
                    waiting = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                        self.waiting = false
                        self.sendNext()
                    }
                    return
                }
                roundStart = Date()
                queue = buildRound()
            }
            current = queue.removeFirst()
        }
        write(current)
    }

    func setPaused(_ p: Bool) {
        paused = p
        if !p {
            buffer = ""
            queue = ["ATCEA", "ATCRA", "ATCAF1", "ATH0", "ATSP6", "ATSH7DF"]
            sendNext()
        }
    }

    func sendRaw(_ cmd: String) {
        let c = cmd.trimmingCharacters(in: .whitespaces).uppercased()
        guard !c.isEmpty, writeChar != nil else { terminalLog += "Neconectat\n"; return }
        if keepAlive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.sendRaw(cmd) }
            return
        }
        rawPending = c
        buffer = ""
        write(c)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let d = ch.value, let s = String(data: d, encoding: .ascii) else { return }
        buffer += s
        guard buffer.contains(">") else { return }
        let display = buffer.replacingOccurrences(of: ">", with: "").replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespaces)
        let resp = buffer.replacingOccurrences(of: ">", with: "")
            .replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: " ", with: "").uppercased()
        buffer = ""
        lastResponse = Date()
        if initStarted && conn != .connected { conn = .connected }
        if keepAlive { keepAlive = false; return }
        if let raw = rawPending {
            terminalLog += "> \(raw)\n\(display)\n"
            rawPending = nil
            return
        }
        handle(resp)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { self.sendNext() }
    }

    private func byte(after tag: String, in s: String) -> Int? {
        guard let r = s.range(of: tag) else { return nil }
        let rest = s[r.upperBound...]
        guard rest.count >= 2 else { return nil }
        return Int(rest.prefix(2), radix: 16)
    }

    private func word(after tag: String, in s: String) -> Int? {
        guard let r = s.range(of: tag) else { return nil }
        let rest = s[r.upperBound...]
        guard rest.count >= 4 else { return nil }
        return Int(rest.prefix(4), radix: 16)
    }

    private func handle(_ r: String) {
        switch current {
        case "0105":
            if let v = byte(after: "4105", in: r) { coolant = v - 40; ecuOK = true }
            else if r.contains("NODATA") || r.contains("UNABLE") || r.contains("CANERROR") { ecuOK = false; coolant = -1 }
        case "ATRV":
            if let v = Double(r.replacingOccurrences(of: "V", with: "")) { voltage = v }
        case "010B":
            if let v = byte(after: "410B", in: r) { lastMap = v; boost = Double(v - baro) / 100.0 }
            else if r.contains("NODATA") { boostNA = true }
        case "0133":
            if let v = byte(after: "4133", in: r) {
                baro = v
                if lastMap >= 0 { boost = Double(lastMap - baro) / 100.0 }
            }
        // Ulei transmisie (EGS 0x18 - ZF 8HP50)
        case _ where current.hasPrefix("180322"):
            let did = String(current.dropFirst(6).prefix(4))
            if let v = byte(after: "62" + did, in: r) {
                trans = (v == 0xFF) ? -1 : v - 40
            } else if r.contains("NODATA") || r.contains("7F22") {
                if transDidIndex + 1 < transCommands.count {
                    transDidIndex += 1
                } else {
                    trans = -2
                }
            }
        // Ulei motor (DDE 0x12 - B47)
        case _ where current.hasPrefix("120322"):
            let did = String(current.dropFirst(6).prefix(4))
            if let v = byte(after: "62" + did, in: r) {
                oil = (v == 0xFF) ? -1 : v - 40
            } else if r.contains("NODATA") || r.contains("7F22") {
                if oilDidIndex + 1 < oilCommands.count {
                    oilDidIndex += 1
                } else {
                    oil = -2
                }
            }
        default:
            return
        }
        evaluateWarm()
        pushActivity()
    }

    // MARK: încălzire
    private func evaluateWarm() {
        let pairs: [(Int, Int)] = [(oil, oilTarget), (coolant, coolantTarget), (trans, transTarget)].filter { $0.0 >= 0 }
        let now = !pairs.isEmpty && pairs.allSatisfy { $0.0 >= $0.1 }
        if now && !warm { notifyWarm() }
        if now != warm { warm = now }
    }

    private func notifyWarm() {
        let c = UNMutableNotificationContent()
        c.title = "Motor cald"
        c.body = "Toate temperaturile au atins ținta."
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "warm", content: c, trigger: nil))
    }

    // MARK: Live Activity
    private func state() -> OBDAttributes.ContentState {
        .init(coolant: coolant, oil: oil, trans: trans,
              coolantTarget: coolantTarget, oilTarget: oilTarget, transTarget: transTarget,
              connected: conn == .connected)
    }

    private func content() -> ActivityContent<OBDAttributes.ContentState> {
        ActivityContent(state: state(), staleDate: Date().addingTimeInterval(25))
    }

    func startActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, activity == nil else { return }
        activity = try? Activity.request(attributes: OBDAttributes(name: "TempMon"), content: content())
    }

    private func pushActivity(force: Bool = false) {
        if activity == nil { startActivity() }
        guard let a = activity else { return }
        if !force && Date().timeIntervalSince(lastUpdate) < 1 { return }
        lastUpdate = Date()
        let c = content()
        Task { await a.update(c) }
    }
}
