import Foundation
import OpenConnectCore
import SystemConfiguration

/// One WireGuard tunnel: runs wireguard-go and sets addresses, routes and DNS, until stdin closes.
/// The routes through the tunnel go away together with its interface.
final class WireGuardTunnel {
    private let config: WireGuardConfig
    private let process = Process()
    /// Everything that changes the tunnel runs here, so stopping never meets a half-made change.
    private let queue = DispatchQueue(label: "tunnel")
    private var stopping = false
    private var signals: [DispatchSourceSignal] = []
    private var timer: DispatchSourceTimer?
    /// Peer addresses that the tunnel's own routes cover. They need a way around the tunnel.
    private var pinned: [String: (address: String, interface: String)] = [:]
    private var changedDNS: [DNSSetting] = []
    /// Holds the split DNS. macOS removes it when this process ends, also after a crash.
    private var dnsStore: SCDynamicStore?

    private init(_ config: WireGuardConfig) { self.config = config }

    static func main() -> Never {
        signal(SIGPIPE, SIG_IGN)
        guard let line = readLine(), let request = try? JSONDecoder().decode(WireGuardRequest.self, from: Data(line.utf8))
        else { fail("The connection request is not valid.") }
        do {
            try WireGuardTunnel(WireGuardConfig(request.config)).runUntilStopped()
        } catch { fail((error as? RequestError)?.message ?? error.localizedDescription) }
    }

