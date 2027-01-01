import AppKit
import OpenConnectCore

@MainActor
final class VPNManager {
    let store: ProfileStore
    var onChange: () -> Void = {}
    var onNeedsPassword: (Profile) -> Void = { _ in }
    /// The user trusted a server certificate; the profile was saved with its fingerprint.
    var onTrusted: (Profile) -> Void = { _ in }
    private var connections: [UUID: Connection] = [:]
    private var installing = false

    init(store: ProfileStore) { self.store = store }

    func connection(_ id: UUID) -> Connection {
        if let existing = connections[id] { return existing }
        let connection = Connection()
        connection.onChange = { [weak self] in self?.onChange() }
        connection.onFailure = { [weak self] failure in Self.later { self?.failed(id, failure) } }
        connections[id] = connection
        return connection
    }

    var active: [Profile] { store.profiles.filter { connection($0.id).state != .off } }
    var isBusy: Bool { connections.values.contains { $0.state != .off } }

    func connect(_ id: UUID) {
        guard !installing, let profile = store.profiles.first(where: { $0.id == id }) else { return }
        let request: VPNRequest
        do {
            if profile.isWireGuard { return start(id, try tunnelRequest(profile)) }
            guard let password = try Keychain.password(for: id), !password.isEmpty else { return onNeedsPassword(profile) }
            let values = profile.request(password: password)
            try values.validate()
            request = .openConnect(values)
        } catch {
            alert("Cannot connect \(profile.name)", (error as? RequestError)?.message ?? error.localizedDescription)
            return
        }
        start(id, request)
    }

    /// Checks the tunnel against all that are up, or on their way up or down.
    private func tunnelRequest(_ profile: Profile) throws -> VPNRequest {
        let text = try Keychain.password(for: profile.id) ?? ""
        let config = try WireGuardConfig(text)
        for other in store.profiles where other.id != profile.id {
            guard let running = connection(other.id).tunnel, let hit = config.conflict(with: running) else { continue }
            throw RequestError(message: "Its AllowedIPs overlap with “\(other.name)”, which is connected: "
                + "\(hit.own.description) and \(hit.other.description). Disconnect “\(other.name)” first, or change one of the configs.")
        }
        return .wireGuard(config, text: text)
    }

    private func start(_ id: UUID, _ request: VPNRequest) {
        if Helper.isCurrent { return connection(id).connect(request) }
        installing = true
        Task {
            let error = await Helper.install()
            installing = false
            if let error {
                Self.later { alert("The network helper was not installed", error) }
            } else {
                connection(id).connect(request)
            }
        }
    }

    func disconnectAll() { connections.values.forEach { if $0.state != .off { $0.disconnect() } } }
    func wake() { connections.values.forEach { $0.wake() } }

    /// For alerts that do not come from a click. An alert opened inside a main queue block stops that queue,
    /// and with it all other connections, until it is closed. The run loop shows them one after another.
    private static func later(_ show: @escaping @MainActor () -> Void) {
        RunLoop.main.perform { MainActor.assumeIsolated { show() } }
    }

    private func failed(_ id: UUID, _ failure: Failure) {
        guard var profile = store.profiles.first(where: { $0.id == id }) else { return }
        let title = "\(profile.name) is not connected"
        switch failure {
        case .login:
            alert(title, "The server refused the login. Check the username, password and group.")
        case .other(let message):
            alert(title, message)
        case .untrustedCertificate(let pin), .changedCertificate(let pin):
            let text = profile.pin.isEmpty
                ? "macOS does not know this server's certificate. Trust it only if the fingerprint is the one your VPN admin gave you."
                : "The server's certificate is not the one you trusted before. If nobody renewed it, someone may be intercepting the connection."
            guard alert(title, "\(text)\n\n\(pin)", action: "Trust and Connect") else { return }
            profile.pin = pin
            do { try store.save(profile) } catch {
                alert(title, error.localizedDescription)
                return
            }
            onTrusted(profile)
            connect(id)
        }
    }
}

/// Without `action` the alert only has OK. With it, Cancel is the default button; true means the action was chosen.
@MainActor @discardableResult
func alert(_ title: String, _ text: String, action: String? = nil) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    alert.addButton(withTitle: action == nil ? "OK" : "Cancel")
    if let action { alert.addButton(withTitle: action) }
    NSApp.activate()
    return alert.runModal() == .alertSecondButtonReturn
}
