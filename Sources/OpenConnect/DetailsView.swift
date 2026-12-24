import OpenConnectCore
import ServiceManagement
import SwiftUI

@MainActor
final class DetailsModel: ObservableObject {
    let vpn: VPNManager
    @Published private(set) var selection: UUID?
    @Published var draft = Profile()
    /// Empty means: keep the saved password.
    @Published var password = ""
    @Published private(set) var hasPassword = false
    @Published var showLog = false
    @Published private(set) var openAtLogin = SMAppService.mainApp.status == .enabled

    init(vpn: VPNManager) {
        self.vpn = vpn
        load(vpn.store.profiles.first?.id)
    }

    var saved: Profile? { vpn.store.profiles.first { $0.id == draft.id } }
    var isNew: Bool { selection != nil && saved == nil }
    var isChanged: Bool { selection != nil && (draft != (saved ?? Profile(id: draft.id)) || !password.isEmpty) }

    var problem: String? {
        let p = draft.trimmed()
        if p.name.isEmpty { return "Enter a name." }
        if vpn.store.profiles.contains(where: { $0.id != p.id && $0.name == p.name }) { return "Another profile has this name." }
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

    func add() {
        guard canLeave() else { return }
        draft = Profile()
        password = ""
        hasPassword = false
        showLog = false
        selection = draft.id
    }

    func revert() { load(isNew ? vpn.store.profiles.first?.id : draft.id) }

    @discardableResult
    func save() -> Bool {
        guard problem == nil else { return false }
        let profile = draft.trimmed()
        do {
            if !password.isEmpty { try Keychain.set(password, for: profile.id) }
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
              alert("Delete “\(saved.name)”?", "The profile and its saved password are removed.", action: "Delete") else { return }
        do { try vpn.store.delete(saved.id) } catch { alert("The profile was not deleted", error.localizedDescription) }
        load(vpn.store.profiles.first?.id)
        vpn.onChange()
    }

    /// Asks before unsaved changes are lost.
    func canLeave() -> Bool {
        !isChanged || alert("Discard changes?", "The changes to this profile are not saved.", action: "Discard")
    }

    func discard() { load(isNew ? vpn.store.profiles.first?.id : selection) }

    func setOpenAtLogin(_ on: Bool) {
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch {
            alert("The login item was not changed", error.localizedDescription)
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func load(_ id: UUID?) {
        password = ""
        selection = id
        draft = vpn.store.profiles.first { $0.id == id } ?? Profile()
        hasPassword = id.map(Keychain.exists) ?? false
    }
}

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
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, minHeight: 540)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selection }, set: { if let id = $0 { model.select(id) } })) {
                ForEach(store.profiles) { ProfileRow(name: $0.name, connection: model.vpn.connection($0.id)).tag($0.id) }
                if model.isNew { Text("New Profile").italic().tag(model.draft.id) }
            }
            .listStyle(.sidebar)
            Divider()
            HStack {
                Button { model.add() } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                    .help("Add a profile").accessibilityLabel("Add a profile")
                Button { model.delete() } label: { Image(systemName: "minus").frame(width: 20, height: 20) }
                    .help("Delete this profile").accessibilityLabel("Delete this profile")
                    .disabled(model.selection == nil)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
            Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: model.setOpenAtLogin))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .bottom], 10)
            Text("Version \(Helper.appVersion)")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .bottom], 10)
        }
    }
}

struct ProfileRow: View {
    let name: String
    @ObservedObject var connection: Connection

    var body: some View {
        HStack {
            Circle().fill(connection.state.color).frame(width: 8, height: 8)
            Text(name).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(connection.state.title)")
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
            if model.showLog { logView } else { settings }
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
        case .exclude: "These stay outside the VPN and everything else goes through it. The VPN server must allow internet access. "
            + (model.draft.vpnDNS ? "Names are looked up by the VPN’s DNS server." : "Names are looked up by this Mac’s own DNS server, outside the VPN.")
        }
    }

    private var settings: some View {
        VStack(spacing: 0) {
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
                    if model.draft.split == .exclude {
                        Toggle("DNS through the VPN", isOn: $model.draft.vpnDNS)
                    }
                } footer: {
                    Text(splitHelp)
                        .font(.caption).foregroundStyle(.secondary)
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
            Divider()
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
            .padding(12)
        }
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
