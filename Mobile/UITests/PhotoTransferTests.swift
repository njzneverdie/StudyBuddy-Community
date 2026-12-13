import XCTest

final class PhotoTransferTests: XCTestCase {
  func testOptInPersistsOnDisposableSimulator() throws {
    #if targetEnvironment(simulator)
    try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "StudyBuddy Photo Sync QA",
                      "Requires the dedicated photo transfer test simulator.")
    let app = XCUIApplication()
    app.launch()
    let enable = app.buttons["photoTransfer.enable"]
    XCTAssertTrue(enable.waitForExistence(timeout: 10))
    enable.tap()
    let disable = app.buttons["photoTransfer.disable"]
    XCTAssertTrue(disable.waitForExistence(timeout: 10))
    app.terminate()
    app.launch()
    XCTAssertTrue(disable.waitForExistence(timeout: 10))
    #else
    throw XCTSkip("Never enable photo transfer on a physical device from a test.")
    #endif
  }
}
