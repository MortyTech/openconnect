import Foundation

/// The splitter: vpnc-script takes its routes from the environment, so the server's routes and
/// DNS are replaced with the user's own list before it runs.
public enum Splitter {
    public static let routesKey = "OPENCONNECT_ROUTES"

    public static func environment(_ base: [String: String]) -> [String: String] {
        guard let list = base[routesKey] else { return base }
        let dropped = ["CISCO_SPLIT_", "CISCO_IPV6_SPLIT_", "CISCO_DEF_DOMAIN", "INTERNAL_IP6_",
                       "INTERNAL_IP4_DNS", "INTERNAL_IP4_NBNS", "INTERNAL_IP4_NET"]
        var env = base.filter { key, _ in !dropped.contains { key.hasPrefix($0) } }
        let routes = Route.parseList(list).routes
        env["CISCO_SPLIT_INC"] = String(routes.count)
        for (i, route) in routes.enumerated() {
            env["CISCO_SPLIT_INC_\(i)_ADDR"] = route.address
            env["CISCO_SPLIT_INC_\(i)_MASK"] = route.netmask
            env["CISCO_SPLIT_INC_\(i)_MASKLEN"] = String(route.prefix)
        }
        return env
    }
}
