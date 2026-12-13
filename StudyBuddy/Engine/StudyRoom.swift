import AppKit
import MultipeerConnectivity

struct RoomInvite: Equatable {
  let id: UUID
  let ticket: UUID
  init() { id = UUID(); ticket = UUID() }
  init?(url: URL) {
    guard url.scheme?.lowercased() == "studybuddy", url.host == "room",
      let id = UUID(uuidString: String(url.path.dropFirst())), let fragment = url.fragment,
      let ticket = UUID(uuidString: fragment) else { return nil }
    self.id = id
    self.ticket = ticket
  }
  var url: URL { URL(string: "studybuddy://room/" + id.uuidString + "#" + ticket.uuidString)! }
}

struct JointFocus {
  private var start: TimeInterval?
  private var saved: TimeInterval = 0
  var active: Bool { start != nil }
  func elapsed(at now: TimeInterval) -> TimeInterval { saved + (start.map { max(0, now - $0) } ?? 0) }
  mutating func update(both: Bool, now: TimeInterval) {
    if both, start == nil { start = now }
    if !both, start != nil { saved = elapsed(at: now); start = nil }
  }
}

enum RoomSignal: UInt8 { case studying = 2, resting, heart }

// Only an explicitly opened two-person room advertises. The invitation secret is never advertised.
final class StudyRoom: NSObject, ObservableObject, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
  private static let service = "sb-readroom"
  @Published private(set) var invite: RoomInvite?
  @Published private(set) var hosting = false
  @Published private(set) var connected = false
  @Published private(set) var message = ""
  @Published var entry = ""
  @Published private(set) var togetherSeconds = 0
  @Published private(set) var bothStudying = false
  @Published private(set) var lastTogether: Int?
  private var peerStudying = false
  private var joint = JointFocus()
  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
  private let identity = MCPeerID(displayName: "Buddy-" + UUID().uuidString.prefix(8))
  private var session: MCSession?
  private var advertiser: MCNearbyServiceAdvertiser?
  private var browser: MCNearbyServiceBrowser?
  private var partner: MCPeerID?
  private var timeout: DispatchWorkItem?
  private var previousFocus: Bool?
  var focus: () -> Bool = { false }
  var onVisitor: ((Bool?) -> Void)?
  var onHeart: (() -> Void)?

  private func setup(_ room: RoomInvite) {
    leave()
    invite = room
    session = MCSession(peer: identity, securityIdentity: nil, encryptionPreference: .required)
    session?.delegate = self
  }
  func host() {
    let room = RoomInvite()
    setup(room)
    hosting = true
    let ad = MCNearbyServiceAdvertiser(peer: identity, discoveryInfo: ["room":room.id.uuidString], serviceType: Self.service)
    advertiser = ad
    ad.delegate = self
    ad.startAdvertisingPeer()
    message = "房間已開啟。把邀請連結給同一個 Wi-Fi 的朋友。"
  }
  func join() {
    guard let url = URL(string: entry.trimmingCharacters(in: .whitespacesAndNewlines)),
      let room = RoomInvite(url: url) else { message = "請貼上完整的 StudyBuddy 邀請連結。"; return }
    setup(room)
    let search = MCNearbyServiceBrowser(peer: identity, serviceType: Self.service)
    browser = search
    search.delegate = self
    search.startBrowsingForPeers()
    message = "正在尋找邀請中的房間…"
    let task = DispatchWorkItem { [weak self] in
      guard let self, invite == room, !connected else { return }
      leave()
      message = "找不到可加入的房間。請確認同一個 Wi-Fi、區域網路權限，以及房主仍在等候。"
    }
    timeout = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: task)
  }
  func leave() {
    timeout?.cancel()
    timeout = nil
    advertiser?.stopAdvertisingPeer()
    browser?.stopBrowsingForPeers()
    session?.delegate = nil
    session?.disconnect()
    closeVisit()
    session = nil
    advertiser = nil
    browser = nil
    connected = false
    hosting = false
    invite = nil
    partner = nil
    previousFocus = nil
    message = ""
    onVisitor?(nil)
  }
  @discardableResult private func send(_ signal: RoomSignal) -> Bool {
    guard let session, let peer = partner, connected else { return false }
    do { try session.send(Data([signal.rawValue]), toPeers: [peer], with: .reliable); return true }
    catch { message = "傳送失敗，請確認對方仍在線。"; return false }
  }
  func sendHeart() { if send(.heart) { message = "已送出愛心。" } }
  private func closeVisit() {
    if connected { lastTogether = Int(joint.elapsed(at: uptime)) }
    joint = JointFocus()
    peerStudying = false
    if bothStudying { bothStudying = false }
    if togetherSeconds != 0 { togetherSeconds = 0 }
  }
  private func updateTogether(localStudying: Bool) {
    joint.update(both: connected && localStudying && peerStudying, now: uptime)
    if bothStudying != joint.active { bothStudying = joint.active }
    let seconds = Int(joint.elapsed(at: uptime))
    if togetherSeconds != seconds { togetherSeconds = seconds }
  }
  func updateFocus() {
    guard connected else { return }
    let studying = focus()
    updateTogether(localStudying: studying)
    if previousFocus != studying && send(studying ? .studying : .resting) { previousFocus = studying }
  }

  func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                  withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
    DispatchQueue.main.async {
      guard self.advertiser === advertiser, self.partner == nil, let room = self.invite,
        context == Data(room.ticket.uuidString.utf8) else { invitationHandler(false, nil); return }
      self.partner = peerID
      invitationHandler(true, self.session)
    }
  }
  func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
    DispatchQueue.main.async { guard self.advertiser === advertiser else { return }; self.leave(); self.message = error.localizedDescription }
  }
  func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
    DispatchQueue.main.async {
      guard self.browser === browser, self.partner == nil, let room = self.invite,
        info?["room"] == room.id.uuidString, let session = self.session else { return }
      self.partner = peerID
      browser.invitePeer(peerID, to: session, withContext: Data(room.ticket.uuidString.utf8), timeout: 15)
    }
  }
  func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
  func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
    DispatchQueue.main.async { guard self.browser === browser else { return }; self.leave(); self.message = error.localizedDescription }
  }
  func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
    DispatchQueue.main.async {
      guard self.session === session, self.partner == peerID else { return }
      switch state {
      case .connected:
        self.connected = true
        self.timeout?.cancel()
        self.browser?.stopBrowsingForPeers()
        self.message = "朋友已入座。"
        self.onVisitor?(false)
        self.updateFocus()
      case .notConnected:
        if self.hosting {
          self.closeVisit()
          self.connected = false
          self.partner = nil
          self.previousFocus = nil
          self.onVisitor?(nil)
          self.message = "等候朋友加入。"
        } else { self.leave(); self.message = "連線已結束，可以用有效邀請重新加入。" }
      default: break
      }
    }
  }
  func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
    DispatchQueue.main.async {
      guard self.session === session, self.partner == peerID, data.count == 1,
        let raw = data.first, let signal = RoomSignal(rawValue:raw) else { return }
      switch signal {
      case .studying, .resting:
        self.peerStudying = signal == .studying
        self.onVisitor?(self.peerStudying)
        self.updateTogether(localStudying: self.focus())
      case .heart: self.onHeart?(); self.message = "朋友送來一顆愛心。"
      }
    }
  }
  func session(_ session: MCSession, didReceive stream: InputStream, withName name: String, fromPeer peerID: MCPeerID) { stream.close() }
  func session(_ session: MCSession, didStartReceivingResourceWithName name: String, fromPeer peerID: MCPeerID, with progress: Progress) { progress.cancel() }
  func session(_ session: MCSession, didFinishReceivingResourceWithName name: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
