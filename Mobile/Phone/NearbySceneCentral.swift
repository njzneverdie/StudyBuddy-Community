import Foundation
import CoreBluetooth
import SwiftUI
import WidgetKit
import UIKit

@MainActor
final class NearbySceneCentral: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
  static let shared = NearbySceneCentral()

  @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "nearbySceneEnabled")
  @Published private(set) var status = ""
  @Published private(set) var receivedAt: Date?

  private let service = CBUUID(string: NearbySceneWire.serviceUUID)
  private let challenge = CBUUID(string: NearbySceneWire.challengeUUID)
  private let proof = CBUUID(string: NearbySceneWire.proofUUID)
  private let stream = CBUUID(string: NearbySceneWire.snapshotUUID)
  // The old service is a discovery hint only. Every connection must prove v2 possession.
  private let legacyService = CBUUID(string: "88B76358-BB2F-4FC5-89AC-51A91FC03010")
  private let peripheralPreference = "nearbyScenePeripheral.v2"
  private let legacyPeripheralPreference = "nearbyScenePeripheral"
  private var manager: CBCentralManager?
  private var peer: CBPeripheral?
  private var pendingKnown: CBPeripheral?
  private var pendingStart: TimeInterval = 0
  private var secret: Data?
  private var selection: PhoneStore.NearbySelection?
  private var assembler = NearbySceneWire.Assembler()
  private enum Handshake {
    case idle, sentHello(Data), readingChallenge(Data), sentProof(NearbySceneWire.Session), ready(NearbySceneWire.Session)
  }
  private var handshake: Handshake = .idle
  private var authenticated: Bool {
    if case .ready = handshake { return true }
    return false
  }
  private var resettingSubscription = false
  private var rejected: [UUID: Date] = [:]
  private var candidates: [CBService] = []
  private var staleRestoredScan = false
  private var retry: Task<Void, Never>?
  private var deadline: Task<Void, Never>?

  private enum Stage: String {
    case restoring, managerCreated, poweredOn, radioUnavailable, keyUnavailable, scanning
    case systemV2, systemLegacy, pendingKnown, advertisement, advertisedPending, advertisedDisconnected, connecting, connected
    case discovering, missingService, servicesFound, characteristicsFound, helloSent, challengeRequested
    case macAuthenticated, proofAccepted, subscribed, snapshotReceived, rejectedProof
    case handshakeTimeout, disconnected, connectionFailed, attError, invalidPacket
  }
  private struct Event: Codable {
    let time: Date
    let stage: String
    let peripheralState: Int?
    let bluetoothError: Int?
    let attError: Int?
  }
  private var traceEvents: [Event] = []
  private var traceURL: URL { URL.cachesDirectory.appendingPathComponent("StudyBuddy.nearby-v2-trace.json") }

  private func trace(_ stage: Stage, peripheral: CBPeripheral? = nil, error: Error? = nil) {
    let now = Date()
    let rules = PhoneRules.shared
    traceEvents.removeAll { now.timeIntervalSince($0.time) > rules.nearbyTraceLifetimeSeconds }
    if let previous = traceEvents.last(where: { $0.stage == stage.rawValue }),
       now.timeIntervalSince(previous.time) < rules.nearbyRetrySeconds { return }
    if stage == .snapshotReceived && traceEvents.last?.stage == stage.rawValue { return }
    let nsError = error as NSError?
    traceEvents.append(Event(time: now, stage: stage.rawValue, peripheralState: peripheral?.state.rawValue,
                             bluetoothError: nsError?.domain == CBErrorDomain ? nsError?.code : nil,
                             attError: nsError?.domain == CBATTErrorDomain ? nsError?.code : nil))
    traceEvents = Array(traceEvents.suffix(rules.nearbyTraceCapacity))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try? encoder.encode(traceEvents).write(to: traceURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  private var provisionURL: URL {
    URL.cachesDirectory.appendingPathComponent("StudyBuddy.nearby-key.v1")
  }

  private func provisionedKey() -> Data? {
    let url = provisionURL
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    guard let bytes = try? file.read(upToCount: 33), bytes.count == 32 else { return nil }
    // Caches is excluded from iCloud and Finder backups, including before the first read.
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      if attributes[.protectionKey] as? FileProtectionType != .completeUntilFirstUserAuthentication {
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: url.path)
      }
      return bytes
    } catch { return nil }
  }

  func enable(switchingSource: Bool) {
    guard provisionedKey() != nil else {
      status = "請用傳輸線連接 Mac，在 Mac 的「iPhone 小工具」啟用附近同步後再試一次。"
      return
    }
    if !PhoneStore.usesUSB {
      guard switchingSource else { return }
      do { try PhoneStore.selectUSB(true) }
      catch { status = "無法切換到已配對的 Mac，請稍後再試。"; return }
    }
    UserDefaults.standard.set(true, forKey: "nearbySceneEnabled")
    enabled = true
    resume()
  }

  func resume() {
    guard enabled else { return }
    guard let current = PhoneStore.nearbySelection else { disable(); return }
    guard let bytes = provisionedKey() else {
      if let size = try? provisionURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == 0 {
        disable()
        status = "Mac 已解除附近同步。"
        return
      }
      stop()
      trace(.keyUnavailable)
      status = "等候 Mac 配對資料；若剛開機，請先解鎖 iPhone。"
      return
    }
    if selection != current || secret != bytes {
      if secret != nil { UserDefaults.standard.removeObject(forKey: peripheralPreference) }
      stop()
      secret = bytes
      selection = current
    }
    if manager == nil {
      trace(.managerCreated)
      status = "等候藍牙權限"
      manager = CBCentralManager(delegate: self, queue: .main, options: [
        CBCentralManagerOptionRestoreIdentifierKey: (Bundle.main.bundleIdentifier ?? "StudyBuddy") + ".nearby-scenes.v2",
        CBCentralManagerOptionShowPowerAlertKey: false
      ])
    } else if let manager, manager.state == .poweredOn, peer == nil { findPeer(manager) }
  }

  func disable() {
    UserDefaults.standard.set(false, forKey: "nearbySceneEnabled")
    UserDefaults.standard.removeObject(forKey: peripheralPreference)
    UserDefaults.standard.removeObject(forKey: legacyPeripheralPreference)
    traceEvents.removeAll()
    try? FileManager.default.removeItem(at: traceURL)
    enabled = false
    receivedAt = nil
    stop()
    try? PhoneStore.clearNearby()
    WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
    try? FileManager.default.removeItem(at: URL.libraryDirectory.appendingPathComponent("StudyBuddy.nearby-receipt.json"))
    status = ""
  }

  private func stop() {
    retry?.cancel()
    deadline?.cancel()
    if let manager {
      manager.delegate = nil
      if manager.isScanning { manager.stopScan() }
      if let peer { peer.delegate = nil; manager.cancelPeripheralConnection(peer) }
      if let pendingKnown { manager.cancelPeripheralConnection(pendingKnown) }
    }
    manager = nil
    pendingKnown = nil
    peer = nil
    secret = nil
    selection = nil
    rejected.removeAll()
    candidates.removeAll()
    staleRestoredScan = false
    assembler = .init()
    handshake = .idle
    resettingSubscription = false
  }

  private var remembered: UUID? {
    UserDefaults.standard.string(forKey: peripheralPreference).flatMap(UUID.init(uuidString:))
  }

  private func findPeer(_ central: CBCentralManager) {
    guard manager === central, enabled, central.state == .poweredOn, peer == nil else { return }
    retry?.cancel()
    rejected = rejected.filter { $0.value > Date() }
    // iOS can keep a pending connect alive while the app is suspended. Scanning in
    // parallel also finds a Mac whose peripheral identifier changed since pairing.
    func eligible(_ item: CBPeripheral) -> Bool {
      item.identifier != pendingKnown?.identifier && rejected[item.identifier] == nil
    }
    let system = central.retrieveConnectedPeripherals(withServices: [service]).filter(eligible)
    if let candidate = system.first(where: { $0.identifier == remembered }) ?? system.first {
      trace(.systemV2)
      attach(candidate, central: central)
      return
    }
    let previousID = UserDefaults.standard.string(forKey: legacyPeripheralPreference).flatMap(UUID.init(uuidString:))
    let stable = central.retrieveConnectedPeripherals(withServices: [legacyService]).filter(eligible)
    if let candidate = stable.first(where: { $0.identifier == remembered || $0.identifier == previousID }) ?? stable.first {
      trace(.systemLegacy)
      attach(candidate, central: central)
      return
    }
    if pendingKnown == nil, let id = remembered, rejected[id] == nil,
       let known = central.retrievePeripherals(withIdentifiers: [id]).first, known.state != .disconnecting {
      pendingKnown = known
      pendingStart = 0
      trace(.pendingKnown, peripheral: known)
      central.connect(known)
    }
    status = "正在尋找已配對的 Mac"
    if !central.isScanning { trace(.scanning); central.scanForPeripherals(withServices: [service, legacyService]) }
    // After a rejected device cools down, restart the filtered scan to allow it to advertise again.
    if let until = rejected.values.min() {
      retry = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow))) } catch { return }
        guard let self, self.peer == nil, self.manager === central else { return }
        if central.isScanning { central.stopScan() }
        self.findPeer(central)
      }
    }
  }

  private func attach(_ peripheral: CBPeripheral, central: CBCentralManager, locallyConnected: Bool = false) {
    guard peer == nil || peer === peripheral else { return }
    if central.isScanning { central.stopScan() }
    let alreadyRequested = pendingKnown?.identifier == peripheral.identifier
    let remainingDelay = alreadyRequested ? max(0, pendingStart - ProcessInfo.processInfo.systemUptime) : 0
    if let pendingKnown, !alreadyRequested { central.cancelPeripheralConnection(pendingKnown) }
    pendingKnown = nil
    pendingStart = 0
    retry?.cancel()
    peer = peripheral
    peripheral.delegate = self
    assembler = .init()
    handshake = .idle
    resettingSubscription = false
    status = "正在連接 Mac"
    if locallyConnected { discover(peripheral) }
    else {
      trace(.connecting)
      // System-wide connection state also includes other apps; only didConnect or
      // restoration proves that this manager owns a local connection.
      if !alreadyRequested || peripheral.state != .connecting {
        let options = remainingDelay > 0 ? [CBConnectPeripheralOptionStartDelayKey: NSNumber(value: remainingDelay)] : nil
        central.connect(peripheral, options: options)
      }
      armDeadline(peripheral, after: remainingDelay)
    }
  }

  private func armDeadline(_ peripheral: CBPeripheral, after delay: TimeInterval = 0) {
    deadline?.cancel()
    deadline = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay + PhoneRules.shared.nearbyHandshakeSeconds)) } catch { return }
      guard let self, self.peer === peripheral else { return }
      self.trace(.handshakeTimeout, peripheral: peripheral)
      if peripheral.state == .disconnected, let central = self.manager {
        // No active local connection remains to cancel and await a disconnect callback for.
        self.disconnected(peripheral, central: central)
      } else { self.reject(peripheral) }
    }
  }

  private func discover(_ peripheral: CBPeripheral) {
    trace(.discovering)
    armDeadline(peripheral)
    candidates.removeAll()
    peripheral.discoverServices([service, legacyService])
  }

  private func coolDown(_ peripheral: CBPeripheral, seconds: TimeInterval = PhoneRules.shared.nearbyRetrySeconds) {
    let until = Date().addingTimeInterval(seconds)
    rejected[peripheral.identifier] = max(until, rejected[peripheral.identifier] ?? .distantPast)
  }

  private func reject(_ peripheral: CBPeripheral) {
    guard peer === peripheral, let manager else { return }
    coolDown(peripheral)
    status = "等候已配對的 Mac 重新連線"
    manager.cancelPeripheralConnection(peripheral)
  }

  static func reconnectDelay(for id: UUID, remembered: UUID?, rejectedUntil: Date?, at now: Date) -> TimeInterval? {
    guard id == remembered else { return nil }
    return max(PhoneRules.shared.nearbyRetrySeconds, rejectedUntil?.timeIntervalSince(now) ?? 0)
  }

  static func canReplaceDisconnected(knownID: UUID?, knownState: CBPeripheralState?, reportedID: UUID,
                                     reportedState: CBPeripheralState) -> Bool {
    knownID == reportedID && knownState == .disconnected && reportedState == .disconnected
  }

  private func stoppedHandle(_ tracked: CBPeripheral?, matches reported: CBPeripheral) -> Bool {
    Self.canReplaceDisconnected(knownID: tracked?.identifier, knownState: tracked?.state,
                                reportedID: reported.identifier, reportedState: reported.state)
  }

  private func disconnected(_ peripheral: CBPeripheral, central: CBCentralManager) {
    guard manager === central, enabled else { return }
    if pendingKnown === peripheral || stoppedHandle(pendingKnown, matches: peripheral) {
      pendingKnown = nil
    } else {
      guard peer === peripheral || stoppedHandle(peer, matches: peripheral) else { return }
      if !authenticated && peripheral.identifier != remembered { coolDown(peripheral) }
      deadline?.cancel()
      peer = nil
      assembler = .init()
      handshake = .idle
      resettingSubscription = false
    }
    guard provisionedKey() == secret, PhoneStore.nearbySelection == selection else { resume(); return }
    if central.state == .poweredOn,
       let delay = Self.reconnectDelay(for: peripheral.identifier, remembered: remembered,
                                       rejectedUntil: rejected[peripheral.identifier], at: Date()) {
      // CoreBluetooth owns the delay and the pending connection even if iOS suspends the app.
      // An explicit proof rejection keeps its longer cooldown. Each reconnection authenticates anew.
      pendingKnown = peripheral
      pendingStart = ProcessInfo.processInfo.systemUptime + delay
      trace(.pendingKnown, peripheral: peripheral)
      central.connect(peripheral, options: [CBConnectPeripheralOptionStartDelayKey: NSNumber(value: delay)])
    }
    findPeer(central)
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    guard manager === central else { return }
    if central.state == .poweredOn {
      trace(.poweredOn)
      if staleRestoredScan && central.isScanning { central.stopScan() }
      staleRestoredScan = false
      if let peer { attach(peer, central: central, locallyConnected: peer.state == .connected) } else { findPeer(central) }
    } else {
      trace(.radioUnavailable)
      deadline?.cancel(); retry?.cancel()
      peer = nil
      pendingKnown = nil
      candidates.removeAll()
      handshake = .idle
      assembler = .init()
      status = central.state == .unauthorized ? "請在 iPhone「設定 → 隱私權與安全性 → 藍牙」允許 StudyBuddy。" : "等候 iPhone 藍牙開啟"
    }
  }

  func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
    guard manager === central else { return }
    trace(.restoring)
    if let services = dict[CBCentralManagerRestoredStateScanServicesKey] as? [CBUUID] {
      staleRestoredScan = !services.contains(service) || !services.contains(legacyService)
    }
    guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else { return }
    let candidate = restored.first { $0.identifier == remembered } ?? restored.first
    for item in restored where item !== candidate { central.cancelPeripheralConnection(item) }
    if let candidate {
      if candidate.state == .connecting && candidate.identifier == remembered { pendingKnown = candidate; pendingStart = 0 }
      else { peer = candidate }
      candidate.delegate = self
    }
  }

  func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                      advertisementData: [String: Any], rssi RSSI: NSNumber) {
    guard manager === central, peer == nil, rejected[peripheral.identifier, default: .distantPast] <= Date() else { return }
    if pendingKnown?.identifier == peripheral.identifier {
      guard stoppedHandle(pendingKnown, matches: peripheral) else {
        trace(.advertisedPending, peripheral: peripheral)
        return
      }
      trace(.advertisedDisconnected, peripheral: peripheral)
      attach(peripheral, central: central)
      return
    }
    trace(.advertisement)
    attach(peripheral, central: central)
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    guard manager === central else { return }
    trace(.connected)
    if peer?.identifier == peripheral.identifier { peer = peripheral; peer?.delegate = self; discover(peripheral) }
    else if peer == nil && pendingKnown?.identifier == peripheral.identifier { attach(peripheral, central: central, locallyConnected: true) }
    else { central.cancelPeripheralConnection(peripheral) }
  }
  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    trace(.connectionFailed, peripheral: peripheral, error: error)
    disconnected(peripheral, central: central)
  }
  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    trace(.disconnected, peripheral: peripheral, error: error)
    disconnected(peripheral, central: central)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard peer === peripheral else { return }
    guard error == nil else { trace(.attError, peripheral: peripheral, error: error); reject(peripheral); return }
    candidates = [service, legacyService].compactMap { uuid in peripheral.services?.first { $0.uuid == uuid } }
    if !candidates.isEmpty { trace(.servicesFound) }
    probeNextService(peripheral)
  }

  private func probeNextService(_ peripheral: CBPeripheral) {
    guard !candidates.isEmpty else {
      trace(.missingService)
      if remembered == peripheral.identifier { UserDefaults.standard.removeObject(forKey: peripheralPreference) }
      reject(peripheral)
      return
    }
    let service = candidates.removeFirst()
    peripheral.discoverCharacteristics([challenge, proof, stream], for: service)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    guard peer === peripheral else { return }
    guard error == nil, let chars = service.characteristics, let notify = chars.first(where: { $0.uuid == stream }),
          chars.contains(where: { $0.uuid == challenge }), let writer = chars.first(where: { $0.uuid == proof })
    else {
      if error != nil { trace(.attError, peripheral: peripheral, error: error) }
      probeNextService(peripheral)
      return
    }
    candidates.removeAll()
    trace(.characteristicsFound)
    if notify.isNotifying {
      resettingSubscription = true
      peripheral.setNotifyValue(false, for: notify)
    } else { beginHandshake(peripheral, writing: writer) }
  }

  private func beginHandshake(_ peripheral: CBPeripheral, writing writer: CBCharacteristic) {
    trace(.helloSent)
    let hello = NearbySceneWire.phoneHello()
    handshake = .sentHello(hello)
    peripheral.writeValue(hello, for: writer, type: .withResponse)
  }

  func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
    guard peer === peripheral, characteristic.uuid == proof else { return }
    guard error == nil, let chars = characteristic.service?.characteristics else { trace(.attError, peripheral: peripheral, error: error); reject(peripheral); return }
    switch handshake {
    case let .sentHello(hello):
      guard let nonce = chars.first(where: { $0.uuid == challenge }) else { reject(peripheral); return }
      trace(.challengeRequested)
      handshake = .readingChallenge(hello)
      peripheral.readValue(for: nonce)
    case let .sentProof(session):
      guard let notify = chars.first(where: { $0.uuid == stream }) else { reject(peripheral); return }
      trace(.proofAccepted)
      handshake = .ready(session)
      peripheral.setNotifyValue(true, for: notify)
    default: reject(peripheral)
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
    guard peer === peripheral, characteristic.uuid == stream else { return }
    guard error == nil else { reject(peripheral); return }
    if resettingSubscription, !characteristic.isNotifying,
       let writer = characteristic.service?.characteristics?.first(where: { $0.uuid == proof }) {
      resettingSubscription = false
      beginHandshake(peripheral, writing: writer)
    } else if characteristic.isNotifying && authenticated {
      trace(.subscribed)
      deadline?.cancel()
      status = "已連接，等候吉娃娃的近況"
    } else { reject(peripheral) }
  }

  func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
    guard peer === peripheral, invalidatedServices.contains(where: { $0.uuid == service || $0.uuid == legacyService }) else { return }
    assembler = .init()
    handshake = .idle
    discover(peripheral)
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    guard peer === peripheral else { return }
    guard let secret, let selection, PhoneStore.nearbySelection == selection else { resume(); return }
    guard error == nil, let bytes = characteristic.value else { trace(.attError, peripheral: peripheral, error: error); reject(peripheral); return }
    do {
      if characteristic.uuid == challenge {
        guard case let .readingChallenge(hello) = handshake,
              let writer = characteristic.service?.characteristics?.first(where: { $0.uuid == proof }) else {
          reject(peripheral); return
        }
        guard let answer = try? NearbySceneWire.phoneAnswer(hello: hello, challenge: bytes, key: secret) else {
          // A nearby Mac may be reprovisioned later. Recheck after a bounded backoff.
          trace(.rejectedProof)
          coolDown(peripheral, seconds: PhoneRules.shared.nearbyUnverifiedRetrySeconds)
          reject(peripheral)
          return
        }
        trace(.macAuthenticated)
        handshake = .sentProof(answer.session)
        peripheral.writeValue(answer.proof, for: writer, type: .withResponse)
      } else if characteristic.uuid == stream, case let .ready(session) = handshake,
                let snapshot = try assembler.receive(bytes, session: session) {
        trace(.snapshotReceived)
        let arrival = Date()
        guard provisionedKey() == secret else { resume(); return }
        let changed = try PhoneStore.receiveNearby(snapshot, selection: selection, at: arrival)
        if changed { recordDelivery(snapshot, receivedAt: arrival) }
        if PhoneStore.snapshot == snapshot {
          if remembered != peripheral.identifier {
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: peripheralPreference)
            UserDefaults.standard.removeObject(forKey: legacyPeripheralPreference)
          }
          receivedAt = snapshot.updatedAt
          status = changed ? "已收到近況並通知小工具" : "已連接附近的 Mac"
        }
      }
    } catch { trace(.invalidPacket); reject(peripheral) }
  }

  private func recordDelivery(_ snapshot: CompanionSnapshot, receivedAt: Date) {
    struct Delivery: Encodable {
      let updatedAt, receivedAt, reloadRequestedAt: Date
      let action, hobby: String?
      let applicationState: String
    }
    let now = Date()
    let frame = snapshot.values.scene?.frame(at: now)
    let state: String
    switch UIApplication.shared.applicationState {
    case .active: state = "active"
    case .inactive: state = "inactive"
    case .background: state = "background"
    @unknown default: state = "unknown"
    }
    let receipt = Delivery(updatedAt: snapshot.updatedAt, receivedAt: receivedAt, reloadRequestedAt: now,
                           action: frame?.action.rawValue, hobby: frame?.hobby?.rawValue, applicationState: state)
    var file = URL.libraryDirectory.appendingPathComponent("StudyBuddy.nearby-receipt.json")
    do {
      try JSONEncoder().encode(receipt).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      var attributes = URLResourceValues()
      attributes.isExcludedFromBackup = true
      try file.setResourceValues(attributes)
    } catch { try? FileManager.default.removeItem(at: file) }
  }
}
