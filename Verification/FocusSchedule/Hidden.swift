import AppKit

@MainActor
func checkHiddenPetSchedule(config: Config, directory: URL) throws {
  _ = NSApplication.shared
  let buddy = try Buddy(config, directory: directory)
  let app = AppDelegate()
  let center = NotificationCenter()
  app.b = buddy
  app.service = RemindersService(buddy)
  app.pet = PetPanel(buddy)
  app.monitor = ActivityMonitor(buddy, center: center)
  app.monitor?.timer?.invalidate()
  let clock = buddy.taskCompanion
  let start = Date()
  app.service.addLocal("Hidden study", start: start, minutes: 20, now: start)
  let task = app.service.localItems(in: .open)[0]
  app.service.addLocal("Visible reminder", start: start, now: start)
  let reminder = app.service.localItems(in: .open).first { $0.title == "Visible reminder" }!
  check(!app.pet.isVisible, "fixture has a hidden pet and no classroom")

  buddy.offline = true
  app.focusTick()
  check(clock.session == nil, "offline timer does not consume a scheduled start")
  center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
  app.focusTick()
  check(clock.session == nil, "sleeping timer leaves the schedule pending")
  center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
  buddy.finishSync()
  buddy.receiveActivity(.study)
  app.focusTick()
  check(clock.session?.taskID == task.key && clock.session?.goalSeconds == 1200 && clock.start != nil,
        "hidden pet starts the scheduled focus session on the normal timer")
  let firstStart = clock.start
  app.focusTick()
  check(clock.start == firstStart && buddy.state.taskStarts?[task.key]?.announced == true,
        "a second hidden tick keeps the original session")
  buddy.receiveActivity(.distraction)
  app.focusTick()
  check(clock.start == nil && clock.session?.taskID == task.key, "distraction pauses hidden focus accounting")
  clock.setPaused(true, now: buddy.uptime, activity: .distraction)
  buddy.receiveActivity(.study)
  app.focusTick()
  check(clock.paused && clock.start == nil, "a hidden tick respects a manual pause")
  check(!app.pet.isVisible && !app.tasks.isShown && !app.card.isShown,
        "scheduled study leaves the pet and its popovers hidden")
  check(buddy.state.taskStarts?[reminder.key]?.announced == false,
        "a reminder without a timer is not silently consumed while hidden")
  app.service.announceTaskStarts(at: start)
  check(buddy.state.taskStarts?[reminder.key]?.announced == true,
        "a reminder can still appear when shown during its scheduled minute")
}