    private func runUntilStopped() throws -> Never {
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { self.stop() }
            source.resume()
            signals.append(source)
        }
        Thread.detachNewThread {
            while readLine() != nil {}
            self.queue.async { self.stop() }
        }
        // Not in the queue: Disconnect must work while a name is looked up.
        let resolved = try resolveEndpoints()
        try queue.sync {
            do { try start(resolved) } catch {
                stop(status: nil)
                throw error
            }
        }
        process.waitUntilExit()
        queue.sync {
            guard !stopping else { return }
            stop(status: nil)
            fail("wireguard-go stopped.")
        }
        while true { sleep(60) } // stop() ends this process
    }

    // MARK: Start

    private func start(_ resolved: [String: String]) throws {
        if !config.ignored.isEmpty { say("Not used from the config: \(config.ignored.joined(separator: ", ")).") }
        let interface = try startWireGuard()
        try configure(interface, resolved)
        for range in config.addresses {
            let arguments = range.isIPv6 ? ["inet6", range.description, "alias"] : ["inet", range.description, range.address, "alias"]
            try check("ifconfig", run("/sbin/ifconfig", [interface] + arguments))
        }
        try check("ifconfig", run("/sbin/ifconfig", [interface, "mtu", String(config.mtu ?? defaultMTU()), "up"]))

        // First the way around the tunnel, then the tunnel's routes.
        for address in resolved.values.sorted() where config.allowedIPs.contains(where: { $0.overlaps(IPRange(address)!) }) {
            pinned[address] = ("", "")
        }
        pinPeers()
        for range in config.allowedIPs { try addRoutes(range, interface) }
        try setDNS()
        say(HelperEvent.connected(ip: config.addresses.first?.address ?? "", interface: interface).line)

        guard !pinned.isEmpty else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3)
        timer.setEventHandler { self.pinPeers() }
        timer.resume()
        self.timer = timer
    }

    private func check(_ tool: String, _ answer: String) throws {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { throw RequestError(message: "\(tool): \(text)") }
    }

    /// Before the tunnel is up, because its DNS server can be inside it.
    private func resolveEndpoints() throws -> [String: String] {
        let hosts = Set(config.peers.compactMap { $0.endpoint?.host })
        let found = lookUp(hosts.sorted()) { addresses(of: $0) }
        return try hosts.reduce(into: [:]) { result, host in
            // IPv4 first: an IPv6 address is of no use in a network without IPv6.
            guard let address = found[host]?.min(by: { ($0.contains(":") ? 1 : 0, $0) < ($1.contains(":") ? 1 : 0, $1) }) else {
                throw RequestError(message: "The address of \(host) was not found.")
            }
            result[host] = address
        }
    }

    private func startWireGuard() throws -> String {
        let nameFile = "/var/run/openconnect-wireguard-\(getpid())"
        unlink(nameFile)
        defer { unlink(nameFile) }
        let output = Pipe()
        process.executableURL = folder.appendingPathComponent("bin/wireguard-go")
        process.arguments = ["-f", "utun"]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LOG_LEVEL": "verbose", "WG_TUN_NAME_FILE": nameFile]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        do { try process.run() } catch { throw RequestError(message: "wireguard-go did not start: \(error.localizedDescription)") }
        Thread.detachNewThread { Self.log(output.fileHandleForReading) }

        for _ in 0..<100 where process.isRunning {
            if let name = try? String(contentsOfFile: nameFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            usleep(50_000)
        }
        throw RequestError(message: "wireguard-go did not create a tunnel.")
    }

    /// Only what helps to find a problem: handshakes and errors.
    private static func log(_ output: FileHandle) {
        var rest = Data()
        while true {
            let data = output.availableData
            if data.isEmpty { break }
            rest.append(data)
            while let end = rest.firstIndex(of: 10) {
                let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
                rest = Data(rest[(end + 1)...])
                if line.hasPrefix("ERROR") || line.contains("andshake") { say(line) }
            }
        }
    }

    /// Gives keys and peers to wireguard-go through its socket, which only root can open.
    private func configure(_ interface: String, _ resolved: [String: String]) throws {
        let path = "/var/run/wireguard/\(interface).sock"
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw RequestError(message: "The interface name is not valid.") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        for _ in 0..<100 where process.isRunning {
            let file = socket(AF_UNIX, SOCK_STREAM, 0)
            defer { close(file) }
            let size = socklen_t(MemoryLayout<sockaddr_un>.size)
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(file, $0, size) == 0 }
            }
            guard connected else {
                usleep(50_000)
                continue
            }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(file, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
            try handle.write(contentsOf: Data(config.setCommand(resolved: resolved).utf8))
            var answer = Data()
            while !answer.contains(10), let more = try handle.read(upToCount: 1), !more.isEmpty { answer += more }
            guard String(decoding: answer, as: UTF8.self) == "errno=0\n" else { throw RequestError(message: "wireguard-go did not accept the config.") }
            return
        }
        throw RequestError(message: "wireguard-go does not answer.")
    }

    /// Like WireGuard's own app: the network's size minus the 80 bytes that WireGuard adds.
    private func defaultMTU() -> Int {
        guard let interface = ServerRoute.router(in: routingTable())?.interface else { return 1420 }
        let words = run("/sbin/ifconfig", [interface]).split(whereSeparator: \.isWhitespace)
        guard let i = words.firstIndex(of: "mtu"), i + 1 < words.count, let size = Int(words[i + 1]) else { return 1420 }
        return min(max(size - 80, 1280), 1420)
    }

    private func addRoutes(_ range: IPRange, _ interface: String) throws {
        let family = range.isIPv6 ? "-inet6" : "-inet"
        for route in range.routes {
            let answer = run("/sbin/route", ["-n", "add", family, "-net", route, "-interface", interface])
            guard answer.contains("File exists") || !answer.contains("add net") || answer.contains("not in table") || answer.contains("unreachable") else { continue }
            // The interface's own address can have made this route already.
            let owner = run("/sbin/route", ["-n", "get", family, "-net", route]).split(separator: "\n")
                .first { $0.contains("interface:") }?.split(separator: " ").last.map(String.init)
            if owner == interface { continue }
            guard answer.contains("File exists") else { throw RequestError(message: "The route \(route) was not added: \(answer)") }
            throw RequestError(message: "\(range.description) is already used by another connection\(owner.map { " (\($0))" } ?? "").")
        }
    }

    // MARK: The way around the tunnel

    /// Leads the peers to the router. Called again and again, because the Mac can change networks.
    private func pinPeers() {
        guard !stopping else { return }
        for (address, old) in pinned {
            let family = address.contains(":") ? "inet6" : "inet", table = routingTable(family)
            guard let now = ServerRoute.router(in: table), !ServerRoute.isPinned(address, to: now, in: table) else { continue }
            if !old.address.isEmpty { deletePin(address) }
            // False when somebody else made the same route, so it is not ours to delete.
            let answer = run("/sbin/route", ["-n", "add", "-\(family)", "-host", address, now.address])
            if answer.contains("add host"), !answer.contains("File exists") { pinned[address] = now }
        }
    }

    private func deletePin(_ address: String) {
        run("/sbin/route", ["-n", "delete", address.contains(":") ? "-inet6" : "-inet", "-host", address])
        pinned[address] = ("", "")
    }

    // MARK: DNS

    private func setDNS() throws {
        if config.usesSplitDNS {
            let name = "openconnect-\(getpid())"
            let values = [kSCPropNetDNSServerAddresses: config.dnsServers, kSCPropNetDNSSupplementalMatchDomains: config.searchDomains]
            guard let store = SCDynamicStoreCreate(nil, name as CFString, nil, nil),
                  SCDynamicStoreAddTemporaryValue(store, "State:/Network/Service/\(name)/DNS" as CFString, values as CFDictionary)
            else { throw RequestError(message: "The DNS settings were not changed: \(String(cString: SCErrorString(SCError())))") }
            dnsStore = store
            say("\(config.dnsServers.joined(separator: ", ")) is used only for \(config.searchDomains.joined(separator: ", ")).")
            return
        }
        for (setting, values) in [(DNSSetting.servers, config.dnsServers), (.domains, config.searchDomains)] where !values.isEmpty {
            changedDNS.append(setting)
            editDNSState(setting) { state in
                let current = manualDNS(setting)
                state.join(pid: getpid(), current: current, isAlive: isAlive)
                current.keys.forEach { setting.set(values, for: $0) }
                state.connected(pid: getpid(), servers: values, current: manualDNS(setting))
            }
        }
    }

    // MARK: Stop

    /// Puts everything back. With a status it also ends the helper.
    private func stop(status: Int32? = 0) {
        guard !stopping else { return }
        stopping = true
        timer?.cancel()
        for (address, router) in pinned where !router.address.isEmpty { deletePin(address) }
        for setting in changedDNS {
            editDNSState(setting) { state in
                for (service, values) in state.leave(pid: getpid(), current: manualDNS(setting), isAlive: isAlive) { setting.set(values, for: service) }
            }
        }
        if process.isRunning {
            process.terminate() // wireguard-go removes the interface
            for _ in 0..<60 where process.isRunning { usleep(50_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        if let status { exit(status) }
    }
}
