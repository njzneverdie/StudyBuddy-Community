import AppKit
import Combine
import SwiftUI

@main
enum StudyBuddyApp {
  @MainActor static func main() {
    let delegate = AppDelegate()
    let app = NSApplication.shared
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate, NSWindowDelegate {
  let dailyCloset = NSMenu()
  let gymCloset = NSMenu()
  let hobbyMenu = NSMenu()
  var pet: PetPanel!
  var b: Buddy!
  var item: NSStatusItem!
  let room = StudyRoom()
  var roomWindow: NSWindow?
  private let classroomHost = ClassroomHost(directory: Disk.dir.appendingPathComponent("ClassroomHost", isDirectory: true))
  private let classroomDisplay = ClassroomDisplay()
  private let classroomInternet = ClassroomInternet(journalDirectory: Disk.dir.appendingPathComponent("ClassroomCloseJournal", isDirectory: true))
  private var waitingForClassroomClose = false
  private lazy var classroomPanel = ClassroomPanel()
  private let classroomSpeaker = ClassroomSpeaker()
  private var classroomWindow: NSWindow?
  private var classroomSubscriptions = Set<AnyCancellable>()
  private var classroomActivity: NSObjectProtocol?
  private var classroomSeats: [ClassroomSeat] = []
  private var classroomOfflineLastSeen: Date?
  private var classroomHidden = false
  private var restorePetAfterClassroom = false
  var listWindow: NSWindow?
  let phoneLink = PhoneLink()
  var phoneWindow: NSWindow?
  var journalWindow: NSWindow?
  var settingsWindow: NSWindow?
  private let usageDashboard = UsageDashboard()
  private lazy var usagePanel = UsagePanel(dashboard: usageDashboard)
  private var usageSummary: AnyView { AnyView(PetUsageSummary(dashboard: usageDashboard)) }
  var noteWindow: NSWindow?
  var paintingWindow: NSWindow?
  lazy var tomorrowCard = TomorrowNotePanel()
  lazy var tasteOffer = TasteOfferPanel()
  let tasks = PetPopover()
  var service: RemindersService!
  let card = PetPopover()
  var monitor: ActivityMonitor?
  var clock: Timer?
  var focusClock: Timer?
  let menu = NSMenu()
  func applicationDidFinishLaunching(_ notification: Notification) {
    phoneLink.upgradePairedUSBReceiver()
    do {
      b = try Buddy(Disk.loadConfig())
      b.onSaved = { [weak self] in if let self { phoneLink.write(b) } }
      phoneLink.pollReaction(b)
      room.focus = { [weak self] in self?.monitor?.suspended == false && self?.b.activity == .study }
      room.onVisitor = { [weak self] in self?.b.visitorStudying = $0 }
      room.onHeart = { [weak self] in self?.b.patHead() }
      pet = PetPanel(b)
      phoneLink.showsScene = { [weak self] in self?.pet.isVisible == true && self?.b.displayPaused == false }
      pet.canPlay = { [weak self] in
        guard let self else { return false }
        let noteOpen = b.state.tomorrowNote.map { $0.delivered && $0.receiptClosed != true } ?? false
        return !tasks.isShown && (!NSApp.isActive || NSApp.keyWindow == nil) && !noteOpen
      }
      pet.onVisit = { [weak self] in self?.room.sendHeart() }
      item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      item.button?.image = NSImage(
        systemSymbolName: "pawprint.fill", accessibilityDescription: "StudyBuddy")
      item.button?.toolTip = "StudyBuddy"
      item.menu = menu
      add("隱藏角色", #selector(toggle))
      let gym = NSMenuItem(title: "健身動作試看", action: nil, keyEquivalent: "")
      let moves = NSMenu()
      for (index, routine) in b.c.dailyLife.exercises.enumerated() {
        let entry = moves.addItem(
          withTitle: routine.name, action: #selector(showMove(_:)), keyEquivalent: "")
        entry.target = self
        entry.tag = index
      }
      gym.submenu = moves
      menu.addItem(gym)
      let hobbyItem = menu.addItem(withTitle: "興趣試看", action: nil, keyEquivalent: "")
      hobbyItem.submenu = hobbyMenu
      hobbyMenu.delegate = self
      hobbyMenu.autoenablesItems = false
      for option in b.c.hobbies.activities {
        let entry = hobbyMenu.addItem(withTitle: option.title, action: #selector(showHobby(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = option.action.rawValue
      }
      let bathroom = NSMenuItem(title: "盥洗動作試看", action: nil, keyEquivalent: "")
      let washes = NSMenu()
      for (index, action) in WashAction.allCases.enumerated() {
        let entry = washes.addItem(withTitle: b.c.dailyLife.hygiene.step(action).label,
                                   action: #selector(showWash(_:)), keyEquivalent: "")
        entry.target = self
        entry.tag = index
      }
      bathroom.submenu = washes
      menu.addItem(bathroom)
      let wardrobe = NSMenuItem(title: "衣櫃", action: nil, keyEquivalent: "")
      let sections = NSMenu()
      for (title, submenu) in [("日常穿搭", dailyCloset), ("健身穿搭", gymCloset)] {
        let section = sections.addItem(withTitle: title, action: nil, keyEquivalent: "")
        section.submenu = submenu
        submenu.delegate = self
      }
      fillCloset(dailyCloset, options: b.c.weeklyLife.closet.map { ($0.id, $0.look.name) })
      fillCloset(gymCloset, options: b.c.weeklyLife.gymKits.map { ($0.cut.rawValue, $0.name) })
      wardrobe.submenu = sections
      menu.addItem(wardrobe)
      let week = NSMenuItem(title: "穿搭與週末試看", action: nil, keyEquivalent: "")
      let looks = NSMenu()
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "zh_Hant")
      for (index, outfit) in b.c.weeklyLife.outfits.enumerated() {
        let day = formatter.weekdaySymbols[outfit.weekday - 1]
        let look = looks.addItem(withTitle: day + "・" + outfit.name, action: #selector(showLook(_:)), keyEquivalent: "")
        look.tag = index
        look.target = self
      }
      looks.addItem(.separator())
      looks.addItem(withTitle: "躺椅上喝果汁", action: #selector(showLounge), keyEquivalent: "").target = self
      week.submenu = looks
      menu.addItem(week)
      add("生活待辦與 Muse…", #selector(showList))
      add("AI 用量…", #selector(showUsage))
      add("多人自習教室…", #selector(showClassroom))
      add("朋友讀書室（雙人邀請）…", #selector(showRoom))
      add("iPhone 小工具…", #selector(showPhone))
      add(b.c.tomorrowNote.title + "…", #selector(showTomorrowNote))
      add("吉娃娃的畫冊…", #selector(showPaintings))
      add("生活手帳…", #selector(showJournal))
      add("設定…", #selector(settings))
      menu.addItem(.separator())
      add("離開 StudyBuddy", #selector(quit))
      card.contentViewController = NSHostingController(rootView: StatusCardView(b: b))
      card.behavior = .applicationDefined
      card.animates = false
      pet.onHover = { [weak self] hit in
        guard let self else { return }
        if hit, !tasks.isShown, let view = pet.contentView {
          card.show(above: NSPoint(x: b.x, y: b.c.petSize), in: view, margin: b.c.margin)
          card.contentViewController?.view.window?.ignoresMouseEvents = true
        } else {
          card.performClose(nil)
        }
      }
      service = RemindersService(b)
      tasks.behavior = .transient
      tasks.animates = false
      tasks.delegate = self
      tasks.contentViewController = NSHostingController(rootView: TaskPanelView(service: service, usageSummary: usageSummary, close: { [weak self] in
        self?.tasks.close()
      }))
      pet.onClick = { [weak self] in
        guard let self else { return }
        showPetTasks(dream: b.tellMorningDream(at: Date()) ? b.bubble : nil)
      }
      b.requestSync = { [weak self] in self?.service.refresh() }
      service.connect()
      service.configureMuseTimer()
      monitor = ActivityMonitor(b)
      usageDashboard.onUsageChange = { [weak self] usage in
        guard let self else { return }
        phoneLink.usageDidChange(usage, buddy: b)
      }
      updateUsageAvailability()
      monitor?.onAvailabilityChange = { [weak self] in
        guard let self else { return }
        updateUsageAvailability()
        pet.setDisplayPaused(monitor?.suspended == true)
        if b.displayPaused {
          tasteOffer.hide(); tomorrowCard.hide(); b.updateTomorrowNote(focusing:false)
        }
        room.updateFocus()
        phoneLink.write(b)
      }
      focusClock = Timer.scheduledTimer(withTimeInterval: b.c.companion.clockSeconds, repeats: true)
      { [weak self] _ in MainActor.assumeIsolated { self?.focusTick() } }
      clock = Timer.scheduledTimer(withTimeInterval: b.c.settlementSeconds, repeats: true) {
        [weak self] _ in MainActor.assumeIsolated { self?.tick() }
      }
      #if DEBUG
        add("測試：增加數值", #selector(up))
        add("測試：減少數值", #selector(down))
      #endif
      pet.orderFrontRegardless()
      if ClassroomRules.shared.hasDirectory { classroomHost.restoreIfNeeded() }
      if !classroomHost.recoveryBlocked {
        classroomInternet.recoverAbandonedRooms(preserving: classroomHost.directorySecret)
      }
      observeClassroom()
      phoneLink.write(b)
    } catch {
      NSAlert(error: error).runModal()
      NSApp.terminate(nil)
    }
  }

  private func updateUsageAvailability() {
    let suspended = monitor?.suspended != false
    usageDashboard.setSuspended(suspended)
    if !suspended { refreshVisibleOrSharedUsage(at: Date()) }
  }

  private func refreshVisibleOrSharedUsage(at date: Date) {
    guard phoneLink.syncsUsage || tasks.isShown || usagePanel.isVisible ||
      (listWindow?.isVisible == true && listWindow?.isMiniaturized == false) else { return }
    usageDashboard.refreshIfDue(at: date, interval: b.c.usageRefreshSeconds)
  }

  func focusTick() {
    guard monitor?.suspended == false else { return }
    b.taskCompanion.update(now: b.uptime, activity: b.activity)
    room.updateFocus()
    if b.activity == .study && !b.offline {
      classroomSpeaker.pulseIfStudying(send: sendClassroomRequest)
    }
    b.updateFocus(studying: b.activity == .study)
    let now = Date()
    b.updateTomorrowNote(focusing: !b.offline && (b.taskCompanion.start != nil || b.activity == .study), at: now)
    b.updateWash(now: now, tick: b.uptime, visible: pet.isVisible)
    b.updateLounge(now: now, visible: pet.isVisible)
    if pet.isVisible && !b.offline { b.updateMeal(now: now) }
    if !b.offline {
      service.announceTaskStarts(at: now, includeReminderOnly: pet.isVisible || !classroomSeats.isEmpty)
    }
    b.updateHobby(now: now, tick: b.uptime, visible: pet.isVisible)
    tasteOffer.update(buddy: b, pet: pet, available: !tasks.isShown && listWindow?.isKeyWindow != true, now: now)
    tomorrowCard.update(buddy: b, pet: pet, available: !tasks.isShown && listWindow?.isKeyWindow != true
      && noteWindow?.isKeyWindow != true && b.tasteInvitation == nil && !b.bedtimeScene(at: now).isSleeping)
    phoneLink.write(b)
  }

  func tick() {
    guard monitor?.suspended != true else { return }
    refreshVisibleOrSharedUsage(at: Date())
    b.settle(b.activity)
    phoneLink.pollReaction(b)
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if waitingForClassroomClose { return .terminateLater }
    let waiting = classroomInternet.prepareForTermination { sender.reply(toApplicationShouldTerminate: true) }
    guard waiting else { return .terminateNow }
    waitingForClassroomClose = true
    return .terminateLater
  }

  func applicationWillTerminate(_ notification: Notification) {
    usageDashboard.stop()
    classroomSubscriptions.removeAll()
    classroomSpeaker.dismiss()
    classroomInternet.suspend()
    classroomHost.suspend()
    classroomDisplay.leave()
    if let classroomActivity { ProcessInfo.processInfo.endActivity(classroomActivity) }
    if let b { b.taskCompanion.update(now: b.uptime, activity: nil); b.settle(b.activity) }
  }

  private func sendClassroomRequest(_ request: ClassroomRequest) async throws -> ClassroomResponse {
    if classroomHost.code == request.code { return classroomHost.submit(request) }
    return try await classroomDisplay.submit(request)
  }

  private func observeClassroom() {
    classroomPanel.onSeatClick = { [weak self] seat, rect in
      guard let self, let code = classroomHost.code ?? classroomDisplay.code else { return }
      classroomSpeaker.edit(seat: seat, code: code, at: rect) { [weak self] request in
        guard let self else { throw URLError(.cancelled) }
        return try await sendClassroomRequest(request)
      }
    }
    classroomHost.$seats.combineLatest(classroomDisplay.$roster).sink { [weak self] hosted, remote in
      self?.classroomInternet.hostSeatsChanged(hosted)
      self?.updateClassroom(hosted.isEmpty ? remote.seats : hosted, offlineLastSeen: hosted.isEmpty ? remote.offlineLastSeen : nil)
    }.store(in: &classroomSubscriptions)
    classroomHost.$port.removeDuplicates().sink { [weak self] port in
      guard let self else { return }
      if let activity = classroomActivity {
        ProcessInfo.processInfo.endActivity(activity)
        classroomActivity = nil
      }
      if let port, let secret = classroomHost.directorySecret {
        classroomInternet.start(port: port, secret: secret, resumable: true)
        classroomActivity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Hosting a StudyBuddy classroom")
      } else {
        classroomInternet.suspend()
      }
    }.store(in: &classroomSubscriptions)
  }

  private func updateClassroom(_ seats: [ClassroomSeat], offlineLastSeen: Date?) {
    let entering = classroomSeats.isEmpty && !seats.isEmpty
    let leaving = !classroomSeats.isEmpty && seats.isEmpty
    classroomSeats = seats
    classroomOfflineLastSeen = offlineLastSeen
    classroomSpeaker.reconcile(code: classroomHost.code ?? classroomDisplay.code, seats: seats)
    if entering {
      restorePetAfterClassroom = pet.isVisible
      classroomHidden = false
      tasks.performClose(nil)
      card.performClose(nil)
      tomorrowCard.hide()
      tasteOffer.hide()
      pet.orderOut(nil)
    }
    classroomPanel.update(members: classroomHidden ? [] : seats, avoiding: pet, offlineLastSeen: offlineLastSeen)
    if leaving {
      classroomSpeaker.dismiss()
      if restorePetAfterClassroom { pet.orderFrontRegardless() }
      classroomHidden = false
      restorePetAfterClassroom = false
    }
    if entering || leaving { updateVisibilityMenu(); phoneLink.write(b) }
  }

  private func updateVisibilityMenu() {
    if !classroomSeats.isEmpty { menu.items.first?.title = classroomHidden ? "顯示教室" : "隱藏教室" }
    else { menu.items.first?.title = pet.isVisible ? "隱藏角色" : "顯示角色" }
  }

  @objc private func showClassroom() {
    if classroomWindow == nil {
      let view = ClassroomView(host: classroomHost, internet: classroomInternet, display: classroomDisplay)
      let window = NSWindow(contentViewController: NSHostingController(rootView: view))
      window.title = "多人自習教室"
      window.isReleasedWhenClosed = false
      window.center()
      classroomWindow = window
    }
    NSApp.activate(ignoringOtherApps: true)
    classroomWindow?.makeKeyAndOrderFront(nil)
  }
  @objc func showMove(_ sender: NSMenuItem) {
    guard classroomSeats.isEmpty else { return }
    if !pet.isVisible { toggle() }
    tasks.performClose(nil)
    card.performClose(nil)
    b.preview(sender.tag)
  }
  func fillCloset(_ list: NSMenu, options: [(String, String)]) {
    let choices = [("auto", "自動換裝"), ("fur", "原本毛色（不穿衣服）")] + options
    for (key, title) in choices {
      let entry = list.addItem(withTitle: title, action: #selector(changeClothes(_:)), keyEquivalent: "")
      entry.representedObject = key
      entry.target = self
    }
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    if menu === hobbyMenu {
      for item in hobbyMenu.items {
        item.state = item.representedObject as? String == b.queuedHobby?.rawValue ? .mixed : .off
      }
      return
    }
    let chosen = (menu === gymCloset ? b.state.gymLook : b.state.dailyLook) ?? "auto"
    for item in menu.items {
      item.state = item.representedObject as? String == chosen ? .on : .off
    }
  }
  @objc func changeClothes(_ sender: NSMenuItem) {
    guard let key = sender.representedObject as? String else { return }
    b.changeClothes(to: key == "auto" ? nil : key, forGym: sender.menu === gymCloset)
    guard classroomSeats.isEmpty else { return }
    if !pet.isVisible { toggle() }
  }
  @objc func showHobby(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String, let action = HobbyAction(rawValue: raw) else { return }
    previewHobby(action)
  }
  func previewHobby(_ action: HobbyAction) {
    guard classroomSeats.isEmpty else { return }
    if !pet.isVisible { toggle() }
    card.close()
    tasks.close()
    b.requestHobby(action, visible: pet.isVisible)
    phoneLink.write(b)
  }
  @objc func showLook(_ sender: NSMenuItem) {
    guard classroomSeats.isEmpty else { return }
    if !pet.isVisible { toggle() }
    b.previewOutfit(b.c.weeklyLife.outfits[sender.tag])
  }
  @objc func showLounge() {
    guard classroomSeats.isEmpty else { return }
    if !pet.isVisible { toggle() }
    b.previewLounge()
  }
  @objc func showWash(_ sender: NSMenuItem) {
    guard classroomSeats.isEmpty else { return }
    if !pet.isVisible { toggle() }
    tasks.performClose(nil)
    card.performClose(nil)
    b.previewWash([WashAction.allCases[sender.tag]])
  }
  @objc func up() { adjust(b.c.debugStep) }
  @objc func down() { adjust(-b.c.debugStep) }
  func adjust(_ delta: Double) {
    let stage = b.state.stage(b.c)
    b.state.food += delta
    b.state.mood += delta
    b.state.xp += delta
    StatEngine.clamp(&b.state, b.c)
    b.celebrate(from: stage)
    b.persist()
  }
  func add(_ title: String, _ action: Selector) {
    menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
  }
  @objc func toggle() {
    if !classroomSeats.isEmpty {
      classroomHidden.toggle()
      if classroomHidden { classroomSpeaker.dismiss() }
      classroomPanel.update(members: classroomHidden ? [] : classroomSeats, avoiding: pet, offlineLastSeen: classroomOfflineLastSeen)
      updateVisibilityMenu()
      return
    }
    if pet.isVisible {
      tomorrowCard.hide()
      tasteOffer.hide()
      tasks.performClose(nil)
      pet.orderOut(nil)
      pet.onHover?(false)
    } else {
      pet.orderFrontRegardless()
    }
    updateVisibilityMenu()
    phoneLink.write(b)
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    guard let url = urls.first(where: { $0.scheme?.lowercased() == "studybuddy" }) else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.service != nil else { return }
      if RoomInvite(url: url) != nil {
        self.room.entry = url.absoluteString
        self.showRoom()
      } else if url.host == "classroom" {
        self.showClassroom()
      } else if url.host == "tasks" {
        self.showList()
      } else if url.host == "usage" {
        self.showUsage()
      } else if url.host == "journal" {
        self.showJournal()
      } else if url.host == "paintings" {
        self.showPaintings()
      } else if url.host == "hobby", url.pathComponents.count == 2,
                let action = HobbyAction(rawValue: url.lastPathComponent) {
        self.previewHobby(action)
      }
    }
  }
  @objc func showList() {
    showTaskList(dream: nil)
  }

  private func showTaskList(dream: String?) {
    tasteOffer.hide()
    let alreadyOpen = listWindow.map { $0.isVisible || $0.isMiniaturized } ?? false
    if listWindow == nil {
      listWindow = NSWindow(contentViewController: NSHostingController(rootView: TaskPanelView(service: service, usageSummary: usageSummary)))
      listWindow?.title = "生活待辦與 Muse"
      listWindow?.isReleasedWhenClosed = false
      listWindow?.delegate = self
      listWindow?.center()
    }
    tasks.performClose(nil)
    service.presentMorningDream(dream, on: .list, alreadyOpen: alreadyOpen)
    service.refresh()
    NSApp.activate(ignoringOtherApps: true)
    listWindow?.makeKeyAndOrderFront(nil)
    usageDashboard.refreshIfDue(interval: b.c.usageRefreshSeconds)
  }
  func showPetTasks(dream: String? = nil) {
    guard let view = pet.contentView else { return }
    tasteOffer.hide()
    card.close()
    if let window = listWindow, window.isVisible || window.isMiniaturized {
      if window.isMiniaturized { window.deminiaturize(nil) }
      showTaskList(dream: dream)
      return
    }
    NSApp.activate()
    let alreadyShown = tasks.isShown
    service.presentMorningDream(dream, on: .popover, alreadyOpen: alreadyShown)
    tasks.revealForEditing(above: NSPoint(x: b.x, y: b.c.petSize), in: view, margin: b.c.margin,
                           keepingOpenFor: { [weak self] event in self?.pet.isPetClick(event) == true })
    usageDashboard.refreshIfDue(interval: b.c.usageRefreshSeconds)
    if !alreadyShown { service.refresh() }
  }
  func popoverWillClose(_ notification: Notification) {
    if let popover = notification.object as? NSPopover, popover === tasks {
      service.finishMorningDream(on: .popover)
    }
  }

  func windowWillClose(_ notification: Notification) {
    if let window = notification.object as? NSWindow, window === listWindow {
      service.finishMorningDream(on: .list)
    }
  }

  func popoverShouldClose(_ popover: NSPopover) -> Bool {
    // AppKit considers a click on the pet an outside click on its transient popover.
    guard popover === tasks, let event = NSApp.currentEvent,
          event.type == .leftMouseDown || event.type == .leftMouseUp else { return true }
    return !pet.isPetClick(event)
  }
  @objc func showRoom() {
    if roomWindow == nil {
      roomWindow = NSWindow(contentViewController: NSHostingController(rootView: RoomView(room: room)))
      roomWindow?.title = "朋友讀書室"
      roomWindow?.isReleasedWhenClosed = false
      roomWindow?.center()
    }
    NSApp.activate(ignoringOtherApps: true)
    roomWindow?.makeKeyAndOrderFront(nil)
  }
  @objc func showPhone() {
    if phoneWindow == nil {
      phoneWindow = NSWindow(contentViewController: NSHostingController(rootView: PhoneLinkView(link: phoneLink, buddy: b)))
      phoneWindow?.title = "連結 iPhone"
      phoneWindow?.isReleasedWhenClosed = false
      phoneWindow?.center()
    }
    NSApp.activate(ignoringOtherApps: true)
    phoneWindow?.makeKeyAndOrderFront(nil)
  }
  @objc func showPaintings() {
    if paintingWindow == nil {
      paintingWindow = NSWindow(contentViewController: NSHostingController(rootView: PaintingAlbumView(buddy:b)))
      paintingWindow?.title = "吉娃娃的畫冊"
      paintingWindow?.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      paintingWindow?.isReleasedWhenClosed = false
      paintingWindow?.center()
    }
    NSApp.activate(ignoringOtherApps:true)
    if paintingWindow?.isMiniaturized == true { paintingWindow?.deminiaturize(nil) }
    paintingWindow?.makeKeyAndOrderFront(nil)
  }
  @objc func showTomorrowNote() {
    tomorrowCard.hide()
    if noteWindow == nil {
      noteWindow = NSWindow(contentViewController: NSHostingController(rootView: TomorrowNoteEditor(buddy:b)))
      noteWindow?.title = b.c.tomorrowNote.title
      noteWindow?.isReleasedWhenClosed = false
      noteWindow?.center()
    }
    NSApp.activate(ignoringOtherApps:true)
    noteWindow?.makeKeyAndOrderFront(nil)
  }
  @objc func showJournal() {
    if journalWindow == nil {
      journalWindow = NSWindow(contentViewController: NSHostingController(rootView: JournalView(b: b)))
      journalWindow?.title = "生活手帳"
      journalWindow?.isReleasedWhenClosed = false
      journalWindow?.center()
    }
    NSApp.activate(ignoringOtherApps: true)
    journalWindow?.makeKeyAndOrderFront(nil)
  }
  @objc func showUsage() { usagePanel.show(config: b.c) }

  @objc func settings() {
    if let win = settingsWindow, win.isVisible {
      NSApp.activate(ignoringOtherApps: true)
      win.makeKeyAndOrderFront(nil)
      return
    }
    let win = NSWindow(
      contentViewController: NSHostingController(rootView: SettingsView(service: service)))
    win.title = "StudyBuddy 設定"
    win.styleMask = [.titled, .closable]
    win.isReleasedWhenClosed = false
    win.center()
    NSApp.activate(ignoringOtherApps: true)
    win.makeKeyAndOrderFront(nil)
    settingsWindow = win
  }
  @objc func quit() { NSApp.terminate(nil) }
}
