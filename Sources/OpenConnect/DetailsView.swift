import OpenConnectCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DetailsModel: ObservableObject {
    let vpn: VPNManager
    @Published private(set) var selection: UUID?
    @Published var draft = Profile()
    /// Empty means: keep the saved password.
    @Published var password = ""
    @Published private(set) var hasPassword = false
    /// The text of a WireGuard tunnel's config.
    @Published var config = ""
    private var savedConfig = ""
    @Published var showLog = false

    init(vpn: VPNManager) {
        self.vpn = vpn
        load(vpn.store.profiles.first?.id)
    }

    var saved: Profile? { vpn.store.profiles.first { $0.id == draft.id } }
    var isNew: Bool { selection != nil && saved == nil }
    var isChanged: Bool { selection != nil && (draft != (saved ?? Profile(id: draft.id)) || !password.isEmpty || config != savedConfig) }

    var problem: String? {
        let p = draft.trimmed()
        if p.name.isEmpty { return "Enter a name." }
        if vpn.store.profiles.contains(where: { $0.id != p.id && $0.name == p.name }) { return "Another profile has this name." }
        if p.isWireGuard {
            do { _ = try WireGuardConfig(config) } catch { return (error as? RequestError)?.message }
            return nil
        }
        if !ConnectRequest.isValidServer(p.server) { return "Enter a server address, like vpn.example.com or 10.0.0.1:443." }
        if p.username.isEmpty { return "Enter a username." }
        if password.isEmpty && !hasPassword { return "Enter a password." }
        if !p.pin.isEmpty && !ConnectRequest.isValidPin(p.pin) { return "The fingerprint must look like pin-sha256:… (44 characters after the colon)." }
        if p.split != .off {
            let list = SplitList(p.routes)
            if let bad = list.invalid.first { return "“\(bad)” is not an IPv4 address, a network or a full host name." }
            if p.split == .include, list.entries.isEmpty { return "The splitter needs at least one IP, network or host name." }
        }
        do { try p.request(password: password.isEmpty ? "saved" : password).validate() } catch {
            return (error as? RequestError)?.message
        }
        return nil
    }

    func select(_ id: UUID?) {
        guard id != selection, canLeave() else { return }
        load(id)
    }

    func open(_ id: UUID) { select(id) }

    /// The fingerprint was saved outside this form. Without this, the next Save would remove it again.
    func trusted(_ profile: Profile) {
        if draft.id == profile.id { draft.pin = profile.pin }
    }

    func add(wireGuard: Bool = false) {
        guard canLeave() else { return }
        draft = Profile()
        draft.wireGuard = wireGuard ? true : nil
        config = wireGuard ? WireGuardConfig.empty() : ""
        savedConfig = ""
        password = ""
        hasPassword = false
        showLog = false
        selection = draft.id
    }

    /// Adds tunnels from .conf files and from zip files with .conf files in them. Tunnels that overlap are
    /// imported too: the check is made when connecting.
    func importTunnels() {
        guard canLeave() else { return }
        discard()
        let panel = NSOpenPanel()
        panel.message = "Choose WireGuard config files, or zip files with configs."
        panel.prompt = "Import"
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "conf"), .zip].compactMap { $0 }
        guard panel.runModal() == .OK else { return }
        importTunnels(from: panel.urls)
    }

    func importTunnels(from files: [URL]) {
        var found: [(name: String, data: Data)] = [], problems: [String] = [], first: UUID?, count = 0
        for file in files {
            do {
                let data = try Data(contentsOf: file)
                guard file.pathExtension.lowercased() == "zip" else {
                    found.append((file.lastPathComponent, data))
                    continue
                }
                let inside = try ZipFile.files(in: data, suffix: ".conf")
                if inside.isEmpty { problems.append("\(file.lastPathComponent): There is no .conf file in it.") }
                found += inside
            } catch { problems.append("\(file.lastPathComponent): \((error as? RequestError)?.message ?? error.localizedDescription)") }
        }
        for (file, data) in found {
            var profile = Profile()
            profile.wireGuard = true
            profile.name = (file as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                guard !profile.name.isEmpty else { throw RequestError(message: "The file has no name.") }
                guard !vpn.store.profiles.contains(where: { $0.name == profile.name }) else { throw RequestError(message: "Another profile has this name.") }
                guard let text = String(data: data, encoding: .utf8) else { throw RequestError(message: "This is not a text file.") }
                _ = try WireGuardConfig(text)
                try Keychain.set(text, for: profile.id)
                try vpn.store.save(profile)
                first = first ?? profile.id
                count += 1
            } catch { problems.append("\(file): \((error as? RequestError)?.message ?? error.localizedDescription)") }
        }
        if let first { load(first) }
        vpn.onChange()
        if !problems.isEmpty { alert("Imported \(count) of \(count + problems.count)", problems.joined(separator: "\n")) }
    }

    func revert() { load(isNew ? vpn.store.profiles.first?.id : draft.id) }

    @discardableResult
    func save() -> Bool {
        guard problem == nil else { return false }
        let profile = draft.trimmed()
        do {
            if profile.isWireGuard { try Keychain.set(config, for: profile.id) }
            else if !password.isEmpty { try Keychain.set(password, for: profile.id) }
            try vpn.store.save(profile)
        } catch {
            alert("The profile was not saved", error.localizedDescription)
            return false
        }
        load(profile.id)
        vpn.onChange()
        return true
    }

    func delete() {
        if isNew { return revert() }
        guard let saved, vpn.connection(saved.id).state == .off,
              alert("Delete “\(saved.name)”?", saved.isWireGuard ? "The tunnel and its private key are removed." : "The profile and its saved password are removed.", action: "Delete") else { return }
        do { try vpn.store.delete(saved.id) } catch { alert("The profile was not deleted", error.localizedDescription) }
        load(vpn.store.profiles.first?.id)
        vpn.onChange()
    }

    /// Asks before unsaved changes are lost.
    func canLeave() -> Bool {
        !isChanged || alert("Discard changes?", "The changes to this profile are not saved.", action: "Discard")
    }

    func discard() { load(isNew ? vpn.store.profiles.first?.id : selection) }

    private func load(_ id: UUID?) {
        password = ""
        selection = id
        draft = vpn.store.profiles.first { $0.id == id } ?? Profile()
        hasPassword = id.map(Keychain.exists) ?? false
        savedConfig = ""
        if draft.isWireGuard {
            do { savedConfig = try Keychain.password(for: draft.id) ?? "" } catch {
                alert("The config of “\(draft.name)” cannot be read", error.localizedDescription)
            }
        }
        config = savedConfig
    }
}

