import CryptoKit
import Foundation

/// A WireGuard key: 32 bytes, written as base64 in a config and as hex for wireguard-go.
public struct WireGuardKey: Equatable {
    public let data: Data

    public init?(_ base64: String) {
        guard base64.utf8.count == 44, let data = Data(base64Encoded: base64), data.count == 32 else { return nil }
        self.data = data
    }

    public init() { data = Curve25519.KeyAgreement.PrivateKey().rawRepresentation }

    private init(data: Data) { self.data = data }

    /// Only for a private key.
    public var publicKey: WireGuardKey? {
        (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)).map { WireGuardKey(data: $0.publicKey.rawRepresentation) }
    }

    public var base64: String { data.base64EncodedString() }
    var hex: String { data.map { String(format: "%02x", $0) }.joined() }
}

/// A WireGuard config file (the wg-quick format).
public struct WireGuardConfig: Equatable {
    public struct Endpoint: Hashable {
        public let host: String
        public let port: UInt16
    }

    public struct Peer: Equatable {
        public var publicKey: WireGuardKey
        public var presharedKey: WireGuardKey?
        public var allowedIPs: [IPRange] = []
        public var endpoint: Endpoint?
        public var keepalive: UInt16?
    }

    public var privateKey: WireGuardKey
    public var addresses: [IPRange] = []
    public var dnsServers: [String] = []
    public var searchDomains: [String] = []
    public var mtu: Int?
    public var listenPort: UInt16?
    public var peers: [Peer] = []
    /// Commands in the file. They never run: the helper is root and works without a password.
    public var ignored: [String] = []

    public var allowedIPs: [IPRange] { peers.flatMap(\.allowedIPs) }

    /// The tunnel's DNS servers answer only for the domains in its DNS line, and the Mac's own servers for everything
    /// else. Without a domain, or when the whole internet goes through the tunnel, they answer for everything.
    public var usesSplitDNS: Bool {
        !dnsServers.isEmpty && !searchDomains.isEmpty && !allowedIPs.contains { $0.prefix <= 1 }
    }

    /// The text of a new tunnel, with a new private key.
    public static func empty() -> String { "[Interface]\nPrivateKey = \(WireGuardKey().base64)\n" }

    /// Two tunnels cannot be up together when an address belongs to both. Returns the first such pair.
    public func conflict(with other: WireGuardConfig) -> (own: IPRange, other: IPRange)? {
        for own in allowedIPs {
            if let hit = other.allowedIPs.first(where: { $0.overlaps(own) }) { return (own, hit) }
        }
        return nil
    }

    // MARK: Reading

    public init(_ text: String) throws {
        func fail(_ message: String) -> RequestError { RequestError(message: message) }
        var sections: [(name: String, values: [String: String])] = []
        var ignored: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                let name = line.lowercased()
                guard name == "[interface]" || name == "[peer]" else { throw fail("“\(line)” is not a known section.") }
                sections.append((name, [:]))
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { throw fail("“\(line)” is not a valid line.") }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard let section = sections.last else { throw fail("“\(name)” must come after [Interface].") }
            let key = name.lowercased(), isInterface = section.name == "[interface]"
            if isInterface, ["preup", "postup", "predown", "postdown", "saveconfig", "fwmark"].contains(key) {
                if !ignored.contains(name) { ignored.append(name) }
                continue
            }
            guard (isInterface ? Self.interfaceKeys : Self.peerKeys).contains(key) else { throw fail("“\(name)” is not supported in \(section.name).") }
            if let earlier = section.values[key] {
                guard ["address", "dns", "allowedips"].contains(key) else { throw fail("“\(name)” is there twice.") }
                sections[sections.count - 1].values[key] = earlier + "," + value
            } else {
                sections[sections.count - 1].values[key] = value
            }
        }

