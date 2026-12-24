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

func runScript() -> Never {
    let env = ProcessInfo.processInfo.environment
    let reason = env["reason"] ?? ""
    if reason == "attempt-reconnect" { say(HelperEvent.reconnecting.line) }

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
