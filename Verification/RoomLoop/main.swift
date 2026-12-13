import AppKit
let host = StudyRoom(), guest = StudyRoom()
var gotHeart = false, gotFocus = false, sent = false
var guestStudying = true
host.focus = { true }
guest.focus = { guestStudying }
host.onHeart = { gotHeart = true }
guest.onVisitor = { if $0 == true { gotFocus = true } }
host.host()
guest.entry = host.invite!.url.absoluteString
guest.join()
let end = Date().addingTimeInterval(24)
while Date() < end && !(gotHeart && gotFocus && host.togetherSeconds >= 1 && guest.togetherSeconds >= 1) {
  RunLoop.main.run(until: Date().addingTimeInterval(0.08))
  host.updateFocus()
  guest.updateFocus()
  if guest.connected && !sent { guest.sendHeart(); sent = true }
}
let shared = host.togetherSeconds >= 1 && guest.togetherSeconds >= 1
guestStudying = false
guest.updateFocus()
let pauseDeadline = Date().addingTimeInterval(2)
while host.bothStudying && Date() < pauseDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.04)) }
let paused = !host.bothStudying && !guest.bothStudying
print("Both clocks recorded overlap:", shared, "both paused:", paused)
let ok = host.connected && guest.connected && gotHeart && gotFocus && shared && paused
print("Host: " + host.message + " Guest: " + guest.message)
print("Connected:", host.connected, guest.connected, "heart:",gotHeart,"focus:",gotFocus)
guest.leave()
let deadline = Date().addingTimeInterval(2)
while host.connected && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.04)) }
let observedDeparture = !host.connected
print("Host observed guest departure:", observedDeparture)
let recordedPreviousVisit = (host.lastTogether ?? 0) >= 1 && (guest.lastTogether ?? 0) >= 1
let originalInvite = host.invite
guest.entry = originalInvite!.url.absoluteString
guest.join()
let rejoinDeadline = Date().addingTimeInterval(24)
while !(host.connected && guest.connected) && Date() < rejoinDeadline {
  RunLoop.main.run(until: Date().addingTimeInterval(0.08))
}
let rejoined = host.connected && guest.connected && host.invite == originalInvite
let freshTimer = host.togetherSeconds == 0 && guest.togetherSeconds == 0
host.leave()
let guestDeadline = Date().addingTimeInterval(3)
while guest.connected && Date() < guestDeadline {
  RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
let guestSawClosure = !guest.connected
host.host()
let newTicket = host.invite != originalInvite
host.leave()
guest.leave()
print("Guest rejoined existing room:", rejoined, "fresh timer:", freshTimer, "host closure:", guestSawClosure, "new room link:", newTicket)
exit(ok && observedDeparture && recordedPreviousVisit && rejoined && freshTimer && guestSawClosure && newTicket ? 0 : 1)
