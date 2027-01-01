import Foundation
import Testing
@testable import OpenConnectCore

@Test func routes() {
    #expect(Route("10.20.30.0/24")?.description == "10.20.30.0/24")
    #expect(Route("10.20.30.77/24")?.description == "10.20.30.0/24")
    #expect(Route("10.20.30.0/24")?.netmask == "255.255.255.0")
    #expect(Route("10.0.0.5")?.description == "10.0.0.5/32")
    for bad in ["", "10.0.0", "10.0.0.256", "10.0.0.1/33", "10.0.0.1/0", "0.0.0.0/1", "a.b.c.d", "1.2.3.4/", "::1", "-1.2.3.4"] {
        #expect(Route(bad) == nil, "\(bad)")
    }
    let wide = Route("192.168.0.0/16")!
    #expect(wide.contains(Route("192.168.7.0/24")!) && wide.contains(wide))
    #expect(!wide.contains(Route("192.0.0.0/8")!) && !wide.contains(Route("192.169.0.1")!))
}

@Test func splitList() {
    let list = SplitList("10.0.0.0/8, 10.20.30.0/24\n10.0.0.0/8 Git.Example.com git.example.com a-b.c1.io")
    #expect(list.entries == ["10.0.0.0/8", "10.20.30.0/24", "git.example.com", "a-b.c1.io"])
    #expect(list.invalid == [])
    let bad = ["nope", "10.0.0.256", "10.0.0", "1.2.3.4/33", "*.example.com", "-a.com", "a-.com", "a..com", "a.com.", "a.com;id", "::1", "@1.1.1.1"]
    #expect(SplitList(bad.joined(separator: " ")).invalid == bad)
}

@Test func hostsFile() {
    let own = "127.0.0.1\tlocalhost\n10.9.9.9 x.example.com # OpenConnect notes\n10.1.1.1 y"
    let one = HostsFile.adding([("10.0.0.1", "a.example.com"), ("10.0.0.2", "a.example.com")], pid: 11, to: own)
    #expect(one == own + "\n10.0.0.1\ta.example.com\t# OpenConnect 11\n10.0.0.2\ta.example.com\t# OpenConnect 11\n")
    let two = HostsFile.adding([("10.0.0.3", "b.example.com")], pid: 12, to: one)
    #expect(HostsFile.removing(from: two) { $0 == 12 } == one)
    #expect(HostsFile.removing(from: two) { _ in true } == own + "\n")
    #expect(HostsFile.adding([], pid: 1, to: own) == own)
}

@Test func dnsOfSeveralVPNs() {
    let own = ["Wi-Fi": ["9.9.9.9"], "LAN": []], cleared = ["Wi-Fi": [String](), "LAN": []]
    let a = ["Wi-Fi": ["10.1.0.1"], "LAN": []], b = ["Wi-Fi": ["10.2.0.1"], "LAN": []]
    var both = DNSState()
    both.join(pid: 1, current: own) { _ in true }
    both.connected(pid: 1, servers: ["10.1.0.1"], current: a)
    both.join(pid: 2, current: a) { _ in true }
    both.connected(pid: 2, servers: ["10.2.0.1"], current: b)

    // In both orders: the VPN that is still up keeps its servers, then the user's own come back.
    for (first, second, rest) in [(Int32(1), Int32(2), b), (2, 1, a)] {
        var state = both
        #expect(state.leave(pid: first, current: cleared) { _ in true } == ["Wi-Fi": rest["Wi-Fi"]!])
        #expect(state.leave(pid: second, current: cleared) { _ in true } == ["Wi-Fi": ["9.9.9.9"]])
        #expect(state.holders.isEmpty)
    }
    // Both helpers were killed and the last servers are still set.
    var killed = both
    killed.join(pid: 3, current: b) { $0 == 3 }
    #expect(killed.holders.map(\.pid) == [3])
    #expect(killed.leave(pid: 3, current: cleared) { _ in false } == ["Wi-Fi": ["9.9.9.9"]])
    // A change made by the user stays, and is what the next VPN brings back.
    var changed = both
    #expect(changed.leave(pid: 2, current: ["Wi-Fi": ["1.1.1.1"], "LAN": []]) { _ in true } == [:])
    changed.join(pid: 4, current: ["Wi-Fi": ["1.1.1.1"], "LAN": []]) { _ in true }
    #expect(changed.original["Wi-Fi"] == ["1.1.1.1"])
    // Automatic DNS stays automatic.
    var automatic = DNSState()
    automatic.join(pid: 1, current: cleared) { _ in true }
    automatic.connected(pid: 1, servers: ["10.1.0.1"], current: a)
    #expect(automatic.leave(pid: 1, current: a) { _ in true } == ["Wi-Fi": []])
}

