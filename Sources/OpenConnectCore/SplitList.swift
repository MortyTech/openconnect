import Foundation

/// The splitter's list: IPv4 addresses, networks and host names.
public struct SplitList: Equatable {
    public private(set) var routes: [Route] = []
    public private(set) var hosts: [String] = []
    public private(set) var invalid: [String] = []

    /// Entries are separated by spaces, commas or new lines.
    public init(_ text: String) {
        for item in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) {
            if let route = Route(item) {
                if !routes.contains(route) { routes.append(route) }
            } else if Self.isHost(item) {
                if !hosts.contains(item.lowercased()) { hosts.append(item.lowercased()) }
            } else {
                invalid.append(item)
            }
        }
    }

    public var entries: [String] { routes.map(\.description) + hosts }

    /// A full name like git.example.com. The last part cannot be a number, so a mistyped IP is not a host name.
    static func isHost(_ s: String) -> Bool {
        s.count <= 253 && s.range(of: #"\A([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?![0-9]+\z)[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\z"#,
                                  options: .regularExpression) != nil
    }
}
