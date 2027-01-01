import Foundation
import OpenConnectCore

/// What a connection runs.
enum VPNRequest {
    case openConnect(ConnectRequest)
    case wireGuard(WireGuardConfig, text: String)

    /// The helper's argument.
    var command: String {
        switch self {
        case .openConnect: "connect"
        case .wireGuard: "wireguard"
        }
    }

    var json: Data? {
        switch self {
        case .openConnect(let request): try? JSONEncoder().encode(request)
        case .wireGuard(_, let text): try? JSONEncoder().encode(WireGuardRequest(config: text))
        }
    }

    var reconnect: Bool {
        if case .openConnect(let request) = self { request.reconnect } else { false }
    }
}

/// One profile's VPN connection.
@MainActor
final class Connection: ObservableObject {
    enum State: Equatable {
        case off, connecting, connected, reconnecting, disconnecting
    }

    @Published private(set) var state = State.off
    @Published private(set) var log: [String] = []
    private(set) var ip = ""
    /// The DNS the VPN server sent, whether it is used or not. Nil: not known yet.
    @Published private(set) var sentDNS: (servers: String, domain: String)?

    var onChange: () -> Void = {}
    var onFailure: (Failure) -> Void = { _ in }

    private var request: VPNRequest?
    private var process: Process?
    private var input: FileHandle?
    private var attemptLog: [String] = []
    private var retries = 0
    private var retry: Task<Void, Never>?
    private var interface = ""
    private var watch = TunnelWatch()
    private var watchTimer: Timer?
    /// When the current try to get the connection back started.
    private var reconnectingSince = Date.now
    /// The helper was told to stop so that a new connection can start.
    private var redialing = false

    /// The config a WireGuard tunnel runs with now, which can be older than the saved one.
    var tunnel: WireGuardConfig? {
        if case .wireGuard(let config, _) = request { config } else { nil }
    }

    func connect(_ request: VPNRequest) {
        guard state == .off else { return }
        self.request = request
        retries = 0
        log = []
        watch = TunnelWatch()
        set(.connecting)
        start()
        // Without automatic reconnect only openconnect itself tries to resume, as in a terminal.
        guard request.reconnect else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkTunnel() }
        }
        RunLoop.main.add(timer, forMode: .common) // also while an alert is open
        watchTimer = timer
    }

    func disconnect() {
        retry?.cancel()
        retry = nil
        guard process != nil else { return set(.off) }
        set(.disconnecting)
        try? input?.close() // the helper stops openconnect when this pipe closes
        input = nil
    }

    /// After sleep: do not wait for openconnect to notice that the old connection is dead.
    func wake() {
        guard state == .connected, request?.reconnect == true else { return }
        watch.restart()
        softReconnect()
    }

    private func softReconnect() { try? input?.write(contentsOf: Data("reconnect\n".utf8)) }

    private func checkTunnel() {
        switch state {
        case .connected:
            guard let counters = packetCounters(of: interface) else { return }
            switch watch.check(received: counters.received, sent: counters.sent, now: .now) {
            case .none: break
            case .reconnect:
                append("Traffic goes out but nothing comes back. Reconnecting.")
                softReconnect()
            case .redial: redial("Still nothing comes back. Connecting again.")
            }
        case .reconnecting where process != nil && Date.now.timeIntervalSince(reconnectingSince) > 45:
            redial("Reconnecting takes too long. Connecting again.")
        default: break
        }
    }

    /// Ends this openconnect and logs in again: the same as Disconnect and Connect by hand.
    private func redial(_ reason: String) {
        guard !redialing, process != nil else { return }
        append(reason)
        redialing = true
        set(.reconnecting)
        try? input?.close()
        input = nil
    }

    private func start() {
        guard let request, let json = request.json else { return }
        attemptLog = []
        sentDNS = nil
        redialing = false
        reconnectingSince = .now
        watch.restart()
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", Helper.path, request.command]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stdout
        do { try process.run() } catch {
            set(.off)
            return onFailure(.other(error.localizedDescription))
        }
        self.process = process
        input = stdin.fileHandleForWriting
        try? input?.write(contentsOf: json + Data("\n".utf8))

        let output = stdout.fileHandleForReading
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let data = output.availableData
                if data.isEmpty { break }
                buffer.append(data)
                while let end = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
                    buffer = Data(buffer[(end + 1)...])
                    DispatchQueue.main.async { self.received(line) }
                }
            }
            let rest = String(decoding: buffer, as: UTF8.self)
            process.waitUntilExit()
            DispatchQueue.main.async {
                if !rest.isEmpty { self.received(rest) }
                self.ended()
            }
        }
    }

    private func received(_ line: String) {
        if let event = HelperEvent(line: line) {
            guard state != .disconnecting, !redialing else { return }
            switch event {
            case .connected(let address, let device):
                ip = address
                interface = device
                if sentDNS == nil { sentDNS = ("", "") }
                retries = 0
                set(.connected)
            case .reconnecting:
                if state != .reconnecting { reconnectingSince = .now }
                set(.reconnecting)
            case .reconnected: set(.connected)
            }
            return
        }
        if line.hasPrefix(HelperEvent.dnsServersMark) {
            sentDNS = (line.dropFirst(HelperEvent.dnsServersMark.count).split(separator: " ").joined(separator: ", "), "")
        } else if line.hasPrefix(HelperEvent.dnsDomainMark) {
            sentDNS = (sentDNS?.servers ?? "", String(line.dropFirst(HelperEvent.dnsDomainMark.count)))
        }
        attemptLog.append(line)
        append(line)
    }

    private func ended() {
        process = nil
        input = nil
        if state == .disconnecting { return set(.off) }
        if redialing { return start() }

        let failure = tunnel == nil ? Failure(log: attemptLog) : .other(attemptLog.last { !$0.isEmpty } ?? "The tunnel stopped without a message.")
        // A connection that was up and dropped is dialled again. A refused login or certificate is not.
        // Only with automatic reconnect on. There is no limit, because the network can be away for hours. Disconnect stops it.
        if case .other = failure, state != .connecting, request?.reconnect == true {
            retries += 1
            let delay = min(10 * retries, 60)
            set(.reconnecting)
            append("Connection lost. Trying again in \(delay) seconds.")
            retry = Task {
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled { start() }
            }
            return
        }
        set(.off)
        onFailure(failure)
    }

    private func append(_ line: String) {
        log.append("\(Date.now.formatted(date: .omitted, time: .standard))  \(line)")
        if log.count > 1000 { log.removeFirst(log.count - 1000) }
    }

    private func set(_ new: State) {
        if new == .off {
            ip = ""
            request = nil
            watchTimer?.invalidate()
            watchTimer = nil
        }
        state = new
        onChange()
    }
}
