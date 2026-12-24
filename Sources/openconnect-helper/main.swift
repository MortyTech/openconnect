// Root helper. It is installed root-owned and started by the app through sudo.
//   connect: reads one ConnectRequest (JSON line) from stdin and runs openconnect until stdin closes.
//            So the VPN also goes down cleanly when the app quits or crashes.
//   script:  called by openconnect; sets addresses and routes through vpnc-script.
import Foundation
import OpenConnectCore

let executable = Bundle.main.executableURL!.resolvingSymlinksInPath()
let folder = executable.deletingLastPathComponent()

func say(_ line: String) {
    // write(2), not FileHandle: a closed pipe must not stop the clean disconnect.
    let bytes = Array((line + "\n").utf8)
    _ = bytes.withUnsafeBytes { write(1, $0.baseAddress, $0.count) }
}

func fail(_ message: String) -> Never {
    say(message)
    exit(1)
}

/// Runs a system tool and returns what it prints.
@discardableResult
func run(_ path: String, _ arguments: [String]) -> String {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "" }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Removes the route to the VPN server that an earlier network left behind.
func removeStaleRoute(to address: String) {
    let family = address.contains(":") ? "inet6" : "inet"
    guard ServerRoute.isStale(address, in: run("/usr/sbin/netstat", ["-rn", "-f", family])) else { return }
    say("The network changed. Removing the old route to \(address).")
    run("/sbin/route", ["-n", "delete", "-\(family)", "-host", address])
}

/// The IP addresses of a host name; an IP address gives itself.
func addresses(of host: String) -> Set<String> {
    var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
    hints.ai_socktype = SOCK_STREAM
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

func runScript() -> Never {
    let env = ProcessInfo.processInfo.environment
    let reason = env["reason"] ?? ""
    if reason == "attempt-reconnect" { say(HelperEvent.reconnecting.line) }
    if let server = env["VPNGATEWAY"] { removeStaleRoute(to: server) }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [folder.appendingPathComponent("vpnc-script").path]
    process.environment = Splitter.environment(env)
    do { try process.run() } catch { fail("vpnc-script did not start: \(error.localizedDescription)") }
    process.waitUntilExit()

    if process.terminationStatus == 0 {
        if reason == "connect" { say(HelperEvent.connected(ip: env["INTERNAL_IP4_ADDRESS"] ?? "", interface: env["TUNDEV"] ?? "-").line) }
        if reason == "reconnect" { say(HelperEvent.reconnected.line) }
    }
    exit(process.terminationStatus)
}

func connect() -> Never {
    signal(SIGPIPE, SIG_IGN)
    guard let line = readLine(), let request = try? JSONDecoder().decode(ConnectRequest.self, from: Data(line.utf8))
    else { fail("The connection request is not valid.") }
    do { try request.validate() } catch { fail((error as? RequestError)?.message ?? "\(error)") }
    addresses(of: ServerRoute.host(of: request.server)).forEach(removeStaleRoute)

    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = folder.appendingPathComponent("bin/openconnect")
    process.arguments = request.openconnectArguments(script: "'\(executable.path)' script")
    var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
    if let routes = request.routes { env[Splitter.routesKey] = routes.joined(separator: " ") }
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
    while true {
        let data = output.fileHandleForReading.availableData
        if data.isEmpty { break }
        _ = data.withUnsafeBytes { write(1, $0.baseAddress, $0.count) }
    }
    process.waitUntilExit()
    withExtendedLifetime(sources) {}
    exit(process.terminationStatus)
}

switch CommandLine.arguments.dropFirst().first {
case "connect": connect()
case "script": runScript()
default: fail("usage: openconnect-helper connect")
}
