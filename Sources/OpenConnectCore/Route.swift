import Foundation

/// An IPv4 network that goes through the VPN, e.g. 10.20.30.0/24 or a single address.
public struct Route: Equatable {
    public let network: UInt32
    public let prefix: Int

    public init?(_ text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 2, let address = Route.parseAddress(parts[0]) else { return nil }
        var prefix = 32
        if parts.count == 2 {
            guard let p = Route.parseNumber(parts[1], max: 32), p > 0 else { return nil }
            prefix = p
        }
        let network = address & Route.mask(prefix)
        // vpnc-script reads network 0.0.0.0 as "everything", whatever the prefix is.
        guard network != 0 else { return nil }
        self.network = network
        self.prefix = prefix
    }

    public var address: String { Route.format(network) }
    public var netmask: String { Route.format(Route.mask(prefix)) }
    public var description: String { "\(address)/\(prefix)" }

    /// Splits text on spaces, commas and new lines. `invalid` holds the entries that are not IPv4 routes.
    public static func parseList(_ text: String) -> (routes: [Route], invalid: [String]) {
        var routes: [Route] = [], invalid: [String] = []
        for item in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
            if let route = Route(String(item)) {
                if !routes.contains(route) { routes.append(route) }
            } else {
                invalid.append(String(item))
            }
        }
        return (routes, invalid)
    }

    private static func mask(_ prefix: Int) -> UInt32 { UInt32.max << UInt32(32 - prefix) }

    private static func format(_ v: UInt32) -> String {
        "\(v >> 24).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)"
    }

    private static func parseNumber(_ s: Substring, max: Int) -> Int? {
        guard (1...3).contains(s.count), s.allSatisfy({ $0.isASCII && $0.isNumber }),
              let n = Int(s), n <= max else { return nil }
        return n
    }

    private static func parseAddress(_ s: Substring) -> UInt32? {
        let octets = s.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        var value: UInt32 = 0
        for octet in octets {
            guard let n = parseNumber(octet, max: 255) else { return nil }
            value = value << 8 | UInt32(n)
        }
        return value
    }
}
