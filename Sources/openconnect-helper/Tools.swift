import Foundation
import OpenConnectCore
import SystemConfiguration

func say(_ line: String) {
    // write(2), not FileHandle: a closed pipe must not stop the clean disconnect.
    let bytes = Array((line + "\n").utf8)
    _ = bytes.withUnsafeBytes { write(1, $0.baseAddress, $0.count) }
}

/// Runs a system tool and returns what it prints, errors included.
@discardableResult
func run(_ path: String, _ arguments: [String]) -> String {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = output
    guard (try? process.run()) != nil else { return "" }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func routingTable(_ family: String = "inet") -> String { run("/usr/sbin/netstat", ["-rn", "-f", family]) }

/// False when the route was there before (or could not be added), so it is not ours to delete.
func addRoute(_ route: Route, _ target: [String]) -> Bool {
    let answer = run("/sbin/route", ["-n", "add", "-net", route.description] + target)
    return answer.contains("add net") && !answer.contains("File exists") && !answer.contains("not in table") && !answer.contains("unreachable")
}

/// The network changed: the route to the VPN server still leads to the earlier router. Removes it,
/// and with `renew` adds the one for the router in use.
func fixServerRoute(to address: String, renew: Bool) {
    let family = address.contains(":") ? "inet6" : "inet", table = routingTable(family)
    guard ServerRoute.isStale(address, in: table) else { return }
    say("The network changed. Removing the old route to \(address).")
    run("/sbin/route", ["-n", "delete", "-\(family)", "-host", address])
    if renew, let router = ServerRoute.router(in: table) {
        run("/sbin/route", ["-n", "add", "-\(family)", "-host", address, router.address])
    }
}

/// The IP addresses of a host name; an IP address gives itself.
func addresses(of host: String, family: Int32 = AF_UNSPEC) -> Set<String> {
    var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
    hints.ai_socktype = SOCK_STREAM
    hints.ai_family = family
    guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
    defer { freeaddrinfo(list) }
    var result = Set<String>()
    for info in sequence(first: list, next: { $0?.pointee.ai_next }) {
        guard let info = info?.pointee else { break }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
            result.insert(String(cString: name))
        }
    }
    return result
}

/// Looks up several names at the same time. Names without an answer are left out.
func lookUp(_ hosts: [String], _ find: @escaping (String) -> Set<String>) -> [String: Set<String>] {
    let lock = NSLock()
    var result: [String: Set<String>] = [:]
    DispatchQueue.concurrentPerform(iterations: hosts.count) { i in
        let found = find(hosts[i])
        lock.withLock { if !found.isEmpty { result[hosts[i]] = found } }
    }
    return result
}

/// The networks this Mac is directly in. They never go through the VPN.
func localNetworks() -> [Route] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    func value(_ address: UnsafeMutablePointer<sockaddr>) -> UInt32 {
        address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
    }
    var result: [Route] = []
    for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
        guard let item = item?.pointee else { break }
        guard let address = item.ifa_addr, let mask = item.ifa_netmask, address.pointee.sa_family == UInt8(AF_INET),
              item.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
        let v = value(address)
        if let route = Route("\(v >> 24).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)/\(value(mask).nonzeroBitCount)") { result.append(route) }
    }
    return result
}

/// The DNS servers macOS uses now.
func macDNSServers() -> [String] {
    let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/DNS" as CFString) as? [String: Any]
    return state?["ServerAddresses"] as? [String] ?? []
}

/// The two DNS settings of a network service, as `networksetup` names them.
enum DNSSetting: String {
    case servers = "dnsservers", domains = "searchdomains"

    /// The file with the record that all helpers share.
    var record: String { self == .servers ? "dns" : "domains" }

    func set(_ values: [String], for service: String) {
        run("/usr/sbin/networksetup", ["-set\(rawValue)", service] + (values.isEmpty ? ["Empty"] : values))
    }
}

/// DNS servers set by hand, per network service. vpnc-script clears them when the VPN goes down.
func manualDNS(_ setting: DNSSetting = .servers) -> [String: [String]] {
    var result: [String: [String]] = [:]
    for line in run("/usr/sbin/networksetup", ["-listallnetworkservices"]).split(separator: "\n").dropFirst() where !line.hasPrefix("*") {
        result[String(line)] = run("/usr/sbin/networksetup", ["-get\(setting.rawValue)", String(line)])
            .split(separator: "\n").map(String.init).filter { !$0.contains(" ") }
    }
    return result
}

/// Asks these DNS servers only for these domains. It works as long as the result is kept, and macOS removes it
/// when this process ends, also after a crash.
func splitDNS(servers: [String], domains: [String]) throws -> SCDynamicStore {
    let name = "openconnect-\(getpid())"
    let values = [kSCPropNetDNSServerAddresses: servers, kSCPropNetDNSSupplementalMatchDomains: domains]
    guard let store = SCDynamicStoreCreate(nil, name as CFString, nil, nil),
          SCDynamicStoreAddTemporaryValue(store, "State:/Network/Service/\(name)/DNS" as CFString, values as CFDictionary)
    else { throw RequestError(message: "The DNS settings were not changed: \(String(cString: SCErrorString(SCError())))") }
    say("\(servers.joined(separator: ", ")) is used only for \(domains.joined(separator: ", ")).")
    return store
}

func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

/// Holds the lock until the caller closes the result, so only one helper at a time makes changes.
private func lock(_ name: String) -> Int32 {
    let file = open("/var/run/openconnect-\(name).lock", O_CREAT | O_RDWR, 0o600)
    flock(file, LOCK_EX)
    return file
}

/// Changes the DNS record that all helpers share. It is in /var/run, which is emptied when the Mac starts.
func editDNSState(_ setting: DNSSetting = .servers, _ change: (inout DNSState) -> Void) {
    let lock = lock("dns")
    defer { close(lock) }
    let file = URL(fileURLWithPath: "/var/run/openconnect-\(setting.record).json")
    var state = (try? JSONDecoder().decode(DNSState.self, from: Data(contentsOf: file))) ?? DNSState()
    change(&state)
    do { try JSONEncoder().encode(state).write(to: file, options: .atomic) } catch {
        say("The DNS settings were not recorded: \(error.localizedDescription)")
    }
}

/// Changes /etc/hosts, one helper at a time.
func editHosts(_ change: (String) -> String) {
    let lock = lock("hosts")
    defer { close(lock) }
    guard let old = try? String(contentsOfFile: "/etc/hosts", encoding: .utf8) else { return }
    let new = change(old)
    guard new != old else { return }
    do {
        // Through the real path, because /etc is a link and the file is replaced in one step.
        try Data(new.utf8).write(to: URL(fileURLWithPath: "/private/etc/hosts"), options: .atomic)
        chmod("/private/etc/hosts", 0o644)
        run("/usr/bin/dscacheutil", ["-flushcache"])
    } catch { say("/etc/hosts was not changed: \(error.localizedDescription)") }
}