        let interfaces = sections.filter { $0.name == "[interface]" }
        guard interfaces.count == 1, let interface = interfaces.first?.values else { throw fail("The config needs exactly one [Interface].") }
        guard let text = interface["privatekey"], let key = WireGuardKey(text) else { throw fail("The PrivateKey is missing or not valid.") }
        privateKey = key
        self.ignored = ignored
        addresses = try Self.list(interface["address"]).map {
            guard let range = IPRange($0) else { throw fail("Address: “\($0)” is not an IP address.") }
            return range
        }
        for item in Self.list(interface["dns"]) {
            if let range = IPRange(item), !item.contains("/") { dnsServers.append(range.address) }
            else if Self.isDomain(item) { searchDomains.append(item) }
            else { throw fail("DNS: “\(item)” is not an IP address or a domain.") }
        }
        if let text = interface["mtu"] {
            guard let n = Self.number(text), (576...65535).contains(n) else { throw fail("The MTU is not valid.") }
            mtu = n
        }
        if let text = interface["listenport"] {
            guard let n = Self.number(text), let port = UInt16(exactly: n) else { throw fail("The ListenPort is not valid.") }
            listenPort = port
        }
        if let table = interface["table"], table.lowercased() != "auto" { throw fail("Table = \(table) is not supported.") }

        for values in sections.filter({ $0.name == "[peer]" }).map(\.values) {
            guard let text = values["publickey"], let key = WireGuardKey(text) else { throw fail("A peer's PublicKey is missing or not valid.") }
            guard !peers.contains(where: { $0.publicKey == key }) else { throw fail("Two peers have the same PublicKey.") }
            var peer = Peer(publicKey: key)
            if let text = values["presharedkey"] {
                guard let key = WireGuardKey(text) else { throw fail("The PresharedKey is not valid.") }
                peer.presharedKey = key
            }
            peer.allowedIPs = try Self.list(values["allowedips"]).map {
                guard let range = IPRange($0) else { throw fail("AllowedIPs: “\($0)” is not an IP address or network.") }
                return range.network
            }
            if let text = values["endpoint"] {
                guard let endpoint = Self.endpoint(text) else { throw fail("Endpoint: “\(text)” must look like vpn.example.com:51820.") }
                peer.endpoint = endpoint
            }
            if let text = values["persistentkeepalive"], text.lowercased() != "off" {
                guard let n = Self.number(text), let seconds = UInt16(exactly: n) else { throw fail("The PersistentKeepalive is not valid.") }
                peer.keepalive = seconds
            }
            peers.append(peer)
        }
    }

    private static let interfaceKeys: Set = ["privatekey", "address", "dns", "mtu", "listenport", "table"]
    private static let peerKeys: Set = ["publickey", "presharedkey", "allowedips", "endpoint", "persistentkeepalive"]

    private static func list(_ text: String?) -> [String] {
        (text ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func number(_ text: String) -> Int? {
        text.count <= 5 && text.allSatisfy { $0.isASCII && $0.isNumber } ? Int(text) : nil
    }

    /// One label is enough here, e.g. "lan".
    private static func isDomain(_ text: String) -> Bool { SplitList.isHost("x." + text) }

    private static func endpoint(_ text: String) -> Endpoint? {
        guard let colon = text.lastIndex(of: ":"), let n = number(String(text[text.index(after: colon)...])),
              let port = UInt16(exactly: n), port > 0 else { return nil }
        var host = String(text[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
            guard IPRange(host)?.isIPv6 == true, !host.contains("/") else { return nil }
        } else {
            guard IPRange(host).map({ !$0.isIPv6 && !host.contains("/") }) ?? isDomain(host) else { return nil }
        }
        return Endpoint(host: host, port: port)
    }

    // MARK: wireguard-go

    /// The `set` command for wireguard-go. `resolved` has the IP address of each endpoint's host.
    public func setCommand(resolved: [String: String]) -> String {
        var lines = ["set=1", "private_key=\(privateKey.hex)", "replace_peers=true"]
        if let listenPort { lines.append("listen_port=\(listenPort)") }
        for peer in peers {
            lines.append("public_key=\(peer.publicKey.hex)")
            if let key = peer.presharedKey { lines.append("preshared_key=\(key.hex)") }
            if let endpoint = peer.endpoint, let ip = resolved[endpoint.host] {
                lines.append("endpoint=\(ip.contains(":") ? "[\(ip)]" : ip):\(endpoint.port)")
            }
            lines.append("persistent_keepalive_interval=\(peer.keepalive ?? 0)")
            lines.append("replace_allowed_ips=true")
            lines += peer.allowedIPs.map { "allowed_ip=\($0.description)" }
        }
        return lines.joined(separator: "\n") + "\n\n"
    }
}

/// What the app sends to the root helper to start a WireGuard tunnel. The helper reads the config again itself.
public struct WireGuardRequest: Codable {
    public var config: String
    public init(config: String) { self.config = config }
}
