import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var vpn: VPNManager!
    private var statusItem: NSStatusItem!
    private var window: NSWindow?
    private var details: DetailsModel?
    private var quitting = false

    func applicationDidFinishLaunching(_: Notification) {
        do { vpn = VPNManager(store: try ProfileStore()) } catch {
            alert("OpenConnect cannot read its profiles", error.localizedDescription)
            exit(1)
        }
        vpn.onChange = { [weak self] in self?.refresh() }
        vpn.onNeedsPassword = { [weak self] profile in
            self?.showDetails()
            self?.details?.open(profile.id)
        }
        NSApp.mainMenu = editMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = NSMenu()
        statusItem.menu?.autoenablesItems = false
        refresh()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.vpn.wake() }
        }
        if vpn.store.profiles.isEmpty { showDetails() }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showDetails()
        return false
    }

    /// Quit waits until every VPN is down, so no routes are left behind.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        if let details, window?.isVisible == true, !details.canLeave() { return .terminateCancel }
        guard vpn.isBusy else { return .terminateNow }
        quitting = true
        vpn.disconnectAll()
        return .terminateLater
    }

    private func refresh() {
        if quitting, !vpn.isBusy { return NSApp.reply(toApplicationShouldTerminate: true) }
        let active = vpn.active
        let connected = active.filter { vpn.connection($0.id).state == .connected }

        let look: Glyph.Status = active.isEmpty ? .off : connected.count == active.count ? .on : .busy
        let status = active.isEmpty ? "OpenConnect: not connected"
            : active.map { "\($0.name): \(vpn.connection($0.id).state.title)" }.joined(separator: "\n")
        statusItem.button?.image = Glyph.menuBar(look, description: status)
        statusItem.button?.appearsDisabled = active.isEmpty
        statusItem.button?.toolTip = status

        let menu = statusItem.menu!
        menu.removeAllItems()
        if active.isEmpty {
            menu.addItem(withTitle: "No VPN Connected", action: nil, keyEquivalent: "").isEnabled = false
        } else {
            let ips = connected.map { vpn.connection($0.id).ip }.filter { !$0.isEmpty }.joined(separator: ", ")
            let names = active.map(\.name).joined(separator: ", ")
            add("Disconnect All (\(names))" + (ips.isEmpty ? "" : " IP: \(ips)"), #selector(disconnectAll), to: menu)
        }
        menu.addItem(.separator())
        add("VPN Details…", #selector(showDetails), to: menu)
        menu.addItem(.separator())
        for profile in vpn.store.profiles {
            let state = vpn.connection(profile.id).state
            let title = switch state {
            case .off: "Connect \(profile.name)"
            case .connected: "Disconnect \(profile.name)"
            default: "Disconnect \(profile.name) (\(state.title))"
            }
            let item = add(title, #selector(toggle), to: menu)
            item.representedObject = profile.id
            item.state = state == .off ? .off : state == .connected ? .on : .mixed
            item.isEnabled = state != .disconnecting
        }
        if !vpn.store.profiles.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Version \(Helper.appVersion)", action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(withTitle: "Quit OpenConnect", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func toggle(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        if vpn.connection(id).state == .off { vpn.connect(id) } else { vpn.connection(id).disconnect() }
    }

    @objc private func disconnectAll() { vpn.disconnectAll() }

    @objc private func showDetails() {
        if window == nil {
            let model = DetailsModel(vpn: vpn)
            let new = NSWindow(contentViewController: NSHostingController(rootView: DetailsView(model: model, store: vpn.store)))
            new.title = "OpenConnect"
            new.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            new.isReleasedWhenClosed = false
            new.setContentSize(NSSize(width: 740, height: 640))
            new.center()
            new.delegate = self
            details = model
            window = new
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_: NSWindow) -> Bool {
        guard let details, details.canLeave() else { return false }
        details.discard()
        return true
    }

    /// A menu bar app shows no main menu, but copy, paste and ⌘W work only when the items exist.
    private func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        let main = NSMenu(), item = NSMenuItem()
        main.addItem(NSMenuItem())
        item.submenu = edit
        main.addItem(item)
        return main
    }
}
