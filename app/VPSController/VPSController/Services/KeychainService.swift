import Foundation
import Security

enum KeychainService {
    private static let sshKeyTag = "com.vpscontroller.sshkey"
    private static let hostTag = "com.vpscontroller.host"
    private static let userTag = "com.vpscontroller.user"

    static func saveSSHKey(_ key: String) {
        save(key, tag: sshKeyTag)
    }

    static func getSSHKey() -> String? {
        get(tag: sshKeyTag)
    }

    static func saveHost(_ host: String) {
        save(host, tag: hostTag)
    }

    static func getHost() -> String? {
        get(tag: hostTag)
    }

    static func saveUser(_ user: String) {
        save(user, tag: userTag)
    }

    static func getUser() -> String? {
        get(tag: userTag)
    }

    private static func save(_ value: String, tag: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tag,
            kSecValueData as String: data
        ]
        SecItemDelete(query as CFDictionary)
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func get(tag: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tag,
            kSecReturnData as String: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
