import Foundation
import OpenConnectCore

/// One profile's VPN connection.
@MainActor
final class Connection: ObservableObject {
    enum State: Equatable {
        case off, connecting, connected, reconnecting, disconnecting
    }

    @Published private(set) var state = State.off
    @Published private(set) var log: [String] = []
    private(set) var ip = ""

    var onChange: () -> Void = {}
    var onFailure: (Failure) -> Void = { _ in }

    private var request: ConnectRequest?
    private var process: Process?
    private var input: FileHandle?
    private var attemptLog: [String] = []
    private var retries = 0
    private var retry: Task<Void, Never>?

    func connect(_ request: ConnectRequest) {
        guard state == .off else { return }
        self.request = request
        retries = 0
        log = []
        set(.connecting)
        start()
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
        if state == .connected { try? input?.write(contentsOf: Data("reconnect\n".utf8)) }
    }

    private func start() {
        guard let request, let json = try? JSONEncoder().encode(request) else { return }
        attemptLog = []
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", Helper.path, "connect"]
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
            guard state != .disconnecting else { return }
            switch event {
            case .connected(let address):
                ip = address
                retries = 0
                set(.connected)
            case .reconnecting: set(.reconnecting)
            case .reconnected: set(.connected)
            }
            return
        }
        attemptLog.append(line)
        append(line)
    }

    private func ended() {
        process = nil
        input = nil
        if state == .disconnecting { return set(.off) }

        let failure = Failure(log: attemptLog)
        // A connection that was up and dropped is dialled again. A refused login or certificate is not.
        if case .other = failure, state != .connecting, retries < 30 {
            retries += 1
            set(.reconnecting)
            append("Connection lost. Trying again in 10 seconds (\(retries) of 30).")
            retry = Task {
                try? await Task.sleep(for: .seconds(10))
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
        }
        state = new
        onChange()
    }
}
