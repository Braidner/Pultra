import Darwin
import Foundation

/// The frontend serves both the dashboard and its same-origin API.
struct ServerAddress: Equatable, Sendable {
    let url: URL

    enum AddressError: LocalizedError {
        case invalid, httpsRequired

        var errorDescription: String? {
            switch self {
            case .invalid: return "Введите адрес Pultra с портом, без пути, логина или пароля."
            case .httpsRequired: return "Для этого адреса требуется HTTPS."
            }
        }
    }

    init(_ input: String) throws {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\\"), !text.contains("%"),
              text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !text.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasSuffix(":") else {
            throw AddressError.invalid
        }
        let explicitScheme = text.contains("://")
        let address = explicitScheme ? text : "https://" + text
        guard var parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["", "/"].contains(parts.path),
              parts.port.map({ (1...65535).contains($0) }) ?? true else {
            throw AddressError.invalid
        }
        let local = Self.supportsLocalHTTP(host)
        if scheme == "http" && !local { throw AddressError.httpsRequired }
        parts.scheme = explicitScheme ? scheme : (local ? "http" : "https")
        parts.host = host
        parts.path = ""
        guard let url = parts.url, url.host != nil else { throw AddressError.invalid }
        self.url = url
    }

    func contains(_ candidate: URL) -> Bool {
        guard let scheme = candidate.scheme?.lowercased(), scheme == url.scheme,
              candidate.user == nil, candidate.password == nil,
              candidate.host?.lowercased() == url.host?.lowercased() else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        return (candidate.port ?? defaultPort) == (url.port ?? defaultPort)
    }

    private static func supportsLocalHTTP(_ host: String) -> Bool {
        let raw = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var v4 = in_addr()
        if inet_pton(AF_INET, raw, &v4) == 1 {
            return withUnsafeBytes(of: &v4) { octets in
                let first = octets[0], second = octets[1]
                return first == 10 || first == 127 || (first == 172 && (16...31).contains(second)) ||
                    (first == 192 && second == 168) || (first == 169 && second == 254)
            }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, raw, &v6) == 1 {
            return withUnsafeBytes(of: &v6) { bytes in
                (bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1) ||
                    bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
            }
        }
        // Keep plain HTTP in sync with the ATS exceptions in the shared Info.plist.
        if host == "hermes.lan" || host.hasSuffix(".local") { return true }
        // Alternate numeric IPv4 spellings can name a public address.
        return host.range(of: #"^[a-z][a-z0-9-]*$"#, options: .regularExpression) != nil
    }
}
