import Foundation
import OpenConnectCore
import SystemConfiguration

/// What the splitter needs besides vpnc-script: routes for host names and for exceptions, names in
/// /etc/hosts, and the user's own DNS settings. Everything is undone in `finish`.
final class Network {
    private let request: ConnectRequest, list: SplitList
    private let queue = DispatchQueue(label: "network")
    private var vpnDNS: [String] = []
    private var finished = false
    /// vpnc-script changes the Mac's DNS servers.
    private var changesDNS: Bool { request.dns == .server }
    /// Keeps the user's own DNS in use.
    private var dnsStore: SCDynamicStore?
    // Exceptions: the routes that were added, the router they lead to, and the addresses found so far.
    private var exceptions: [Route] = []
    private var router = ""
    private var found: [String: Set<String>] = [:]

    init(_ request: ConnectRequest) {
        self.request = request
        list = SplitList(request.split == .off ? "" : request.entries.joined(separator: " "))
    }

    /// Before openconnect starts.
    func prepare() {
        editHosts { HostsFile.removing(from: $0) { !isAlive($0) } } // left by a helper that was killed
        if changesDNS { editDNSState { $0.join(pid: getpid(), current: manualDNS(), isAlive: isAlive) } }
        if request.split == .exclude { found = lookUp(list.hosts) { addresses(of: $0, family: AF_INET) } }
    }

    /// Follows the output of openconnect and of the script.
    func read(_ line: String) {
        if line.hasPrefix(HelperEvent.dnsServersMark) {
            let servers = line.dropFirst(HelperEvent.dnsServersMark.count).split(separator: " ").map(String.init).filter { Route($0) != nil }
            queue.async {
                self.vpnDNS = servers
                if self.changesDNS { editDNSState { $0.connected(pid: getpid(), servers: servers, current: manualDNS()) } }
            }
        }
        guard let event = HelperEvent(line: line) else { return }
        if case .connected = event, request.dns == .custom {
            queue.async {
                guard !self.finished, self.dnsStore == nil else { return }
                do { self.dnsStore = try splitDNS(servers: self.request.dnsServers, domains: self.request.dnsDomains) } catch {
                    say((error as? RequestError)?.message ?? error.localizedDescription)
                }
            }
        }
        switch (request.split, event) {
        case (.include, .connected(_, let interface)):
            guard interface.hasPrefix("utun"), !list.hosts.isEmpty else { return }
            // Not in the script: the tunnel passes traffic only after the script has ended.
            DispatchQueue.global().async { self.routeHosts(through: interface) }
        case (.exclude, .connected):
            queue.async { self.updateExceptions() }
            DispatchQueue.global().async {
                // Again, because the VPN's DNS can give other addresses.
                let more = lookUp(self.list.hosts) { addresses(of: $0, family: AF_INET) }
                self.queue.async {
                    self.found.merge(more) { $0.union($1) }
                    self.updateExceptions()
                    for host in self.list.hosts where self.found[host] == nil { say("\(host) was not found, so it is not an exception.") }
                }
            }
        case (.exclude, _): queue.async { self.updateExceptions() }
        default: break
        }
    }

    /// "Only these": asks the user's own DNS or the VPN's first, because it can know names that nobody else knows.
    private func routeHosts(through interface: String) {
        let servers = queue.sync { Array((request.dnsServers + vpnDNS).prefix(2)) }
        // The servers are often outside the list, so they get a route for the time of the questions.
        let temporary = servers.compactMap(Route.init).filter { addRoute($0, ["-interface", interface]) }
        let inside = lookUp(list.hosts) { host in
            for server in servers {
                let answer = run("/usr/bin/dig", ["+short", "+time=2", "+tries=2", "@\(server)", host, "A"])
                let found = answer.split(separator: "\n").map(String.init).filter { Route($0)?.prefix == 32 && !$0.contains("/") }
                if !found.isEmpty { return Set(found) }
            }
            return []
        }
        let outside = lookUp(list.hosts) { addresses(of: $0, family: AF_INET) }
        temporary.forEach { run("/sbin/route", ["-n", "delete", "-net", $0.description, "-interface", interface]) }

        queue.async {
            guard !self.finished else { return }
            var names: [(address: String, host: String)] = []
            for host in self.list.hosts {
                guard let found = (inside[host] ?? outside[host])?.sorted() else {
                    say("\(host) was not found, so it does not go through the VPN.")
                    continue
                }
                // These routes go away together with the interface.
                for route in found.compactMap(Route.init) { _ = addRoute(route, ["-interface", interface]) }
                if let inside = inside[host], inside != outside[host] { names += found.map { ($0, host) } }
                say("\(host) goes through the VPN: \(found.joined(separator: ", "))")
            }
            editHosts { HostsFile.adding(names, pid: getpid(), to: $0) }
        }
    }

    /// "All except these": leads the exceptions to the router. Called again when the network changes.
    private func updateExceptions() {
        guard !finished, let now = ServerRoute.router(in: routingTable())?.address else { return }
        if now != router { removeExceptions() }
        router = now
        let hosts = list.hosts.flatMap { found[$0] ?? [] }, dns = request.dns == .server ? [] : macDNSServers()
        let local = localNetworks()
        for route in list.routes + (hosts + dns).compactMap(Route.init)
        where !exceptions.contains(route) && !local.contains(where: { $0.contains(route) }) {
            if addRoute(route, [now]) { exceptions.append(route) }
        }
    }

    private func removeExceptions() {
        exceptions.forEach { run("/sbin/route", ["-n", "delete", "-net", $0.description, router]) }
        exceptions = []
    }

    /// After openconnect has ended.
    func finish() {
        queue.sync {
            finished = true
            dnsStore = nil
            removeExceptions()
            editHosts { HostsFile.removing(from: $0) { $0 == getpid() } }
            guard changesDNS else { return }
            editDNSState { state in
                for (service, servers) in state.leave(pid: getpid(), current: manualDNS(), isAlive: isAlive) {
                    DNSSetting.servers.set(servers, for: service)
                }
            }
        }
    }
}
