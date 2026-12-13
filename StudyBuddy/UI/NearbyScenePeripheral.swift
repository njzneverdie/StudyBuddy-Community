import CoreBluetooth
import Darwin
import Foundation

/// Device-scoped consent is private to the Mac. Only the 32 secret bytes are provisioned to the phone.
enum NearbyScenePairing {
  private struct Pair: Codable { let device: String; let key: Data? }
  static let filename = "StudyBuddy.nearby-pair.json"

  private static func secureDirectory(_ share: USBSceneShare) -> Bool {
    var st = stat()
    return lstat(share.folder.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
      && st.st_uid == getuid() && st.st_mode & 0o777 == 0o700
  }

  private static func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
          st.st_uid == getuid(), st.st_mode & 0o777 == 0o600, st.st_size <= 4096,
          let data = try? file.read(upToCount: 4097), data.count <= 4096 else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  private static func authorizedUSB(_ share: USBSceneShare) -> Bool {
    guard secureDirectory(share), let device = share.device,
          let consent = read(USBSceneShare.Consent.self, at: share.authorization) else { return false }
    return consent.enabled && consent.device == device
  }

  static func key(for share: USBSceneShare) -> Data? {
    guard authorizedUSB(share),
          let pair = read(Pair.self, at: share.folder.appendingPathComponent(filename)),
          pair.device == share.device, let key = pair.key, key.count == 32 else { return nil }
    return key
  }

  static func setEnabled(_ enabled: Bool, for share: USBSceneShare) throws {
    guard let device = share.device, secureDirectory(share), !enabled || authorizedUSB(share) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    if enabled && key(for: share) != nil { return }
    let data = try JSONEncoder().encode(Pair(device: device, key: enabled ? NearbySceneWire.randomKey() : nil))
    var template = Array(share.folder.appendingPathComponent(".nearby.XXXXXX").path.utf8CString)
    let fd = mkstemp(&template)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let temporary = String(cString: template)
    defer { unlink(temporary) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try file.write(contentsOf: data)
    try file.close()
    guard rename(temporary, share.folder.appendingPathComponent(filename).path) == 0 else { throw CocoaError(.fileWriteUnknown) }
  }
}

/// Main-thread peripheral. Only a central that proved possession of the wired pairing key gets notifications.
final class NearbyScenePeripheral: NSObject, CBPeripheralManagerDelegate {
  private let serviceID = CBUUID(string: NearbySceneWire.serviceUUID)
  private let challengeID = CBUUID(string: NearbySceneWire.challengeUUID)
  private let proofID = CBUUID(string: NearbySceneWire.proofUUID)
  private let snapshotID = CBUUID(string: NearbySceneWire.snapshotUUID)
  private var manager: CBPeripheralManager?
  private var characteristic: CBMutableCharacteristic?
  private var key: Data?
  private var latest: CompanionSnapshot?
  private var session: NearbySceneWire.Session?
  private var challenge: [UUID: (hello: Data, bytes: Data, issued: TimeInterval)] = [:]
  private var registeredService: CBMutableService?
  private var authorized: UUID?
  private var subscribeUntil: TimeInterval?
  private var subscriber: CBCentral?
  private var transfer: NearbySceneWire.Transfer?
  private var status: String?
  var onStatus: ((String) -> Void)?

  private func report(_ value: String) {
    guard status != value else { return }
    status = value
    onStatus?(value)
  }

  func update(_ snapshot: CompanionSnapshot, key newKey: Data) {
    guard newKey.count == 32, let valid = try? snapshot.checked() else { return }
    if key != newKey {
      resetManager()
      key = newKey
      report("等待藍牙授權或啟動")
      manager = CBPeripheralManager(delegate: self, queue: .main)
    }
    if let latest {
      guard valid.isNewer(than: latest) else { return }
      if valid.values == latest.values {
        self.latest = valid
        return
      }
    }
    latest = valid
    sendLatest()
  }

  func stop() {
    resetManager()
    report("附近同步已關閉")
  }

  private func resetManager() {
    if let manager, manager.state == .poweredOn {
      manager.stopAdvertising()
      manager.removeAllServices()
    }
    manager?.delegate = nil
    manager = nil
    key = nil
    latest = nil
    resetLink()
  }

  private func resetLink() {
    challenge.removeAll()
    session = nil
    registeredService = nil
    characteristic = nil
    authorized = nil
    subscribeUntil = nil
    subscriber = nil
    transfer = nil
  }

  func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
    guard peripheral === manager else { return }
    guard peripheral.state == .poweredOn else {
      resetLink()
      switch peripheral.state {
      case .unauthorized: report("請在系統設定允許 StudyBuddy 使用藍牙")
      case .poweredOff: report("Mac 藍牙已關閉")
      case .unsupported: report("這台 Mac 不支援附近同步")
      default: report("等待 Mac 藍牙就緒")
      }
      return
    }
    guard registeredService == nil else { return }
    peripheral.stopAdvertising()
    peripheral.removeAllServices()
    let challenge = CBMutableCharacteristic(type: challengeID, properties: .read, value: nil, permissions: .readable)
    let proof = CBMutableCharacteristic(type: proofID, properties: .write, value: nil, permissions: .writeable)
    let notify = CBMutableCharacteristic(type: snapshotID, properties: .notify, value: nil, permissions: [])
    characteristic = notify
    let service = CBMutableService(type: serviceID, primary: true)
    service.characteristics = [challenge, proof, notify]
    registeredService = service
    peripheral.add(service)
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
    guard peripheral === manager, service === registeredService else { return }
    guard error == nil else { registeredService = nil; report("無法建立附近同步服務"); return }
    peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceID]])
  }

  func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
    guard peripheral === manager else { return }
    report(error == nil ? "等待已配對的 iPhone 靠近" : "無法廣播附近同步服務")
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
    guard peripheral === manager, key != nil, request.characteristic.uuid == challengeID else {
      peripheral.respond(to: request, withResult: .readNotPermitted); return
    }
    guard let pending = challenge[request.central.identifier], ProcessInfo.processInfo.systemUptime - pending.issued < 30 else {
      peripheral.respond(to: request, withResult: .insufficientAuthorization); return
    }
    let bytes = pending.bytes
    guard request.offset >= 0, request.offset <= bytes.count else {
      peripheral.respond(to: request, withResult: .invalidOffset); return
    }
    request.value = Data(bytes.dropFirst(request.offset))
    peripheral.respond(to: request, withResult: .success)
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
    guard let first = requests.first else { return }
    let id = first.central.identifier
    var message = Data()
    guard peripheral === manager, let key, requests.count <= NearbySceneWire.handshakeWriteBytes else {
      peripheral.respond(to: first, withResult: .insufficientAuthorization); return
    }
    for request in requests {
      guard request.central.identifier == id, request.characteristic.uuid == proofID,
            request.offset == message.count, let part = request.value, !part.isEmpty, part.count <= NearbySceneWire.handshakeWriteBytes - message.count else {
        peripheral.respond(to: first, withResult: .invalidAttributeValueLength); return
      }
      message.append(part)
    }
    let now = ProcessInfo.processInfo.systemUptime
    challenge = challenge.filter { now - $0.value.issued < 30 }
    if NearbySceneWire.isHello(message) {
      guard challenge[id] != nil || challenge.count < 32 else {
        peripheral.respond(to: first, withResult: .insufficientResources); return
      }
      guard let bytes = try? NearbySceneWire.macChallenge(hello: message, key: key) else {
        peripheral.respond(to: first, withResult: .insufficientAuthorization); return
      }
      if authorized == id {
        authorized = nil
        subscribeUntil = nil
        subscriber = nil
        session = nil
        transfer = nil
      }
      challenge[id] = (message, bytes, now)
      peripheral.respond(to: first, withResult: .success)
      return
    }
    guard let pending = challenge.removeValue(forKey: id),
          let agreed = try? NearbySceneWire.macSession(hello: pending.hello, challenge: pending.bytes, proof: message, key: key) else {
      peripheral.respond(to: first, withResult: .insufficientAuthorization); return
    }
    subscriber = nil
    transfer = nil
    session = agreed
    authorized = id
    subscribeUntil = now + 30
    peripheral.respond(to: first, withResult: .success)
    report("已驗證附近的 iPhone")
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo ch: CBCharacteristic) {
    guard peripheral === manager, ch.uuid == snapshotID, authorized == central.identifier,
          let deadline = subscribeUntil, ProcessInfo.processInfo.systemUptime < deadline else { return }
    subscribeUntil = nil
    subscriber = central
    sendLatest()
  }

  func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom ch: CBCharacteristic) {
    guard peripheral === manager, ch.uuid == snapshotID, central.identifier == authorized else { return }
    challenge.removeValue(forKey: central.identifier)
    authorized = nil
    subscribeUntil = nil
    session = nil
    subscriber = nil
    transfer = nil
    report("等待已配對的 iPhone 重新連線")
  }

  private func sendLatest() {
    guard subscriber != nil, let latest, let session,
          let sealed = try? NearbySceneWire.seal(latest, session: session) else { return }
    transfer = NearbySceneWire.Transfer(sealed)
    drain()
  }

  func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
    if peripheral === manager { drain() }
  }

  private func drain() {
    guard let manager, let ch = characteristic, let central = subscriber, authorized == central.identifier else { return }
    while let packet = transfer?.next(mtu: central.maximumUpdateValueLength) {
      guard manager.updateValue(packet, for: ch, onSubscribedCentrals: [central]) else { return }
      transfer?.didSend(packet)
    }
    if transfer != nil {
      transfer = nil
      report("已傳送至附近的 iPhone")
    }
  }
}
