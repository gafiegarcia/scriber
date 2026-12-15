import Foundation
import Security

enum KeychainError: LocalizedError {
    case unexpectedStatus(OSStatus)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            return SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        case .invalidData:
            return "The stored API key could not be read."
        }
    }
}

/// One provider's key, in an item of its own.
struct KeychainStore: Sendable {
    static let account = "default"
    private let store: VerifiedCredentialStore<KeychainStorageBackend>

    /// Legacy: ElevenLabs' item keeps the service name it had while it was the
    /// only provider, so every install's stored key is still found. Renaming it
    /// would cost a migration and buy nothing anyone sees.
    static func service(for provider: TranscriptionProvider) -> String {
        switch provider {
        case .elevenLabs: "com.gafiegarcia.scriber.elevenlabs-api-key"
        case .groq: "com.gafiegarcia.scriber.groq-api-key"
        }
    }

    init(provider: TranscriptionProvider) {
        store = VerifiedCredentialStore(
            backend: KeychainStorageBackend(
                service: Self.service(for: provider),
                account: Self.account,
                label: "Scriber \(provider.displayName) API key",
                description: "Stored locally for \(provider.displayName) transcription"
            ),
            policy: .loginKeychain
        )
    }

    // Security framework calls are synchronous and unbounded: macOS may have to
    // consult the user before releasing a protected item, and a locally signed
    // build is re-authorized after every reinstall. Performing them on the main
    // actor freezes the whole interface, including the dictation pill, so every
    // access runs off the main actor.

    func readAPIKey() async throws -> String? {
        let store = store
        return try await Task.detached(priority: .userInitiated) { try store.read() }.value
    }

    func saveAPIKey(_ value: String) async throws {
        let store = store
        try await Task.detached(priority: .userInitiated) { try store.save(value) }.value
    }

    func deleteAPIKey() async throws {
        let store = store
        try await Task.detached(priority: .userInitiated) { try store.delete() }.value
    }
}

private struct KeychainStorageBackend: CredentialStorageBackend {
    let service: String
    let account: String
    let label: String
    let description: String

    func read(from domain: CredentialStorageDomain) throws -> String? {
        var query = baseQuery(for: domain)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidData
        }
        return value
    }

    func write(_ value: String, to domain: CredentialStorageDomain) throws {
        guard let data = value.data(using: .utf8),
              !value.isEmpty else {
            throw KeychainError.invalidData
        }
        let match = baseQuery(for: domain)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: label,
            kSecAttrDescription as String: description,
        ]
        let update = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
        if update == errSecItemNotFound {
            var add = match
            attributes.forEach { add[$0.key] = $0.value }
            if domain == .dataProtection {
                add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
            let status = SecItemAdd(add as CFDictionary, nil)
            guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        } else if update != errSecSuccess {
            throw KeychainError.unexpectedStatus(update)
        }
    }

    func delete(from domain: CredentialStorageDomain) throws {
        let status = SecItemDelete(baseQuery(for: domain) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private func baseQuery(for domain: CredentialStorageDomain) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: domain == .dataProtection,
        ]
    }
}
