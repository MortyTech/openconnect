import Foundation
import Testing
@testable import OpenConnectCore

let keyA = "yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk=", keyB = "xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg="
let full = """
[Interface]
# a comment
PrivateKey = \(keyA)
Address = 10.0.0.2/24, fd00::2/64
DNS = 10.0.0.1, corp.example, lan
MTU = 1380
ListenPort = 51821
PostUp = touch /tmp/x; echo = y

[peer]
publickey=\(keyB)
PresharedKey = \(keyA)
AllowedIPs = 10.1.2.3/16
AllowedIPs = fd00::/8 # more
Endpoint = vpn.example.com:51820
PersistentKeepalive = 25
"""

func tunnel(_ allowed: String) -> WireGuardConfig {
    try! WireGuardConfig("[Interface]\nPrivateKey = \(keyA)\n[Peer]\nPublicKey = \(keyB)\nAllowedIPs = \(allowed)")
}

@Test func ipRanges() {
    #expect(IPRange("10.0.0.2/24")?.description == "10.0.0.2/24")
    #expect(IPRange("10.0.0.2/24")?.network.description == "10.0.0.0/24")
    #expect(IPRange("10.255.255.255/9")?.network.description == "10.128.0.0/9")
    #expect(IPRange("fd00::1")?.description == "fd00::1/128")
    #expect(IPRange("fdff::1/10")?.network.description == "fdc0::/10")
    #expect(IPRange("0.0.0.0/0")?.routes == ["0.0.0.0/1", "128.0.0.0/1"])
    #expect(IPRange("::/0")?.routes == ["::/1", "8000::/1"])
    for bad in ["", "10.0.0", "10.0.0.256", "10.0.0.1/33", "10.0.0.1/", "::1/129", "a", "10.0.0.1/-1", "1.1.1.1/2/3"] {
        #expect(IPRange(bad) == nil, "\(bad)")
    }
}

@Test func tunnelConflicts() {
    for (a, b, hit) in [
        ("10.0.0.0/24", "10.0.1.0/24", false), ("10.0.0.0/24", "10.0.0.0/24", true), ("10.0.0.0/24", "10.0.0.0/8", true),
        ("10.0.0.5/32", "10.0.0.0/24", true), ("0.0.0.0/0", "192.168.5.0/24", true), ("0.0.0.0/0", "::/0", false),
        ("fd00:1::/32", "fd00:2::/32", false), ("fd00::/8", "fd12::1/128", true), ("10.9.0.0/16, 172.16.0.0/12", "172.20.1.0/24", true),
        ("10.0.0.0/25", "10.0.0.128/25", false), ("", "0.0.0.0/0", false),
    ] {
        #expect((tunnel(a).conflict(with: tunnel(b)) != nil) == hit, "\(a) and \(b)")
        #expect((tunnel(b).conflict(with: tunnel(a)) != nil) == hit, "\(b) and \(a)")
    }
    let found = tunnel("10.9.0.0/16, 172.16.0.0/12").conflict(with: tunnel("172.20.1.0/24"))
    #expect(found?.own.description == "172.16.0.0/12" && found?.other.description == "172.20.1.0/24")
}

@Test func wireGuardConfig() throws {
    let config = try WireGuardConfig(full)
    #expect(config.addresses.map(\.description) == ["10.0.0.2/24", "fd00::2/64"])
    #expect(config.dnsServers == ["10.0.0.1"] && config.searchDomains == ["corp.example", "lan"])
    #expect(config.mtu == 1380 && config.listenPort == 51821 && config.ignored == ["PostUp"])
    #expect(config.allowedIPs.map(\.description) == ["10.1.0.0/16", "fd00::/8"])
    #expect(config.peers[0].endpoint == .init(host: "vpn.example.com", port: 51820) && config.peers[0].keepalive == 25)
    #expect(try WireGuardConfig(full.replacingOccurrences(of: "\n", with: "\r\n")) == config)

    let command = config.setCommand(resolved: ["vpn.example.com": "2001:db8::1"])
    #expect(command.hasPrefix("set=1\nprivate_key=c809f3e5317e9575c9b5ed78b638b7ce530dabe85ddab6142202418"))
    #expect(command.contains("\nendpoint=[2001:db8::1]:51820\n") && command.contains("\nallowed_ip=10.1.0.0/16\n"))
    #expect(command.hasSuffix("\n\n") && !command.dropLast(2).contains("\n\n"))

    let empty = try WireGuardConfig(WireGuardConfig.empty())
    #expect(empty.peers.isEmpty && empty.privateKey.publicKey != nil)
    #expect(try WireGuardConfig(full.replacingOccurrences(of: "vpn.example.com:51820", with: "[2001:db8::1]:1")).peers[0].endpoint?.host == "2001:db8::1")
}