let good = ConnectRequest(server: "192.0.2.10", username: "me", password: "x y'$", split: .include, entries: ["10.20.30.0/24"])

@Test func requestChecks() throws {
    try good.validate()
    let changes: [(inout ConnectRequest) -> Void] = [
        { $0.server = "--script=/tmp/x" }, { $0.server = "a b" }, { $0.server = "host\n" }, { $0.server = "" },
        { $0.username = "" }, { $0.username = "a\nb" }, { $0.password = "a\nb" }, { $0.password = "" },
        { $0.group = "a\0" }, { $0.pin = "pin-sha256:short" }, { $0.entries = [] }, { $0.entries = ["1.2.3.4;id"] },
        { $0.entries = ["a.example.com b.example.com"] }, { $0.entries = [""] }, { $0.split = .exclude; $0.entries = ["x"] },
        { $0.dns = .custom }, { $0.dns = .custom; $0.dnsServers = ["10.0.0.53"] }, { $0.dns = .custom; $0.dnsDomains = ["a.example"] },
        { $0.dns = .custom; $0.dnsServers = ["10.0.0.53/24"]; $0.dnsDomains = ["a.example"] },
        { $0.dns = .custom; $0.dnsServers = ["10.0.0.53"]; $0.dnsDomains = ["a b"] },
    ]
    for (i, change) in changes.enumerated() {
        var request = good
        change(&request)
        #expect(throws: RequestError.self, "change \(i)") { try request.validate() }
    }
    var request = good
    (request.dns, request.dnsServers, request.dnsDomains) = (.custom, ["10.0.0.53"], ["corp.example", "lan"])
    try request.validate()
    for server in ["vpn.example.com", "https://vpn.example.com:8443/group", "10.0.0.1:443"] {
        #expect(ConnectRequest.isValidServer(server))
    }
}

@Test func arguments() {
    var request = good
    request.username = "--script=evil"
    let args = request.openconnectArguments(script: "S")
    #expect(args.contains("--user=--script=evil"))
    #expect(args.contains("--no-dtls"))
    #expect(args.suffix(2) == ["--", "192.0.2.10"])
    #expect(!args.contains { $0.contains(request.password) })
    #expect(args.contains("--force-dpd=30"))
    request.reconnect = true
    #expect(request.openconnectArguments(script: "S").contains("--force-dpd=15"))
}

