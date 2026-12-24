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
        let rows = table.split(separator: "\n").map { $0.split(separator: " ") }.filter { $0.count >= 4 }
        guard let pinned = rows.first(where: { $0[0] == address && $0[2].contains("G") && $0[2].contains("S") }),
              let current = rows.first(where: {
                  $0[0] == "default" && !$0[1].hasPrefix("link#") && !$0[3].hasPrefix("utun") && !$0[3].hasPrefix("ipsec")
              })
        else { return false }
        return pinned[1] != current[1] || pinned[3] != current[3]
    }
}
