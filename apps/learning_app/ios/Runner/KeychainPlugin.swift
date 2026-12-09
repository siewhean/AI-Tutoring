import Flutter
import Foundation
import Security

/// Stores the tutor bearer token in the iOS Keychain (`S02` alpha hardening)
/// instead of plaintext in the app Documents directory.
final class KeychainPlugin: NSObject, FlutterPlugin {
  private static let service = "com.siewhean.ainotebook.auth"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.siewhean.ainotebook/keychain",
      binaryMessenger: registrar.messenger()
    )
    let instance = KeychainPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let key = args["key"] as? String, !key.isEmpty else {
      result(FlutterError(code: "bad_args", message: "missing key", details: nil))
      return
    }

    switch call.method {
    case "read":
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Self.service,
        kSecAttrAccount as String: key,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
      ]
      var item: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &item)
      if status == errSecSuccess, let data = item as? Data, let str = String(data: data, encoding: .utf8) {
        result(str)
      } else if status == errSecItemNotFound {
        result(nil)
      } else {
        result(FlutterError(code: "keychain_read", message: "status \(status)", details: nil))
      }

    case "write":
      guard let value = args["value"] as? String, let data = value.data(using: .utf8) else {
        result(FlutterError(code: "bad_args", message: "missing value", details: nil))
        return
      }
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Self.service,
        kSecAttrAccount as String: key,
      ]
      let attrs: [String: Any] = [
        kSecValueData as String: data,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      ]
      var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
      if status == errSecItemNotFound {
        var addQuery = query
        addQuery.merge(attrs) { _, new in new }
        status = SecItemAdd(addQuery as CFDictionary, nil)
      }
      if status == errSecSuccess {
        result(nil)
      } else {
        result(FlutterError(code: "keychain_write", message: "status \(status)", details: nil))
      }

    case "delete":
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Self.service,
        kSecAttrAccount as String: key,
      ]
      let status = SecItemDelete(query as CFDictionary)
      if status == errSecSuccess || status == errSecItemNotFound {
        result(nil)
      } else {
        result(FlutterError(code: "keychain_delete", message: "status \(status)", details: nil))
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
