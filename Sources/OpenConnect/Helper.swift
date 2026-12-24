import Foundation

/// The root helper: a root-owned copy of Resources/Helper, installed once with the admin password.
enum Helper {
    static let path = "/Library/PrivilegedHelperTools/OpenConnect/openconnect-helper"

    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"

    static var isCurrent: Bool {
        guard let bundled = try? Data(contentsOf: Bundle.main.resourceURL!.appending(path: "Helper/BUILD_ID")) else { return false }
        return FileManager.default.contents(atPath: "/Library/PrivilegedHelperTools/OpenConnect/BUILD_ID") == bundled
            && FileManager.default.fileExists(atPath: "/etc/sudoers.d/openconnect-\(getuid())")
    }

    /// Returns nil when installed, otherwise the error text. macOS shows its own password window.
    static func install() async -> String? {
        let script = Bundle.main.resourceURL!.appending(path: "install-helper.sh").path
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script \"/bin/sh \" & quoted form of item 1 of argv & \" \" & quoted form of item 2 of argv"
                + " with prompt \"OpenConnect needs to install its network helper. This is asked only once per version.\""
                + " with administrator privileges",
            "-e", "end run", script, NSUserName(),
        ]
        process.standardError = errors
        return await withCheckedContinuation { done in
            process.terminationHandler = { p in
                let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                done.resume(returning: p.terminationStatus == 0 ? nil : text.isEmpty ? "The helper was not installed." : text)
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(returning: error.localizedDescription)
            }
        }
    }
}
