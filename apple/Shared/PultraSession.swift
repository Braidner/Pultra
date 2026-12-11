import Foundation
import Security
import SwiftUI

private struct SessionCredential: Codable {
    let origin: String
    let token: String
}

private enum SessionCredentialStore {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "org.braidner.pultra") + ".session",
            kSecAttrAccount as String: "active"
        ]
    }

    static func read() throws -> SessionCredential? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = value as? Data else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(SessionCredential.self, from: data)
    }

    static func write(_ credential: SessionCredential) throws {
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(credential)
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            try check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Не удалось открыть хранилище сеанса Pultra (\(status))."
            ])
        }
    }
}

@MainActor
final class PultraSession: ObservableObject {
    @Published private(set) var api: PultraAPI?
    @Published private(set) var notice: String?
    #if os(tvOS)
    private let lastOriginKey = "pultra.tv.lastOrigin"
    #else
    private let lastOriginKey = "pultra.server"
    #endif

    var lastOrigin: String { UserDefaults.standard.string(forKey: lastOriginKey) ?? "" }

    init() {
        do {
            if let credential = try SessionCredentialStore.read() {
                let server = try ServerAddress(credential.origin)
                api = PultraAPI(server: server, token: credential.token)
            }
        } catch {
            notice = error.localizedDescription
        }
    }

    func login(address: String, username: String, password: String) async throws {
        let server = try ServerAddress(address)
        let token = try await PultraAPI(server: server).login(username: username, password: password)
        try Task.checkCancellation()
        try accept(server: server, token: token)
    }

    func accept(server: ServerAddress, token: String) throws {
        try SessionCredentialStore.write(SessionCredential(origin: server.url.absoluteString, token: token))
        UserDefaults.standard.set(server.url.absoluteString, forKey: lastOriginKey)
        notice = nil
        api = PultraAPI(server: server, token: token)
    }

    // Returns false when the failure belongs to the current screen.
    @discardableResult
    func handleExpiredSession(_ error: Error, from source: PultraAPI?) -> Bool {
        guard api == source else { return true }
        guard (error as? PultraAPIError)?.statusCode == 401 else { return false }
        signOut(message: "Сеанс истёк. Войдите ещё раз.")
        return api == nil
    }

    func signOut(message: String? = nil) {
        do {
            try SessionCredentialStore.clear()
            if message == nil, let outgoing = api {
                Task { try? await outgoing.revokePlaybackSession() }
            }
            api = nil
            notice = message
        } catch {
            notice = error.localizedDescription
        }
    }
}