@Test func splitter() {
    let base = ["TUNDEV": "utun9", "INTERNAL_IP4_ADDRESS": "10.1.1.2", "INTERNAL_IP4_DNS": "8.8.8.8",
                "INTERNAL_IP4_NETMASK": "255.0.0.0", "INTERNAL_IP6_ADDRESS": "fe80::1", "CISCO_SPLIT_INC": "2",
                "CISCO_SPLIT_INC_1_ADDR": "9.9.9.0", "CISCO_SPLIT_EXC": "1", "CISCO_DEF_DOMAIN": "x"]
    #expect(Splitter.environment(base) == base)
    var request = good
    request.split = .off

    func result(_ request: ConnectRequest) -> [String: String] {
        Splitter.environment(base.merging(Splitter.settings(for: request)) { $1 }).filter { !$0.key.hasPrefix("OPENCONNECT_") }
    }
    #expect(result(request) == base)
    var noDNS = base
    noDNS["INTERNAL_IP4_DNS"] = nil
    noDNS["CISCO_DEF_DOMAIN"] = nil
    request.dns = .mac
    #expect(result(request) == noDNS)
    request.dns = .custom
    request.dnsServers = ["10.0.0.53"]
    let own = result(request) // one route more, after the server's two
    #expect(own["CISCO_SPLIT_INC"] == "3" && own["CISCO_SPLIT_INC_2_ADDR"] == "10.0.0.53" && own["CISCO_SPLIT_INC_2_MASKLEN"] == "32")
    #expect(own["CISCO_SPLIT_INC_1_ADDR"] == "9.9.9.0" && own["INTERNAL_IP4_DNS"] == nil)
    let all = Splitter.environment(["TUNDEV": "utun9"].merging(Splitter.settings(for: request)) { $1 })
    #expect(all["CISCO_SPLIT_INC"] == nil) // everything goes through the VPN and must stay so

    request.split = .include
    request.entries = ["10.20.30.0/24"]
    #expect(result(request)["CISCO_SPLIT_INC"] == "2" && result(request)["CISCO_SPLIT_INC_1_ADDR"] == "10.0.0.53")
    request.dnsServers = ["10.20.30.5"]
    #expect(result(request)["CISCO_SPLIT_INC"] == "1") // in the list already
    request.dns = .server
    #expect(result(request)["INTERNAL_IP4_DNS"] == "8.8.8.8" && result(request)["CISCO_DEF_DOMAIN"] == "x")
    #expect(result(request)["CISCO_SPLIT_INC"] == "2" && result(request)["CISCO_SPLIT_INC_1_ADDR"] == "8.8.8.8")
    request.dns = .mac
    request.entries = ["10.20.30.0/24", "10.0.0.5", "git.example.com"]
    #expect(result(request) == [
        "TUNDEV": "utun9", "INTERNAL_IP4_ADDRESS": "10.1.1.2", "CISCO_SPLIT_INC": "2",
        "CISCO_SPLIT_INC_0_ADDR": "10.20.30.0", "CISCO_SPLIT_INC_0_MASK": "255.255.255.0", "CISCO_SPLIT_INC_0_MASKLEN": "24",
        "CISCO_SPLIT_INC_1_ADDR": "10.0.0.5", "CISCO_SPLIT_INC_1_MASK": "255.255.255.255", "CISCO_SPLIT_INC_1_MASKLEN": "32",
    ])
    request.entries = ["git.example.com"]
    #expect(result(request) == ["TUNDEV": "utun9", "INTERNAL_IP4_ADDRESS": "10.1.1.2", "CISCO_SPLIT_INC": "0"])

    request.split = .exclude
    request.dns = .server
    let withDNS = result(request)
    #expect(withDNS["CISCO_SPLIT_INC"] == "8" && withDNS["CISCO_SPLIT_INC_7_ADDR"] == "128.0.0.0" && withDNS["CISCO_SPLIT_EXC"] == nil)
    #expect(withDNS["INTERNAL_IP4_DNS"] == "8.8.8.8" && withDNS["CISCO_DEF_DOMAIN"] == "x" && withDNS["INTERNAL_IP6_ADDRESS"] == "fe80::1")
    request.dns = .mac
    #expect(result(request)["INTERNAL_IP4_DNS"] == nil && result(request)["CISCO_DEF_DOMAIN"] == nil)

    // Together the parts are every address from 1.0.0.0 on, without overlap.
    let parts = Splitter.everything.map { Route($0)! }
    var next: UInt64 = 1 << 24
    for part in parts {
        #expect(UInt64(part.network) == next)
        next += 1 << (32 - part.prefix)
    }
    #expect(next == 1 << 32)
}

@Test func events() {
    for event in [HelperEvent.connected(ip: "10.1.1.2", interface: "utun9"), .connected(ip: "", interface: "utun9"), .reconnecting, .reconnected] {
        #expect(HelperEvent(line: event.line) == event)
    }
    #expect(HelperEvent(line: "Connected to 1.2.3.4") == nil)
}

