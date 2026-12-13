import XCTest

final class PocketTests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private func reveal(_ element: XCUIElement, in app: XCUIApplication,
                      file: StaticString = #filePath, line: UInt = #line) {
    for down in [false, true] {
      for _ in 0..<5 {
        if element.exists && element.isHittable { return }
        if down { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
      }
    }
    XCTAssertTrue(element.exists && element.isHittable, app.debugDescription, file: file, line: line)
  }

  func testSwitchInvitationOnDedicatedSimulator() throws {
    let rooms = ProcessInfo.processInfo.environment["STUDYBUDDY_INVITE_ROOMS"]?.split(separator: ",").map(String.init) ?? []
    try XCTSkipUnless(rooms.count == 2, "Requires an isolated simulator and two disposable classroom codes.")
    let app = XCUIApplication()
    func openInvite(_ room: String) throws {
      let url = try XCTUnwrap(URL(string: "studybuddy-pocket://classroom?code=" + room))
      app.open(url)
    }
    let code = app.textFields["classroom.code"]
    let join = app.buttons["classroom.join"]
    let away = app.buttons["classroom.away"]
    let stay = app.buttons["classroom.invitation.stay"]
    let switchRoom = app.buttons["classroom.invitation.switch"]
    app.launch()
    try openInvite(rooms[0])
    XCTAssertTrue(code.waitForExistence(timeout: 8))
    XCTAssertEqual(code.value as? String, rooms[0])
    let name = app.textFields["classroom.name"]
    reveal(name, in: app)
    name.tap()
    name.typeText("QA")
    reveal(join, in: app)
    join.tap()
    XCTAssertTrue(away.waitForExistence(timeout: 12), app.debugDescription)
    try openInvite(rooms[0])
    XCTAssertFalse(switchRoom.exists)
    try openInvite(rooms[1])
    XCTAssertTrue(stay.waitForExistence(timeout: 8), app.debugDescription)
    stay.tap()
    XCTAssertFalse(switchRoom.exists)
    XCTAssertTrue(away.exists)
    try openInvite(rooms[1])
    XCTAssertTrue(switchRoom.waitForExistence(timeout: 8))
    switchRoom.tap()
    XCTAssertTrue(code.waitForExistence(timeout: 8))
    XCTAssertEqual(code.value as? String, rooms[1])
    XCTAssertTrue(join.exists)
    reveal(join, in: app)
    join.tap()
    XCTAssertTrue(away.waitForExistence(timeout: 12), app.debugDescription)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", rooms[1])).firstMatch.exists)
  }

  func testClassroomProfileOnDedicatedSimulator() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["STUDYBUDDY_PROFILE_UI"] == "1",
                      "Uses an isolated simulator and a local pre-join profile.")
    let app = XCUIApplication()
    func goToRoom() {
      app.launch()
      let button = app.buttons["classroom.open"]
      reveal(button, in: app)
      button.tap()
    }
    goToRoom()
    let edit = app.buttons["classroom.profile.edit"]
    reveal(edit, in: app)
    edit.tap()
    let honey = app.buttons["蜂蜜色"], hoodie = app.buttons["帽T"]
    XCTAssertTrue(honey.waitForExistence(timeout: 6), app.debugDescription)
    honey.tap()
    hoodie.tap()
    let goal = app.descendants(matching: .any).matching(identifier: "classroom.goal.text").firstMatch
    XCTAssertTrue(goal.waitForExistence(timeout: 4))
    goal.tap()
    goal.typeText("Read chapter two")
    app.buttons["classroom.profile.save"].tap()
    let toggle = app.buttons["classroom.goal.toggle"]
    reveal(toggle, in: app)
    XCTAssertTrue(toggle.label.contains("Read chapter two") && toggle.label.contains("進行中"), toggle.label)
    toggle.tap()
    XCTAssertTrue(toggle.label.contains("已完成"), toggle.label)
    app.terminate()
    goToRoom()
    reveal(toggle, in: app)
    XCTAssertTrue(toggle.label.contains("已完成") && edit.label.contains("蜂蜜色") && edit.label.contains("帽T"), app.debugDescription)
    let proof = XCTAttachment(screenshot: app.screenshot())
    proof.name = "iPhone-classroom-outfit-and-completed-goal"
    proof.lifetime = .keepAlways
    add(proof)
  }

  func testPocketHome() throws {
    let app = XCUIApplication()
    app.launch()
    let choose = app.buttons["選擇 Mac 狀態檔"]
    reveal(choose, in: app)
    reveal(app.buttons["授權並選擇 App"], in: app)
    reveal(choose, in: app)
    choose.tap()
    let picker = app.descendants(matching:.any).matching(NSPredicate(format:"label IN %@",["Browse","瀏覽","最近項目","Recents","Locations","位置"])).firstMatch
    XCTAssertTrue(picker.waitForExistence(timeout: 8) || app.buttons["Cancel"].exists || app.buttons["取消"].exists)
  }

  func testReadPreparedSnapshot() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["STUDYBUDDY_FILE_TEST"] == "1",
                      "Run Verification/pocket-file.zsh to stage the document in the simulator.")
    let app = XCUIApplication()
    app.launch()
    let choose = app.buttons["選擇 Mac 狀態檔"]
    reveal(choose, in: app)
    choose.tap()
    let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "瀏覽"])).firstMatch
    let localDevice = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@",
      ["On My iPhone", "我的 iPhone", "我的iPhone", "On My iPad", "我的 iPad", "我的iPad"])).firstMatch
    let name = ProcessInfo.processInfo.environment["STUDYBUDDY_FIXTURE_NAME"] ?? "StudyBuddy-Verification"
    let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    if !file.waitForExistence(timeout: 1) {
      if !localDevice.exists, browse.waitForExistence(timeout: 15) { browse.tap() }
      if !file.exists && !localDevice.waitForExistence(timeout: 5) && browse.exists { browse.tap() }
      if !file.exists && localDevice.waitForExistence(timeout: 5) { localDevice.tap() }
    }
    guard file.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
    file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
    let open = app.buttons.matching(NSPredicate(format: "label IN %@", ["Open","打開","開啟"])).firstMatch
    if open.exists, open.isEnabled { open.tap() }
    let summary = app.staticTexts["肌肉 Lv. 3 · 健身 7 組"]
    reveal(summary, in: app)
    app.terminate()
    app.launch()
    reveal(summary, in: app)
    XCTAssertTrue(app.staticTexts["收成 2 份"].exists)
    reveal(app.staticTexts["健身 2 組 · 收成 1 份"], in: app)
    if ProcessInfo.processInfo.environment["STUDYBUDDY_STAGED_TEST"] != "1" {
      reveal(app.buttons["解除狀態檔"], in: app)
      app.buttons["解除狀態檔"].tap()
      XCTAssertFalse(summary.exists)
    }
  }

  func testDamagedLinkedFileKeepsLastGoodSnapshot() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["STUDYBUDDY_STAGED_TEST"] == "1")
    let app = XCUIApplication()
    app.launch()
    reveal(app.staticTexts["肌肉 Lv. 3 · 健身 7 組"], in: app)
    let refresh = app.buttons["重新讀取"]
    reveal(refresh, in: app)
    refresh.tap()
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "無法讀取")).firstMatch.waitForExistence(timeout: 6))
    reveal(app.staticTexts["健身 2 組 · 收成 1 份"], in: app)
    guard let name = ProcessInfo.processInfo.environment["STUDYBUDDY_FIXTURE_NAME"] else { return }
    let ready = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(name + ".ready")
    reveal(app.staticTexts["肌肉 Lv. 3 · 健身 7 組"], in: app)
    try Data().write(to: ready)
    defer { try? FileManager.default.removeItem(at: ready) }
    let refreshed = app.staticTexts["肌肉 Lv. 4 · 健身 8 組"]
    XCTAssertTrue(refreshed.waitForExistence(timeout: 75), app.debugDescription)
    XCTAssertFalse(app.staticTexts["健身 2 組 · 收成 1 份"].exists)
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "無法讀取")).firstMatch.exists)
  }

  func testUpdatedLinkedFileReflectsWeekOptOut() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["STUDYBUDDY_STAGED_TEST"] == "1")
    let app = XCUIApplication()
    app.launch()
    let refresh = app.buttons["重新讀取"]
    reveal(refresh, in: app)
    refresh.tap()
    let newSummary = app.staticTexts["肌肉 Lv. 4 · 健身 8 組"]
    reveal(newSummary, in: app)
    reveal(app.staticTexts["體力 64%"], in: app)
    let proof = XCTAttachment(screenshot: app.screenshot())
    proof.name = "StudyBuddy-64-percent"
    proof.lifetime = .keepAlways
    add(proof)
    XCTAssertFalse(app.staticTexts["健身 2 組 · 收成 1 份"].exists)
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "無法讀取")).firstMatch.exists)
    app.terminate()
    app.launch()
    reveal(newSummary, in: app)
    reveal(app.buttons["解除狀態檔"], in: app)
    app.buttons["解除狀態檔"].tap()
    XCTAssertFalse(newSummary.exists)
  }
}
