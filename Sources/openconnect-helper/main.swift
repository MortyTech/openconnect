// Root helper. It is installed root-owned and started by the app through sudo.
//   connect: reads one ConnectRequest (JSON line) from stdin and runs openconnect until stdin closes.
//            So the VPN also goes down cleanly when the app quits or crashes.
//   wireguard: the same with one WireGuardRequest and wireguard-go.
//   script:  called by openconnect; sets addresses and routes through vpnc-script.
import Foundation
import OpenConnectCore

let executable = Bundle.main.executableURL!.resolvingSymlinksInPath()
let folder = executable.deletingLastPathComponent()

func fail(_ message: String) -> Never {
    say(message)
    exit(1)
}

func runScript() -> Never {
    let env = ProcessInfo.processInfo.environment
    let reason = env["reason"] ?? ""
    if reason == "attempt-reconnect" { say(HelperEvent.reconnecting.line) }
    if let server = env["VPNGATEWAY"] { fixServerRoute(to: server, renew: reason != "disconnect") }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [folder.appendingPathComponent("vpnc-script").path]
    process.environment = Splitter.environment(env)
    do { try process.run() } catch { fail("vpnc-script did not start: \(error.localizedDescription)") }
    process.waitUntilExit()

    if process.terminationStatus == 0 {
        if reason == "connect" {
            if let servers = env["INTERNAL_IP4_DNS"], !servers.isEmpty { say(HelperEvent.dnsServersMark + servers) }
            if let domain = env["CISCO_DEF_DOMAIN"], !domain.isEmpty { say(HelperEvent.dnsDomainMark + domain) }
            say(HelperEvent.connected(ip: env["INTERNAL_IP4_ADDRESS"] ?? "", interface: env["TUNDEV"] ?? "-").line)
        }
        if reason == "reconnect" { say(HelperEvent.reconnected.line) }
    }
    exit(process.terminationStatus)
}

func connect() -> Never {
    signal(SIGPIPE, SIG_IGN)
    guard let line = readLine(), let request = try? JSONDecoder().decode(ConnectRequest.self, from: Data(line.utf8))
    else { fail("The connection request is not valid.") }
    do { try request.validate() } catch { fail((error as? RequestError)?.message ?? "\(error)") }
    addresses(of: ServerRoute.host(of: request.server)).forEach { fixServerRoute(to: $0, renew: false) }
    let network = Network(request)
    network.prepare()

    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = folder.appendingPathComponent("bin/openconnect")
    process.arguments = request.openconnectArguments(script: "'\(executable.path)' script")
    var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
    env.merge(Splitter.settings(for: request)) { $1 }
    process.environment = env
    process.standardInput = input
    process.standardOutput = output
    process.standardError = output
    do { try process.run() } catch { fail("openconnect did not start: \(error.localizedDescription)") }
    try? input.fileHandleForWriting.write(contentsOf: Data((request.password + "\n").utf8))
    try? input.fileHandleForWriting.close()

    let pid = process.processIdentifier
    let queue = DispatchQueue(label: "stop")
    var stopping = false
    func stop() {
        queue.async {
            guard !stopping else { return }
            stopping = true
            kill(pid, SIGINT) // openconnect logs out and removes the routes
            queue.asyncAfter(deadline: .now() + 8) { kill(pid, SIGTERM) }
            queue.asyncAfter(deadline: .now() + 12) { kill(pid, SIGKILL) }
        }
    }

    var sources: [DispatchSourceSignal] = []
    for number in [SIGTERM, SIGINT, SIGHUP] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
        source.setEventHandler { stop() }
        source.resume()
        sources.append(source)
    }
    Thread.detachNewThread {
        while let command = readLine() {
            if command == "reconnect" { kill(pid, SIGUSR2) }
        }
        stop()
    }

    // Read until openconnect closes its output, then collect the exit status.
    var rest = Data()
    while true {
        let data = output.fileHandleForReading.availableData
        if data.isEmpty { break }
        _ = data.withUnsafeBytes { write(1, $0.baseAddress, $0.count) }
        rest.append(data)
        while let end = rest.firstIndex(of: 10) {
            network.read(String(decoding: rest[rest.startIndex..<end], as: UTF8.self))
            rest = Data(rest[(end + 1)...])
        }
    }
    process.waitUntilExit()
    network.finish()
    withExtendedLifetime(sources) {}
    exit(process.terminationStatus)
}

switch CommandLine.arguments.dropFirst().first {
case "connect": connect()
case "wireguard": WireGuardTunnel.main()
case "script": runScript()
default: fail("usage: openconnect-helper connect | wireguard")
}
