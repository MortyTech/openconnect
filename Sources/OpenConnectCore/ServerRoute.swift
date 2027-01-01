import Foundation

/// vpnc-script pins the VPN server to the router of the network in use (a host route). After a change
/// of network it looks for that route at the new router and does not find it. The old route stays,
/// and every new connection fails until the Mac is back in the first network.
public enum ServerRoute {
    /// The host in an openconnect server address such as https://vpn.example.com:8443/group.
    public static func host(of server: String) -> String {
        let rest = server.hasPrefix("https://") ? server.dropFirst(8) : Substring(server)
        return String(rest.prefix { $0 != ":" && $0 != "/" })
    }

    /// Reads `netstat -rn`: does the server's host route lead to another router than the default route?
    /// Without a network there is nothing to compare with, so the route stays.
    public static func isStale(_ address: String, in table: String) -> Bool {
        guard let current = router(in: table), let pinned = rows(table).first(where: { $0[0] == address && $0[2].contains("G") && $0[2].contains("S") })
        else { return false }
        return pinned[1] != current.address || pinned[3] != current.interface
    }

    /// Is there a host route to this address through this router?
    public static func isPinned(_ address: String, to router: (address: String, interface: String), in table: String) -> Bool {
        rows(table).contains { $0[0] == address && $0[1] == router.address && $0[3] == router.interface && $0[2].contains("S") }
    }

    /// The router of the network in use, not of a VPN.
    public static func router(in table: String) -> (address: String, interface: String)? {
        rows(table).first {
            $0[0] == "default" && !$0[1].hasPrefix("link#") && !$0[3].hasPrefix("utun") && !$0[3].hasPrefix("ipsec")
        }.map { (String($0[1]), String($0[3])) }
    }

    private static func rows(_ table: String) -> [[Substring]] {
        table.split(separator: "\n").map { $0.split(separator: " ") }.filter { $0.count >= 4 }
    }
}
