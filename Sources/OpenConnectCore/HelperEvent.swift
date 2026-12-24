import Foundation

/// Status lines the helper mixes into the openconnect log.
public enum HelperEvent: Equatable {
    case connected(ip: String)
    case reconnecting
    case reconnected

    private static let mark = "@@openconnect "

    public var line: String {
        switch self {
        case .connected(let ip): Self.mark + "connected " + ip
        case .reconnecting: Self.mark + "reconnecting"
        case .reconnected: Self.mark + "reconnected"
        }
    }

    public init?(line: String) {
        guard line.hasPrefix(Self.mark) else { return nil }
        let words = line.dropFirst(Self.mark.count).split(separator: " ")
        switch words.first {
        case "connected": self = .connected(ip: words.count > 1 ? String(words[1]) : "")
        case "reconnecting": self = .reconnecting
        case "reconnected": self = .reconnected
        default: return nil
        }
    }
}

/// Why openconnect stopped, read from its log.
public enum Failure: Equatable {
    case untrustedCertificate(pin: String)
    case changedCertificate(pin: String)
    case login
    case other(String)

    public init(log: [String]) {
        let changed = log.contains { $0.contains("specified via --servercert") }
        if let pin = log.reversed().lazy.compactMap(Self.pin).first,
           changed || log.contains(where: { $0.contains("failed verification") }) {
            self = changed ? .changedCertificate(pin: pin) : .untrustedCertificate(pin: pin)
        } else if log.contains(where: { $0.contains("Failed to open HTTPS connection") }) {
            // openconnect also says "Failed to complete authentication" here, but no login was tried.
            self = .other(log.first { $0.hasPrefix("Failed to connect") } ?? "The server could not be reached.")
        } else if log.contains(where: { line in
            ["login failed", "authentication failed", "user input required", "failed to complete authentication"]
                .contains { line.lowercased().contains($0) }
        }) {
            self = .login
        } else {
            self = .other(log.last { !$0.isEmpty } ?? "openconnect stopped without a message.")
        }
    }

    private static func pin(_ line: String) -> String? {
        line.range(of: #"pin-sha256:[A-Za-z0-9+/]{43}="#, options: .regularExpression).map { String(line[$0]) }
    }
}