@Test func splitDNS() throws {
    func splits(_ dns: String, _ allowed: String) throws -> Bool {
        try WireGuardConfig("[Interface]\nPrivateKey = \(keyA)\nDNS = \(dns)\n[Peer]\nPublicKey = \(keyB)\nAllowedIPs = \(allowed)").usesSplitDNS
    }
    #expect(try splits("10.43.0.10, cluster.local", "10.43.0.0/16"))
    #expect(try !splits("10.43.0.10", "10.43.0.0/16"))
    #expect(try !splits("cluster.local", "10.43.0.0/16"))
    #expect(try !splits("10.43.0.10, cluster.local", "0.0.0.0/0"))
    #expect(try !splits("10.43.0.10, cluster.local", "0.0.0.0/1, 128.0.0.0/1"))
}

/// The expected key was made with OpenSSL.
@Test func publicKey() {
    let hex = { (s: String) in Data(stride(from: 0, to: 64, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! }).base64EncodedString() }
    let key = WireGuardKey(hex("77076d0a7318a57d3c16c17251b26645df4c2f92ebc0992ac177fba51db92c2a"))
    #expect(key?.publicKey?.base64 == "+KlTWi0v9gXo4UTVT071xiMTogVduyH93T/ZwpnrAV0=")
}

@Test func badWireGuardConfigs() {
    for (old, new) in [
        ("[Interface]", ""), ("[Interface]", "[Interfaces]"), (keyA + "\nAddress", "abc\nAddress"), ("10.0.0.2/24", "10.0.0.300"),
        ("MTU = 1380", "MTU = x"), ("MTU = 1380", "MTU"), ("MTU = 1380", "Foo = 1"), ("MTU = 1380", "MTU = 1380\nMTU = 1380"),
        ("MTU = 1380", "Table = off"), ("51821", "70000"), ("publickey", "Address"), ("10.1.2.3/16", "10.1.2.3/40"),
        ("vpn.example.com:51820", "vpn.example.com"), ("vpn.example.com:51820", "a b:1"), ("vpn.example.com:51820", "2001:db8::1:51820"),
        ("corp.example", "a;b"), ("= 25", "= -1"),
    ] {
        let text = full.replacingOccurrences(of: old, with: new)
        #expect(text != full)
        #expect(throws: RequestError.self, "\(old) -> \(new)") { try WireGuardConfig(text) }
    }
    #expect(throws: RequestError.self) { try WireGuardConfig(full + "\n[Peer]\nPublicKey = \(keyB)") }
}

@Test func zipFiles() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let long = full + String(repeating: "\n# the same line", count: 500)
    try Data(long.utf8).write(to: folder.appending(path: "a.conf"))
    try Data("x".utf8).write(to: folder.appending(path: "sub/b [1].conf"))
    try Data("no".utf8).write(to: folder.appending(path: "c.txt"))
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.arguments = ["-qr", "all.zip", "a.conf", "sub", "c.txt"]
    zip.currentDirectoryURL = folder
    try zip.run()
    zip.waitUntilExit()
    let data = try Data(contentsOf: folder.appending(path: "all.zip"))
    let files = try ZipFile.files(in: data, suffix: ".conf")
    #expect(files.map(\.name).sorted() == ["a.conf", "b [1].conf"])
    #expect(files.first { $0.name == "a.conf" }?.data == Data(long.utf8))
    #expect(throws: RequestError.self) { try ZipFile.files(in: Data("not a zip file, only some text".utf8), suffix: ".conf") }
    // Damaged archives give an error or other files, but never a crash.
    for i in stride(from: 0, to: data.count, by: 1) {
        var bad = data
        bad[i] ^= 0xFF
        _ = try? ZipFile.files(in: bad, suffix: ".conf")
        _ = try? ZipFile.files(in: data.prefix(i), suffix: ".conf")
    }
}
