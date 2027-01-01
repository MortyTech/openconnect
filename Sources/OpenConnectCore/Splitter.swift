import Foundation

public enum SplitMode: String, Codable, CaseIterable {
    /// The VPN server decides.
    case off
    /// Only the list goes through the VPN.
    case include
    /// Everything except the list goes through the VPN.
    case exclude
}

/// The splitter: vpnc-script takes its routes from the environment, so the server's routes and
/// DNS are replaced with the user's own choice before it runs. Host names and exceptions are
/// added by the helper when the VPN is up.
public enum Splitter {
    static let modeKey = "OPENCONNECT_SPLIT", routesKey = "OPENCONNECT_ROUTES", dnsKey = "OPENCONNECT_DNS",
               dnsServersKey = "OPENCONNECT_DNS_SERVERS"

    /// Every address, in parts. They win against the default route without replacing it, so the way
    /// around the VPN stays known, also when the Mac changes networks.
    static let everything = ["1.0.0.0/8", "2.0.0.0/7", "4.0.0.0/6", "8.0.0.0/5", "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/2", "128.0.0.0/1"]

    /// What the helper gives to openconnect, which passes it on to the script.
    public static func settings(for request: ConnectRequest) -> [String: String] {
        var settings = [dnsKey: request.dns == .server ? "vpn" : "mac"]
        if request.dns == .custom { settings[dnsServersKey] = request.dnsServers.joined(separator: " ") }
        guard request.split != .off else { return settings }
        let routes = request.split == .include ? SplitList(request.entries.joined(separator: " ")).routes.map(\.description) : everything
        return settings.merging([modeKey: request.split.rawValue, routesKey: routes.joined(separator: " ")]) { $1 }
    }

    public static func environment(_ base: [String: String]) -> [String: String] {
        let mode = base[modeKey].flatMap(SplitMode.init) ?? .off
        var dropped: [String] = [], added: [Route] = []
        if mode != .off {
            dropped += ["CISCO_SPLIT_", "CISCO_IPV6_SPLIT_", "INTERNAL_IP4_NBNS", "INTERNAL_IP4_NET"]
            added = SplitList(base[routesKey] ?? "").routes
        }
        if mode == .include { dropped.append("INTERNAL_IP6_") }
        if base[dnsKey] == "mac" { dropped += ["CISCO_DEF_DOMAIN", "CISCO_SPLIT_DNS", "INTERNAL_IP4_DNS", "INTERNAL_IP6_DNS"] }
        var env = base.filter { key, _ in !dropped.contains { key.hasPrefix($0) } }
        // DNS servers are asked through the VPN, also when the routes do not include them.
        // Without a list from the server everything goes through the VPN already.
        if mode != .off || base["CISCO_SPLIT_INC"] != nil {
            let sent = mode == .include && base[dnsKey] == "vpn" ? base["INTERNAL_IP4_DNS"] ?? "" : ""
            for server in SplitList((base[dnsServersKey] ?? "") + " " + sent).routes where !added.contains(where: { $0.contains(server) }) { added.append(server) }
        }
        if mode != .off || !added.isEmpty {
            let first = env["CISCO_SPLIT_INC"].flatMap { Int($0) } ?? 0
            env["CISCO_SPLIT_INC"] = String(first + added.count)
            for (i, route) in added.enumerated() {
                env["CISCO_SPLIT_INC_\(first + i)_ADDR"] = route.address
                env["CISCO_SPLIT_INC_\(first + i)_MASK"] = route.netmask
                env["CISCO_SPLIT_INC_\(first + i)_MASKLEN"] = String(route.prefix)
            }
        }
        return env
    }
}
