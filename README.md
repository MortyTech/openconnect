<img src="packaging/icon.png" width="128" alt="App icon: an O with two network cables wound around it">

# OpenConnect for Mac

An unofficial, native macOS menu bar app for the [OpenConnect](https://www.infradead.org/openconnect/) command line client, with profiles and built-in split tunnelling. No terminal window to keep open.

It connects to the VPNs that client supports: Cisco AnyConnect and ocserv, Fortinet, Palo Alto GlobalProtect, Pulse and Juniper, F5 and Array Networks.

<p>
  <img src="docs/menu.png" width="400" alt="The menu: Disconnect All with the VPN address, VPN Details, a checked connected profile and a second profile to connect">
  <img src="docs/window.png" width="440" alt="The details window: profile list, server, username, password, the splitter with its list of IPs and automatic reconnect">
</p>

- **Profiles**: connect and disconnect each one from the menu bar, several at the same time.
- **Splitter**: choose per profile what goes through the VPN. The list takes IPv4 addresses, networks and host names.
  - *Server decides*: no splitter.
  - *Only these*: only your list goes through the VPN, and the Mac's DNS settings are not changed.
  - *All except these*: everything goes through the VPN except your list. The server must allow internet access. You choose whether DNS goes through the VPN too.
- **Passwords** are kept in the macOS Keychain.
- **Certificates**: an unknown server certificate is shown for you to approve, then pinned.
- **Automatic reconnect** per profile (off by default): logs in again after a dropped connection, and also when the VPN looks connected but no traffic comes back. Off, it works like `openconnect` in a terminal.
- **Idle connections** are kept open: when nothing arrives for a while, the app asks the server if it is still there.

Login is by username and password. One-time codes, browser (SSO) login and client certificates are not supported yet.

## Install

Download the DMG from [Releases](https://github.com/MortyTech/openconnect/releases) and drag OpenConnect to Applications. It needs an Apple Silicon Mac with macOS 15 or later. Nothing else has to be installed.

The app is not notarized by Apple, so macOS blocks it the first time. Open it once, then go to System Settings → Privacy & Security and click **Open Anyway**.

On the first connect, macOS asks for an admin password once to install the network helper. It asks again after an update.

### Build it yourself

You need [Homebrew](https://brew.sh) and the Xcode Command Line Tools (`xcode-select --install`).

```sh
brew install openconnect
./build.sh install
```

A build made on your Mac needs the same macOS version or later.

To remove the app, run `packaging/uninstall.sh`.

## Security

Changing routes needs root, so the app has a small helper. This is what it can and cannot do:

- The helper, the OpenConnect client and its libraries are copied to `/Library/PrivilegedHelperTools/OpenConnect`, owned by root, so other programs cannot replace them.
- One rule in `/etc/sudoers.d` lets your user start only this helper, only with the `connect` argument, without a password. **This means any program running as your user can also start a VPN connection through it.**
- The helper checks every value again and never accepts scripts or extra OpenConnect options.
- For host names that only the VPN's DNS server knows, the helper adds marked lines to `/etc/hosts` and removes them when the VPN goes down.
- The VPN password goes through a pipe, never on a command line. Your username and the server address are visible in the process list.
- The app contacts only your VPN server. It has no telemetry and no update check.

## Development

- Tests: `swift test`. App only: `./build.sh`. DMG: `./build.sh dmg`.
- Release: push a tag like `v1.2.3`. GitHub Actions builds the DMG and attaches it to a release.
- `Sources/OpenConnect`: the app. `Sources/openconnect-helper`: the root helper. `Sources/OpenConnectCore`: shared checks, routes, splitter and log reading.
- Profiles are in `~/Library/Application Support/OpenConnect/profiles.json`.
- The icon is drawn in `Sources/OpenConnect/Glyph.swift`. After a change, run `packaging/make-icon.sh`.
- Host names are looked up when the VPN connects. If an address changes later, connect again. Wildcards like `*.example.com` are not supported, and the splitter's list is IPv4 only.
- With only the Command Line Tools, SwiftUI's `@State` does not build on the macOS 27 SDK, so views keep their state in `ObservableObject` classes.

## License

This app's own code is under the [MIT License](LICENSE). The built app also contains the OpenConnect client (LGPL 2.1), vpnc-script (GPL 2 or later) and their libraries from Homebrew, under their own licenses. License texts and source links are in `OpenConnect.app/Contents/Resources/Licenses`.

This project is not affiliated with the OpenConnect project or any VPN vendor.
