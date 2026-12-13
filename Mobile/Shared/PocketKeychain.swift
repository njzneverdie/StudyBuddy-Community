#if STUDYBUDDY_PERSONAL
import Foundation
import Security

// Personal Team builds share these two small records between the app and its widget.
enum PocketKeychain {
  private static func query(_ key: String) -> [String: Any] {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "StudyBuddyKeychainGroup") as? String,
          !group.isEmpty, !group.contains("$") else { preconditionFailure("Missing signed keychain group") }
    return [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "StudyBuddy.Pocket",
            kSecAttrAccount as String: key,
            kSecAttrAccessGroup as String: group,
            kSecAttrSynchronizable as String: false]
  }

  static func data(for key: String) -> Data? {
    var request = query(key)
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
    return result as? Data
  }

  static func put(_ data: Data?, for key: String) throws {
    let request = query(key)
    let status: OSStatus
    if let data {
      let changes = [kSecValueData as String: data] as CFDictionary
      var code = SecItemUpdate(request as CFDictionary, changes)
      if code == errSecItemNotFound {
        var item = request
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        code = SecItemAdd(item as CFDictionary, nil)
        if code == errSecDuplicateItem { code = SecItemUpdate(request as CFDictionary, changes) }
      }
      status = code
    } else {
      status = SecItemDelete(request as CFDictionary)
      if status == errSecItemNotFound { return }
    }
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
  }
}
#endif
