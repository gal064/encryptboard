import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum VaultError: LocalizedError {
    case secureEnclaveUnavailable
    case accessControl
    case keychain(String, OSStatus)
    case keyMissingButHistoryExists
    case historyUnreadable
    case badFormat
    case locked

    var errorDescription: String? {
        switch self {
        case .secureEnclaveUnavailable: return "This Mac has no Secure Enclave."
        case .accessControl: return "Could not create the key's access control."
        case let .keychain(op, status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? ""
            return "Keychain \(op) failed (\(status)): \(message)"
        case .historyUnreadable: return "The history was not written with the current key."
        case .keyMissingButHistoryExists: return "The encryption key is missing from the keychain, but history files exist."
        case .badFormat: return "Stored data is damaged or was not written by Encryptboard."
        case .locked: return "History is locked."
        }
    }
}

/// Owns all key material.
///
/// - A Secure Enclave P-256 key (Touch ID or the login password to use) protects a random
///   256-bit master key. The chip never releases the private key.
/// - The keychain item holds both the Secure Enclave key's handle and the wrapped master key,
///   so replacing the master key needs keychain write access, not just file access.
/// - Unlocked: data is sealed with the master key (AES-GCM, format byte 0x01).
/// - Locked: new copies are sealed to the Secure Enclave public key (ephemeral ECDH + HKDF +
///   AES-GCM, format byte 0x02). Only inbox data may use 0x02 (see Store).
/// - Every ciphertext is bound to a context string (e.g. "item:<id>"), so files cannot be swapped.
final class Vault {
    enum KeyStore: String {
        /// Keychain item visible only to apps signed by the same team (needs an Apple profile).
        case dataProtection
        /// Classic login-keychain item; other apps get a macOS prompt naming them.
        case legacy
    }

    private struct KeyRecord: Codable {
        let handle: Data
        let wrappedMaster: Data
    }

    let keyStore: KeyStore
    let service: String
    private let account = "secure-enclave-key"

    private var publicKey: P256.KeyAgreement.PublicKey?
    private var privateKey: SecureEnclave.P256.KeyAgreement.PrivateKey?
    private var master: SymmetricKey?

    var isUnlocked: Bool { master != nil }

    /// Legacy store only: the login keychain, opened by path. Searching the user's keychain
    /// list (or adding to the default keychain) would let any program put its own keychain
    /// first and plant a record holding a master key it knows.
    private let loginKeychain: SecKeychain?

    init(service: String, keyStore: KeyStore) {
        self.service = service
        self.keyStore = keyStore
        var keychain: SecKeychain?
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keychains/login.keychain-db").path
        loginKeychain = keyStore == .legacy && SecKeychainOpen(path, &keychain) == errSecSuccess ? keychain : nil
    }

    /// Loads the public key, or creates all keys on first run.
    /// Returns true when keys were created; the vault is then already unlocked.
    /// Refuses to create keys when history already exists, so a missing keychain item never
    /// silently replaces the key that history was written with.
    func prepare(historyExists: Bool) throws -> Bool {
        let existing: KeyRecord?
        do {
            existing = try loadRecord()
        } catch VaultError.badFormat where !historyExists {
            // An unreadable record with no history to protect: a leftover from an older build.
            deleteRecord()
            existing = nil
        }
        if let record = existing {
            // Reading the public key does not need authentication.
            publicKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.handle).publicKey
            return false
        }
        guard !historyExists else { throw VaultError.keyMissingButHistoryExists }
        guard SecureEnclave.isAvailable else { throw VaultError.secureEnclaveUnavailable }
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil
        ) else { throw VaultError.accessControl }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let newMaster = SymmetricKey(size: .bits256)
        let wrapped = try Self.sealToPublicKey(newMaster.withUnsafeBytes { Data($0) }, key.publicKey, context: "master")
        try saveRecord(KeyRecord(handle: key.dataRepresentation, wrappedMaster: wrapped))
        publicKey = key.publicKey
        master = newMaster
        return true
    }

    /// `context` must already be authenticated (LAContext.evaluatePolicy), so the
    /// Secure Enclave does not prompt a second time.
    func unlock(context: LAContext) throws {
        guard let record = try loadRecord() else { throw VaultError.keychain("read", errSecItemNotFound) }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.handle, authenticationContext: context)
        let raw = try Self.openWithPrivateKey(record.wrappedMaster, key, context: "master")
        privateKey = key
        master = SymmetricKey(data: raw)
    }

    func lock() {
        master = nil
        privateKey = nil
    }

    /// Deletes the keys. Everything sealed with them becomes unreadable.
    func reset() {
        deleteRecord()
        lock()
        publicKey = nil
    }

    func seal(_ plain: Data, context: String) throws -> Data {
        if let master {
            guard let box = try AES.GCM.seal(plain, using: master, authenticating: Data(context.utf8)).combined else {
                throw VaultError.badFormat
            }
            return Data([1]) + box
        }
        guard let publicKey else { throw VaultError.locked }
        return try Self.sealToPublicKey(plain, publicKey, context: context)
    }

    /// `allowPublicKeySealed`: accept data sealed while locked (0x02). Anyone who knows the
    /// public key can produce 0x02 data, so only the inbox accepts it.
    func open(_ sealed: Data, context: String, allowPublicKeySealed: Bool = false) throws -> Data {
        let data = Data(sealed)
        switch data.first {
        case 1:
            guard let master else { throw VaultError.locked }
            return try AES.GCM.open(AES.GCM.SealedBox(combined: data.dropFirst()), using: master, authenticating: Data(context.utf8))
        case 2 where allowPublicKeySealed:
            guard let privateKey else { throw VaultError.locked }
            return try Self.openWithPrivateKey(data, privateKey, context: context)
        default:
            throw VaultError.badFormat
        }
    }

    // MARK: - Public-key sealing

    private static let ephemeralKeyLength = 65 // uncompressed X9.63 P-256 point

    private static func sealToPublicKey(_ plain: Data, _ recipient: P256.KeyAgreement.PublicKey, context: String) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let key = derive(try ephemeral.sharedSecretFromKeyAgreement(with: recipient), ephemeralPublic)
        guard let box = try AES.GCM.seal(plain, using: key, authenticating: Data(context.utf8)).combined else { throw VaultError.badFormat }
        return Data([2]) + ephemeralPublic + box
    }

    private static func openWithPrivateKey(_ sealed: Data, _ key: SecureEnclave.P256.KeyAgreement.PrivateKey, context: String) throws -> Data {
        let data = Data(sealed)
        let boxStart = 1 + ephemeralKeyLength
        guard data.first == 2, data.count > boxStart else { throw VaultError.badFormat }
        let ephemeralPublic = data.subdata(in: 1 ..< boxStart)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: ephemeralPublic)
        let symmetric = derive(try key.sharedSecretFromKeyAgreement(with: peer), ephemeralPublic)
        let box = try AES.GCM.SealedBox(combined: data.subdata(in: boxStart ..< data.count))
        return try AES.GCM.open(box, using: symmetric, authenticating: Data(context.utf8))
    }

    private static func derive(_ secret: SharedSecret, _ ephemeralPublic: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data("encryptboard.v1".utf8), sharedInfo: ephemeralPublic, outputByteCount: 32
        )
    }

    // MARK: - Keychain

    private func query() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        switch keyStore {
        case .dataProtection: query[kSecUseDataProtectionKeychain as String] = true
        case .legacy: query[kSecMatchSearchList as String] = [loginKeychain].compactMap { $0 }
        }
        return query
    }

    private func loadRecord() throws -> KeyRecord? {
        #if EB_QA
        guard let data = try? Data(contentsOf: qaRecordURL) else { return nil }
        #else
        try requireKeychain()
        var query = query()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw VaultError.keychain("read", status) }
        #endif
        guard let record = try? PropertyListDecoder().decode(KeyRecord.self, from: data) else { throw VaultError.badFormat }
        return record
    }

    private func saveRecord(_ record: KeyRecord) throws {
        let data = try PropertyListEncoder().encode(record)
        deleteRecord()
        #if EB_QA
        try data.write(to: qaRecordURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: qaRecordURL.path)
        #else
        try requireKeychain()
        var query = query()
        if keyStore == .legacy {
            query.removeValue(forKey: kSecMatchSearchList as String)
            query[kSecUseKeychain as String] = loginKeychain
        }
        query[kSecValueData as String] = data
        query[kSecAttrLabel as String] = "Encryptboard key"
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain("write", status) }
        #endif
    }

    private func deleteRecord() {
        #if EB_QA
        try? FileManager.default.removeItem(at: qaRecordURL)
        #else
        SecItemDelete(query() as CFDictionary)
        #endif
    }

    #if EB_QA
    /// QA builds keep the key record in a plain file, so automated QA never meets a keychain
    /// prompt (and can't lock the keychain by killing one). Never used by shipping builds.
    private var qaRecordURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(service)/qa-key-record")
    }
    #endif

    private func requireKeychain() throws {
        if keyStore == .legacy, loginKeychain == nil { throw VaultError.keychain("open login keychain", errSecNoSuchKeychain) }
    }
}
