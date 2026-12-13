import Foundation

@main struct NearbyReleaseEvent {
  @MainActor static func main() async throws {
    if CommandLine.arguments.last == "widget" {
      defer { UserDefaults.standard.removePersistentDomain(forName: PhoneRules.shared.group) }
      let snapshot = await PhoneStore.latestSnapshot()
      for wide in [false, true] {
        let entry = PocketProvider().entries(at: Date(), snapshot: snapshot, wide: wide).first
        precondition(entry?.scene.frame?.hobby == .baking && entry?.scene.frame?.hobbyItem == "🥐")
      }
      print("PASS separate widget process read the baking event in both timeline sizes")
      return
    }

    let now = Date()
    UserDefaults.standard.set(true, forKey: "nearbySceneEnabled")
    try PhoneStore.selectUSB(true)
    guard let selection = PhoneStore.nearbySelection else { preconditionFailure("Missing enabled test pairing") }
    var frame = CompanionSnapshot.Scene.Frame(startsAt: now, endsAt: now.addingTimeInterval(120), action: .hobby, sprite: "idle")
    frame.hobby = .baking
    frame.hobbyStartedAt = now
    frame.hobbyDuration = 120
    frame.hobbyItem = "🥐"
    var pet = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: now,
                               values: .init(stage: 2, sets: 1, harvest: 0, food: 40, mood: 70))
    pet.values.scene = .init(frames: [frame])
    let key = NearbySceneWire.randomKey()
    let hello = NearbySceneWire.phoneHello()
    let challenge = try NearbySceneWire.macChallenge(hello: hello, key: key)
    let phone = try NearbySceneWire.phoneAnswer(hello: hello, challenge: challenge, key: key)
    let mac = try NearbySceneWire.macSession(hello: hello, challenge: challenge, proof: phone.proof, key: key)

    func deliver() throws -> Int {
      var transfer = NearbySceneWire.Transfer(try NearbySceneWire.seal(pet, session: mac))
      var receiver = NearbySceneWire.Assembler()
      var requests = 0
      while let packet = transfer.next(mtu: 64) {
        if let scene = try receiver.receive(packet, session: phone.session),
           try PhoneStore.receiveNearby(scene, selection: selection, at: now) { requests += 1 }
        transfer.didSend(packet)
      }
      return requests
    }
    let first = try deliver()
    let duplicate = try deliver()
    precondition(first == 1 && duplicate == 0 && PhoneStore.snapshot == pet)
    PhoneStore.defaults.synchronize()
    print("PASS encrypted GATT packets reached the shared scene store and requested one WidgetKit reload")
  }
}
