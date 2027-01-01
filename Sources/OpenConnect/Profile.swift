import Foundation
import OpenConnectCore
import Security

struct Profile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var server = ""
    var username = ""
    var vpnProtocol = VPNProtocol.anyconnect
    var group = ""
    var pin = ""
    var dtls = false
    var splitEnabled = false
    var routes = ""
    // Optional, because profiles saved by earlier versions do not have them. Use the properties below.
    var reconnect: Bool?
    var splitExclude: Bool?
    var macDNS: Bool? // only read: earlier versions had it for "All except these"
    var dnsMode: DNSMode?
    var dnsServers: String?
    var dnsDomains: String?
    /// A WireGuard tunnel. It uses only the name; its config is in the Keychain, because it has the private key.
    var wireGuard: Bool?

    var isWireGuard: Bool { wireGuard == true }

    /// What kind of VPN this is, for the profile list.
    var kind: String { isWireGuard ? "WireGuard" : vpnProtocol.shortTitle }

    var split: SplitMode {
        get { !splitEnabled ? .off : splitExclude == true ? .exclude : .include }
        set {
            splitEnabled = newValue != .off
            splitExclude = newValue == .exclude ? true : nil
        }
    }

    /// Until the user chooses, it is what earlier versions did: the server's DNS, but not with "Only these".
    var dns: DNSMode {
        get { dnsMode ?? (split == .include || split == .exclude && macDNS == true ? .mac : .server) }
        set { dnsMode = newValue }
    }

    var autoReconnect: Bool {
        get { reconnect ?? false }
        set { reconnect = newValue ? true : nil }
    }

    func request(password: String) -> ConnectRequest {
        ConnectRequest(server: server, username: username, password: password, vpnProtocol: vpnProtocol,
                       group: group, pin: pin, dtls: dtls,
                       split: split, entries: split == .off ? [] : SplitList(routes).entries, dns: dns,
                       dnsServers: dns == .custom ? Self.words(dnsServers) : [], dnsDomains: dns == .custom ? Self.words(dnsDomains) : [],
                       reconnect: autoReconnect)
    }

    private static func words(_ text: String?) -> [String] {
        (text ?? "").split { $0.isWhitespace || $0 == "," }.map(String.init)
    }

    func trimmed() -> Profile {
        var p = self
        for key in [\Profile.name, \.server, \.username, \.group, \.pin] {
            p[keyPath: key] = p[keyPath: key].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return p
    }
}

@MainActor
final class ProfileStore: ObservableObject {
    @Published private(set) var profiles: [Profile] = []
    private let file = URL.applicationSupportDirectory.appending(path: "OpenConnect/profiles.json")

    init() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        profiles = try JSONDecoder().decode([Profile].self, from: Data(contentsOf: file))
    }

    func save(_ profile: Profile) throws {
        var list = profiles
        if let i = list.firstIndex(where: { $0.id == profile.id }) { list[i] = profile } else { list.append(profile) }
        try write(list)
    }

    func delete(_ id: UUID) throws {
        try write(profiles.filter { $0.id != id })
        try Keychain.set(nil, for: id)
    }

    private func write(_ list: [Profile]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(list).write(to: file, options: .atomic)
        profiles = list
    }
}

enum Keychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            "Keychain: " + (SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")
        }
    }

    private static func query(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "OpenConnect", kSecAttrAccount: id.uuidString]
    }

    static func password(for id: UUID) throws -> String? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query(id).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return String(data: data, encoding: .utf8)
    }

    static func exists(_ id: UUID) -> Bool {
        SecItemCopyMatching(query(id) as CFDictionary, nil) == errSecSuccess
    }

    /// nil removes the password. For a WireGuard tunnel the "password" is the whole config.
    static func set(_ password: String?, for id: UUID) throws {
        guard let password else {
            let status = SecItemDelete(query(id) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        let value = [kSecValueData: Data(password.utf8)] as [CFString: Any]
        var status = SecItemUpdate(query(id) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(id).merging(value) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
