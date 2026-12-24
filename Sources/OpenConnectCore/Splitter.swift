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
    static let modeKey = "OPENCONNECT_SPLIT", routesKey = "OPENCONNECT_ROUTES", dnsKey = "OPENCONNECT_DNS"

    /// Every address, in parts. They win against the default route without replacing it, so the way
    /// around the VPN stays known, also when the Mac changes networks.
    static let everything = ["1.0.0.0/8", "2.0.0.0/7", "4.0.0.0/6", "8.0.0.0/5", "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/2", "128.0.0.0/1"]

    /// What the helper gives to openconnect, which passes it on to the script.
    public static func settings(for request: ConnectRequest) -> [String: String] {
        guard request.split != .off else { return [:] }
        let routes = request.split == .include ? SplitList(request.entries.joined(separator: " ")).routes.map(\.description) : everything
        return [modeKey: request.split.rawValue, routesKey: routes.joined(separator: " "),
                dnsKey: request.split == .exclude && request.vpnDNS ? "vpn" : "mac"]
    }

    public static func environment(_ base: [String: String]) -> [String: String] {
        guard let mode = base[modeKey].flatMap(SplitMode.init), mode != .off else { return base }
        var dropped = ["CISCO_SPLIT_", "CISCO_IPV6_SPLIT_", "INTERNAL_IP4_NBNS", "INTERNAL_IP4_NET"]
        if mode == .include { dropped.append("INTERNAL_IP6_") }
        if base[dnsKey] != "vpn" { dropped += ["CISCO_DEF_DOMAIN", "INTERNAL_IP4_DNS", "INTERNAL_IP6_DNS"] }
        var env = base.filter { key, _ in !dropped.contains { key.hasPrefix($0) } }
        let routes = SplitList(base[routesKey] ?? "").routes
        env["CISCO_SPLIT_INC"] = String(routes.count)
        for (i, route) in routes.enumerated() {
            env["CISCO_SPLIT_INC_\(i)_ADDR"] = route.address
            env["CISCO_SPLIT_INC_\(i)_MASK"] = route.netmask
            env["CISCO_SPLIT_INC_\(i)_MASKLEN"] = String(route.prefix)
        }
        return env
    }
}
