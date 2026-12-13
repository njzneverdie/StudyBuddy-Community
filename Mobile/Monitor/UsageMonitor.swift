import DeviceActivity
import WidgetKit
import FamilyControls

class UsageMonitor: DeviceActivityMonitor {
  override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
    super.eventDidReachThreshold(event, activity: activity)
    guard AuthorizationCenter.shared.authorizationStatus == .approved, PhoneStore.defaults.bool(forKey: "monitoring"),
          event.rawValue == "threshold", activity.rawValue == "StudyBuddy.daily" else { return }
    PhoneStore.defaults.set(Date(), forKey: "hit")
    WidgetCenter.shared.reloadTimelines(ofKind: PhoneStore.widget)
  }
}