@Test func failures() {
    #expect(Failure(log: ["Login failed.", "x"]) == .login)
    #expect(Failure(log: ["SSL read error", "Failed to complete authentication"]) == .other("Failed to complete authentication"))
    let pin = "pin-sha256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="
    let end = ["Failed to open HTTPS connection to 10.0.0.1", "Failed to complete authentication"]
    #expect(Failure(log: ["Certificate from VPN server \"10.0.0.1\" failed verification.", "    --servercert \(pin)"] + end)
        == .untrustedCertificate(pin: pin))
    #expect(Failure(log: ["None of the 1 fingerprint(s) specified via --servercert match server's certificate: \(pin)"] + end)
        == .changedCertificate(pin: pin))
    #expect(Failure(log: ["Failed to connect to host 10.0.0.1"] + end) == .other("Failed to connect to host 10.0.0.1"))
    #expect(Failure(log: ["no route to host", ""]) == .other("no route to host"))
}

/// Feeds the watch every 5 seconds and returns when it acted.
private func actions(_ watch: inout TunnelWatch, seconds: Int, _ counters: (Int) -> (UInt32, UInt32)) -> [String] {
    var result: [String] = []
    for t in stride(from: 0, through: seconds, by: 5) {
        let (received, sent) = counters(t)
        let action = watch.check(received: received, sent: sent, now: Date(timeIntervalSince1970: Double(t)))
        if action != .none { result.append("\(t) \(action)") }
    }
    return result
}

@Test func watchIgnoresHealthyTunnels() {
    var watch = TunnelWatch()
    #expect(actions(&watch, seconds: 3600) { _ in (7, 9) } == []) // idle
    watch.restart()
    #expect(actions(&watch, seconds: 3600) { t in (UInt32(t / 15), UInt32(t)) } == []) // answers come back
    watch.restart()
    #expect(actions(&watch, seconds: 3600) { t in (7, UInt32(min(t, 4))) } == []) // a few lost packets
    watch.restart()
    #expect(actions(&watch, seconds: 60) { t in (UInt32(t), UInt32.max &+ UInt32(t)) } == []) // counter wraps
}

@Test func watchFindsDeadTunnels() {
    var watch = TunnelWatch()
    // Soft reconnect first, then new logins with growing waits.
    #expect(actions(&watch, seconds: 330) { t in (7, UInt32(t)) } == ["25 reconnect", "50 redial", "95 redial", "180 redial"])
    // Traffic is back: the next problem starts with the soft way again.
    watch.restart()
    #expect(actions(&watch, seconds: 40) { t in (t < 10 ? 7 : 8, UInt32(t)) } == ["35 reconnect"])
}

@Test func countersOfAnInterface() {
    #expect(packetCounters(of: "lo0") != nil)
    #expect(packetCounters(of: "nope9") == nil)
}

@Test func serverHost() {
    for server in ["vpn.example.com", "https://vpn.example.com", "vpn.example.com:8443", "https://vpn.example.com:8443/group"] {
        #expect(ServerRoute.host(of: server) == "vpn.example.com")
    }
}

@Test func staleServerRoute() {
    func table(_ defaults: String, _ pinned: String = "203.0.113.7  192.168.0.1  UGHS  en0") -> String {
        "Routing tables\n\nInternet:\nDestination Gateway Flags Netif Expire\n\(defaults)\n127.0.0.1  127.0.0.1  UH  lo0\n\(pinned)\n"
    }
    func stale(_ table: String) -> Bool { ServerRoute.isStale("203.0.113.7", in: table) }
    let tunnels = "default  link#26  UCSIg  utun6\ndefault  10.1.1.2  UGScg  utun7\n"
    #expect(!stale(table(tunnels + "default  192.168.0.1  UGScg  en0")))   // same network
    #expect(stale(table(tunnels + "default  172.20.10.1  UGScg  en0")))    // another Wi-Fi
    #expect(stale(table(tunnels + "default  192.168.0.1  UGScg  en7")))    // same router address, other interface
    #expect(!stale(table(tunnels)))                                        // no network
    #expect(!stale(table("default  172.20.10.1  UGScg  en0", "203.0.113.77  192.168.0.1  UGHS  en0")))  // not pinned
    #expect(!stale(table("default  172.20.10.1  UGScg  en0", "203.0.113.7  link#12  UHLWI  en0")))      // not ours
}
