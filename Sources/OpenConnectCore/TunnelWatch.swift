import Foundation

/// Finds a tunnel that looks connected but is dead: packets go out and nothing comes back.
/// openconnect's own check (--force-dpd) only proves that the server answers, not that it passes traffic.
public struct TunnelWatch {
    public enum Action: Equatable { case none, reconnect, redial }

    private var last: (received: UInt32, sent: UInt32)?
    private var silentSince: Date?
    /// Actions taken since the last packet came in.
    private var strikes = 0

    public init() {}

    /// Call when the counters start again: a new connection, or waking from sleep.
    public mutating func restart() {
        last = nil
        silentSince = nil
    }

    public mutating func check(received: UInt32, sent: UInt32, now: Date) -> Action {
        guard let last else {
            self.last = (received, sent)
            return .none
        }
        if received != last.received {
            self.last = (received, sent)
            silentSince = nil
            strikes = 0
            return .none
        }
        let unanswered = sent &- last.sent // the counters wrap around
        guard unanswered > 0 else { return .none }
        let since = silentSince ?? now
        silentSince = since
        guard unanswered >= 5, now.timeIntervalSince(since) >= wait else { return .none }

        // First the quick way, which keeps the login. Then a new login. If the other side is simply
        // switched off neither helps, so the waits get longer.
        let action: Action = strikes == 0 ? .reconnect : .redial
        strikes += 1
        self.last = (received, sent)
        silentSince = nil
        return action
    }

    private var wait: TimeInterval { strikes < 2 ? 20 : min(20 * pow(2, Double(min(strikes, 6) - 1)), 600) }
}

/// Packet counters of a network interface.
public func packetCounters(of interface: String) -> (received: UInt32, sent: UInt32)? {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return nil }
    defer { freeifaddrs(first) }
    for entry in sequence(first: first, next: { $0?.pointee.ifa_next }) {
        guard let entry = entry?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
              let data = entry.ifa_data, String(cString: entry.ifa_name) == interface else { continue }
        let counters = data.assumingMemoryBound(to: if_data.self).pointee
        return (counters.ifi_ipackets, counters.ifi_opackets)
    }
    return nil
}
