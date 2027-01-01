import Foundation

/// An IPv4 or IPv6 address with its network size, e.g. 10.0.0.2/24, fd00::/8 or 0.0.0.0/0.
public struct IPRange: Equatable {
    public let bytes: [UInt8]
    public let prefix: Int

    public var isIPv6: Bool { bytes.count == 16 }

    /// Without a prefix it is a single address.
    public init?(_ text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 2, let bytes = Self.parse(String(parts[0])) else { return nil }
        var prefix = bytes.count * 8
        if parts.count == 2 {
            guard (1...3).contains(parts[1].count), parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let n = Int(parts[1]), n <= prefix else { return nil }
            prefix = n
        }
        self.init(bytes: bytes, prefix: prefix)
    }

    private init(bytes: [UInt8], prefix: Int) {
        self.bytes = bytes
        self.prefix = prefix
    }

    /// The same range with the host part set to zero.
    public var network: IPRange {
        IPRange(bytes: bytes.enumerated().map { i, byte in
            let bits = min(max(prefix - i * 8, 0), 8)
            return byte & UInt8(truncatingIfNeeded: 0xFF00 >> bits)
        }, prefix: prefix)
    }

    /// True when at least one address is in both.
    public func overlaps(_ other: IPRange) -> Bool {
        guard isIPv6 == other.isIPv6 else { return false }
        let common = min(prefix, other.prefix)
        return IPRange(bytes: bytes, prefix: common).network == IPRange(bytes: other.bytes, prefix: common).network
    }

    public var address: String {
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(isIPv6 ? AF_INET6 : AF_INET, bytes, &text, socklen_t(text.count))
        return String(cString: text)
    }

    public var description: String { "\(address)/\(prefix)" }

    /// What to give to `route`. The whole internet is given as two halves: they win against the default
    /// route without replacing it, so the way around the tunnel stays known.
    public var routes: [String] {
        guard prefix == 0 else { return [network.description] }
        return isIPv6 ? ["::/1", "8000::/1"] : ["0.0.0.0/1", "128.0.0.0/1"]
    }

    private static func parse(_ text: String) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: 4)
        if inet_pton(AF_INET, text, &bytes) == 1 { return bytes }
        bytes = [UInt8](repeating: 0, count: 16)
        return inet_pton(AF_INET6, text, &bytes) == 1 ? bytes : nil
    }
}
