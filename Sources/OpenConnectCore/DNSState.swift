import Foundation

/// vpnc-script writes the VPN's DNS servers into the Mac's network services and clears them at the end.
/// Several VPNs can be up at the same time, so their helpers share this record. Without it, one VPN takes
/// the DNS servers of another for the user's own and brings them back when both are down.
public struct DNSState: Codable, Equatable {
    struct Holder: Codable, Equatable {
        let pid: Int32
        var services: [String] = []
        var servers: [String] = []
    }

    /// The user's own servers, per network service. Empty means: automatic.
    private(set) var original: [String: [String]] = [:]
    private(set) var holders: [Holder] = []

    public init() {}

    /// Before a VPN starts. `current`: the servers set now, per network service.
    public mutating func join(pid: Int32, current: [String: [String]], isAlive: (Int32) -> Bool) {
        // Holders that were killed count here too: their servers can still be set.
        original = current.reduce(into: [:]) { result, item in
            let isFromVPN = holders.contains { $0.services.contains(item.key) && $0.servers == item.value }
            result[item.key] = isFromVPN ? original[item.key] ?? [] : item.value
        }
        holders = holders.filter { $0.pid != pid && isAlive($0.pid) } + [Holder(pid: pid)]
    }

    /// After the script has set this VPN's servers.
    public mutating func connected(pid: Int32, servers: [String], current: [String: [String]]) {
        guard !servers.isEmpty, let i = holders.firstIndex(where: { $0.pid == pid }) else { return }
        holders[i].servers = servers
        holders[i].services = current.filter { $0.value == servers }.keys.sorted()
    }

    /// After a VPN has ended. Returns the servers to set: those of a VPN that is still up, or the user's own.
    /// Only what the script did is undone: a change made by the user in the meantime stays.
    public mutating func leave(pid: Int32, current: [String: [String]], isAlive: (Int32) -> Bool) -> [String: [String]] {
        guard let own = holders.first(where: { $0.pid == pid }) else { return [:] }
        holders = holders.filter { $0.pid != pid && isAlive($0.pid) }
        var changes: [String: [String]] = [:]
        for (service, servers) in original {
            let wanted = holders.last { $0.services.contains(service) }?.servers ?? servers
            guard let now = current[service], now != wanted, now.isEmpty || now == own.servers else { continue }
            changes[service] = wanted
        }
        return changes
    }
}
