import Foundation

/// The lines the helper adds to /etc/hosts for names that only the VPN's DNS knows.
/// Each line ends with a mark and the helper's process id. No other line is ever changed.
public enum HostsFile {
    private static let mark = "# OpenConnect "

    public static func adding(_ entries: [(address: String, host: String)], pid: Int32, to text: String) -> String {
        guard !entries.isEmpty else { return text }
        return text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n")
            + entries.map { "\($0.address)\t\($0.host)\t\(mark)\(pid)\n" }.joined()
    }

    /// Removes the marked lines whose process id matches.
    public static func removing(from text: String, where matches: (Int32) -> Bool) -> String {
        text.components(separatedBy: "\n").filter { line in
            guard let range = line.range(of: mark, options: .backwards), let pid = Int32(line[range.upperBound...]) else { return true }
            return !matches(pid)
        }.joined(separator: "\n")
    }
}