/// The same below the profile list and below the settings, so their dividers are in one line.
private let footerHeight: CGFloat = 46

struct DetailsView: View {
    @ObservedObject var model: DetailsModel
    @ObservedObject var store: ProfileStore

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 190)
            Divider()
            if let id = model.selection {
                ProfilePane(model: model, connection: model.vpn.connection(id)).id(id)
            } else {
                VStack(spacing: 12) {
                    Text("No profiles yet").font(.title3)
                    Button("Add Profile") { model.add() }
                    Button("Import WireGuard Tunnels…") { model.importTunnels() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, minHeight: 540)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selection }, set: { if let id = $0 { model.select(id) } })) {
                ForEach(store.profiles) { ProfileRow(name: $0.name, kind: $0.kind, connection: model.vpn.connection($0.id)).tag($0.id) }
                if model.isNew { Text(model.draft.isWireGuard ? "New Tunnel" : "New Profile").italic().tag(model.draft.id) }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Divider()
            HStack {
                Menu {
                    Button("OpenConnect Profile") { model.add() }
                    Divider()
                    Button("Import WireGuard Tunnels…") { model.importTunnels() }
                    Button("Empty WireGuard Tunnel") { model.add(wireGuard: true) }
                } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Add a profile").accessibilityLabel("Add a profile")
                Button { model.delete() } label: { Image(systemName: "minus").frame(width: 20, height: 20) }
                    .help("Delete this profile").accessibilityLabel("Delete this profile")
                    .disabled(model.selection == nil)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .frame(height: footerHeight)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct ProfileRow: View {
    let name: String
    let kind: String
    @ObservedObject var connection: Connection

    var body: some View {
        HStack {
            Circle().fill(connection.state.color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                Text(kind).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(kind), \(connection.state.title)")
    }
}

struct ProfilePane: View {
    @ObservedObject var model: DetailsModel
    @ObservedObject var connection: Connection

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Circle().fill(connection.state.color).frame(width: 10, height: 10)
                Text(connection.ip.isEmpty ? connection.state.title : "\(connection.state.title) · \(connection.ip)")
                Spacer()
                Picker("", selection: $model.showLog) {
                    Text("Settings").tag(false)
                    Text("Log").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if connection.state == .off {
                    Button("Connect") { model.vpn.connect(model.draft.id) }.disabled(model.isNew || model.isChanged)
                } else {
                    Button("Disconnect") { connection.disconnect() }.disabled(connection.state == .disconnecting)
                }
            }
            .padding(12)
            Divider()
            if model.showLog { logView } else {
                if model.draft.isWireGuard { tunnelSettings } else { settings }
                Divider()
                footer
            }
        }
    }

    private var logView: some View {
        ScrollView {
            Text(connection.log.isEmpty ? "Nothing logged yet." : connection.log.joined(separator: "\n"))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .defaultScrollAnchor(.bottom)
    }

    private var splitHelp: String {
        switch model.draft.split {
        case .off: "The VPN server decides what goes through the VPN, often everything."
        case .include: "One IP, network or host name per line, like 10.20.30.0/24 or git.example.com. Everything else stays outside the VPN."
        case .exclude: "These stay outside the VPN and everything else goes through it. The VPN server must allow internet access."
        }
    }

    private var dnsHelp: String {
        let help = switch model.draft.dns {
        case .server: "The DNS server that the VPN sends looks up all names."
        case .mac: "This Mac’s own DNS looks up all names. What the VPN sends is not used."
        case .custom: "Your DNS server is asked through the VPN, only for these domains. This Mac’s own DNS looks up the rest."
        }
        guard connection.state != .off, let sent = connection.sentDNS else { return help }
        if sent.servers.isEmpty { return help + "\nThe VPN sent no DNS server." }
        return help + "\nThe VPN sent: \(sent.servers)" + (sent.domain.isEmpty ? "" : " for \(sent.domain)")
    }

    private func text(_ key: WritableKeyPath<Profile, String?>) -> Binding<String> {
        Binding(get: { model.draft[keyPath: key] ?? "" }, set: { model.draft[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private var tunnelSettings: some View {
        let config = try? WireGuardConfig(model.config)
        return VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 10) {
                GridRow {
                    Text("Name")
                    TextField("Name", text: $model.draft.name).labelsHidden()
                }
                GridRow {
                    Text("Public key")
                    Text(config?.privateKey.publicKey?.base64 ?? "–")
                        .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
            }
            TextEditor(text: $model.config)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .border(Color(nsColor: .separatorColor))
                .accessibilityLabel("WireGuard config")
            if let ignored = config?.ignored, !ignored.isEmpty {
                Text("\(ignored.joined(separator: ", ")) will not run.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }

    private var settings: some View {
        Form {
            Section {
                TextField("Name", text: $model.draft.name)
                TextField("Server", text: $model.draft.server, prompt: Text("vpn.example.com"))
                TextField("Username", text: $model.draft.username)
                SecureField("Password", text: $model.password, prompt: Text(model.hasPassword ? "Saved in Keychain" : "Required"))
            }
            Section {
                Picker("Through the VPN", selection: $model.draft.split) {
                    Text("Server decides").tag(SplitMode.off)
                    Text("Only these").tag(SplitMode.include)
                    Text("All except these").tag(SplitMode.exclude)
                }
                .pickerStyle(.segmented)
                TextEditor(text: $model.draft.routes)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 80)
                    .disabled(model.draft.split == .off)
                    .opacity(model.draft.split == .off ? 0.4 : 1)
                    .accessibilityLabel("IPs, networks and host names for the splitter")
            } footer: {
                Text(splitHelp)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("DNS", selection: $model.draft.dns) {
                    Text("From the VPN").tag(DNSMode.server)
                    Text("This Mac’s").tag(DNSMode.mac)
                    Text("Custom").tag(DNSMode.custom)
                }
                .pickerStyle(.segmented)
                if model.draft.dns == .custom {
                    TextField("DNS servers", text: text(\.dnsServers), prompt: Text("10.0.0.53"))
                    TextField("Only for domains", text: text(\.dnsDomains), prompt: Text("corp.example"))
                }
            } footer: {
                Text(dnsHelp).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section {
                Toggle("Reconnect automatically", isOn: $model.draft.autoReconnect)
            } footer: {
                Text(model.draft.autoReconnect
                     ? "Logs in again after a drop, or when no traffic comes back, until you disconnect."
                     : "Off: works like openconnect in a terminal. It tries to resume for about 5 minutes, then stays disconnected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Advanced") {
                Picker("Protocol", selection: $model.draft.vpnProtocol) {
                    ForEach(VPNProtocol.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField("Group", text: $model.draft.group, prompt: Text("Optional"))
                TextField("Certificate fingerprint", text: $model.draft.pin, prompt: Text("Asked on first connect if needed"))
                Toggle("Use DTLS (UDP)", isOn: $model.draft.dtls)
            }
        }
        .formStyle(.grouped)
    }

    private var footer: some View {
        HStack {
            if model.isChanged, let problem = model.problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            } else if connection.state != .off {
                Text("Changes are used the next time you connect.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Revert") { model.revert() }.disabled(!model.isChanged && !model.isNew)
            Button("Save") { model.save() }
                .keyboardShortcut("s")
                .buttonStyle(.borderedProminent)
                .disabled(!model.isChanged || model.problem != nil)
        }
        .padding(.horizontal, 12)
        .frame(height: footerHeight)
    }
}

extension Connection.State {
    var title: String {
        switch self {
        case .off: "Not connected"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .reconnecting: "Reconnecting…"
        case .disconnecting: "Disconnecting…"
        }
    }

    var color: Color {
        switch self {
        case .off: .gray
        case .connected: .green
        default: .orange
        }
    }
}
