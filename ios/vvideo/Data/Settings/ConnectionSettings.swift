import Darwin
import Foundation
import Security

nonisolated enum SettingsError: Error {
    case invalidHost, invalidPort, invalidToken
    case keychain(OSStatus)
    case offline, incompatible
}
nonisolated struct ConnectionForm: Sendable, CustomStringConvertible {
    var scheme = "http"
    var host = ""
    var port = "8080"
    var token = ""
    var description: String { "ConnectionForm(redacted)" }
    func address() throws -> URL {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["http", "https"].contains(scheme), !host.isEmpty, host.utf8.count <= 253 else {
            throw SettingsError.invalidHost
        }
        let literal = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        var v6 = in6_addr()
        let ipv6 = inet_pton(AF_INET6, literal, &v6) == 1
        let ascii = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard
            ipv6
                || labels.allSatisfy({
                    !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-"
                        && $0.unicodeScalars.allSatisfy(ascii.contains)
                })
        else { throw SettingsError.invalidHost }
        var address = URLComponents()
        address.scheme = scheme
        address.host = ipv6 ? "[\(literal)]" : host
        if !port.isEmpty {
            guard port.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(port), (1...65535).contains(number)
            else { throw SettingsError.invalidPort }
            address.port = number
        }
        guard let url = address.url else { throw SettingsError.invalidHost }
        return url
    }
    func validateToken() throws {
        guard (1...4096).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw SettingsError.invalidToken
        }
    }
}
enum PreferenceKey {
    static let server = "vvideo.server"
    static let theme = "vvideo.theme"
    static let cacheGB = "vvideo.cache.gb"
    static func lastFolder(_ server: String) -> String { "vvideo.folder." + server }
}

actor TokenStore {
    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "vvideo.connection",
            kSecAttrAccount as String: account,
        ]
    }
    func save(_ token: String, for account: String) throws {
        let base = query(account)
        let fields: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var result = SecItemUpdate(base as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(base.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw SettingsError.keychain(result) }
    }
    func read(_ account: String) throws -> String {
        var request = query(account)
        request[kSecReturnData as String] = true
        var value: CFTypeRef?
        let result = SecItemCopyMatching(request as CFDictionary, &value)
        guard result == errSecSuccess, let data = value as? Data, let token = String(data: data, encoding: .utf8) else {
            throw SettingsError.keychain(result)
        }
        return token
    }
}
