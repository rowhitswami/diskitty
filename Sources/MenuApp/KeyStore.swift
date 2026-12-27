import Foundation
import Security
import AppCore

/// Where the engine gets the key for backups. Tests bring their own, so they never touch the Keychain.
struct Keys: Sendable {
    var load: @Sendable () throws -> BackupKey?
    var loadOrMake: @Sendable () throws -> BackupKey

    static let keychain = Keys(load: { try KeyStore.load() }, loadOrMake: { try KeyStore.loadOrMake() })
}

/// Keeps the key for backups in the user's own Keychain.
enum KeyStore {
    struct Problem: Error { let text: String }

    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Product.id, kSecAttrAccount: "backup-key"]

    static func load() throws -> BackupKey? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { a, _ in a } as CFDictionary, &found)
        switch status {
        case errSecSuccess: return (found as? Data).flatMap(BackupKey.init(secret:))
        case errSecItemNotFound: return nil
        // Making a new key here would leave the user with backups their code can't open.
        default: throw Problem(text: localized("The Keychain didn’t hand over the backup key"))
        }
    }

    static func loadOrMake() throws -> BackupKey {
        if let key = try load() { return key }
        let key = BackupKey()
        let item = query.merging([kSecValueData: key.bytes, kSecAttrLabel: localized("\(Product.name) backup key"), kSecAttrComment: localized("Opens your backups. Write down the recovery code in \(Product.name) as well.")]) { a, _ in a }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess, let saved = try load(), saved == key else { throw Problem(text: localized("The backup key couldn’t be saved in the Keychain")) }
        return key
    }
}
