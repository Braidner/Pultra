import CryptoKit
import Foundation

extension PultraAPI {
    // The session holds the credential accepted at login in Keychain. Pultra's uid stays
    // the same across token renewals and username changes. This key only partitions files.
    var offlineAccountKey: String {
        let credential = token ?? ""
        let parts = credential.split(separator: ".", omittingEmptySubsequences: false)
        var owner = "session:" + credential
        if parts.count == 3 {
            var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
            if let data = Data(base64Encoded: payload),
               let claims = try? JSONDecoder().decode(OfflineOwnerClaim.self, from: data), !claims.uid.isEmpty {
                owner = "uid:" + claims.uid
            }
        }
        let material = Data((server.url.absoluteString + "\u{0}" + owner).utf8)
        return SHA256.hash(data: material).map { String(format: "%02x", $0) }.joined()
    }
}

private struct OfflineOwnerClaim: Decodable {
    let uid: String
}
