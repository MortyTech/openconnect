import Foundation

public enum VPNProtocol: String, Codable, CaseIterable {
    case anyconnect, nc, gp, pulse, f5, fortinet, array

    public var title: String {
        switch self {
        case .anyconnect: "Cisco AnyConnect / ocserv"
        case .nc: "Juniper Network Connect"
        case .gp: "Palo Alto GlobalProtect"
        case .pulse: "Pulse Connect Secure"
        case .f5: "F5 BIG-IP"
        case .fortinet: "Fortinet"
        case .array: "Array Networks"
        }
    }

    /// For the profile list.
    public var shortTitle: String {
        switch self {
        case .anyconnect: "Cisco AnyConnect"
        case .nc: "Juniper"
        case .gp: "GlobalProtect"
        case .pulse: "Pulse Secure"
        case .f5, .fortinet, .array: title
        }
    }
}

/// Who looks up names while the VPN is up.
public enum DNSMode: String, Codable, CaseIterable {
    /// The DNS servers that the VPN server sends.
    case server
    /// The Mac's own. What the server sends is not used.
    case mac
    /// The user's own DNS servers for the user's own domains, and the Mac's for everything else.
    case custom
}

public struct RequestError: Error, Equatable {
    public let message: String
    public init(message: String) { self.message = message }
}

/// What the app sends to the root helper. The helper runs without asking for a password,
/// so every value is checked here again before it becomes an openconnect argument.
public struct ConnectRequest: Codable {
    public var server: String
    public var username: String
    public var password: String
    public var vpnProtocol: VPNProtocol
    public var group: String
    public var pin: String
    public var dtls: Bool
    public var split: SplitMode
    /// The splitter's IPs, networks and host names.
    public var entries: [String]
    public var dns: DNSMode
    /// Only for `custom`: IPv4 addresses, and the domains they are asked for.
    public var dnsServers: [String]
    public var dnsDomains: [String]
    /// The app watches the tunnel and dials again. Off: plain openconnect, as in a terminal.
    public var reconnect: Bool

    public init(server: String, username: String, password: String, vpnProtocol: VPNProtocol = .anyconnect,
                group: String = "", pin: String = "", dtls: Bool = false, split: SplitMode = .off,
                entries: [String] = [], dns: DNSMode = .server,
                dnsServers: [String] = [], dnsDomains: [String] = [], reconnect: Bool = false) {
        self.server = server
        self.username = username
        self.password = password
        self.vpnProtocol = vpnProtocol
        self.group = group
        self.pin = pin
        self.dtls = dtls
        self.split = split
        self.entries = entries
        self.dns = dns
        self.dnsServers = dnsServers
        self.dnsDomains = dnsDomains
        self.reconnect = reconnect
    }

    public static func isValidServer(_ s: String) -> Bool {
        s.range(of: #"\A(https://)?[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]{1,5})?(/[A-Za-z0-9._~%/-]*)?\z"#,
                options: .regularExpression) != nil
    }

    public static func isValidPin(_ s: String) -> Bool {
        s.range(of: #"\Apin-sha256:[A-Za-z0-9+/]{43}=\z"#, options: .regularExpression) != nil
    }

    /// One label is enough here, e.g. "lan".
    static func isDomain(_ s: String) -> Bool { SplitList.isHost("x." + s) }

    static func isPlainText(_ s: String) -> Bool {
        !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    public func validate() throws {
        guard Self.isValidServer(server) else { throw RequestError(message: "The server address is not valid.") }
        guard !username.isEmpty, Self.isPlainText(username) else { throw RequestError(message: "The username is not valid.") }
        guard !password.isEmpty, Self.isPlainText(password) else { throw RequestError(message: "The password is not valid.") }
        guard Self.isPlainText(group) else { throw RequestError(message: "The group is not valid.") }
        guard pin.isEmpty || Self.isValidPin(pin) else { throw RequestError(message: "The certificate fingerprint is not valid.") }
        if dns == .custom {
            if let bad = dnsServers.first(where: { $0.contains("/") || Route($0) == nil }) { throw RequestError(message: "DNS: “\(bad)” is not an IPv4 address.") }
            if let bad = dnsDomains.first(where: { !Self.isDomain($0) }) { throw RequestError(message: "DNS: “\(bad)” is not a domain.") }
            guard !dnsServers.isEmpty, !dnsDomains.isEmpty else { throw RequestError(message: "Your own DNS needs at least one server and one domain.") }
        }
        guard split != .off else { return }
        guard entries.allSatisfy({ let list = SplitList($0); return list.invalid.isEmpty && list.entries.count == 1 }) else {
            throw RequestError(message: "The splitter's list is not valid.")
        }
        guard split == .exclude || !entries.isEmpty else {
            throw RequestError(message: "The splitter needs at least one IP, network or host name.")
        }
    }

    /// --force-dpd: when nothing arrives, ask the server if it is still there, also when it does not request
    /// that. It keeps an idle connection open and finds a dead one, which openconnect then resumes.
    public func openconnectArguments(script: String) -> [String] {
        var args = ["--non-inter", "--passwd-on-stdin", "--force-dpd=\(reconnect ? 15 : 30)", "--protocol=\(vpnProtocol.rawValue)",
                    "--user=\(username)", "--script=\(script)"]
        if !group.isEmpty { args.append("--authgroup=\(group)") }
        if !pin.isEmpty { args.append("--servercert=\(pin)") }
        if !dtls { args.append("--no-dtls") }
        return args + ["--", server]
    }
}
