<img src="packaging/icon.png" width="128" alt="App icon: a green and a blue ring, linked">

# OpenConnect for Mac

An unofficial, native macOS menu bar app for the [OpenConnect](https://www.infradead.org/openconnect/) command line client, with profiles and built-in split tunnelling. No terminal window to keep open.

It connects to the VPNs that client supports: Cisco AnyConnect and ocserv, Fortinet, Palo Alto GlobalProtect, Pulse and Juniper, F5 and Array Networks. It also runs [WireGuard](https://www.wireguard.com/) tunnels, several at the same time.

<p>
  <img src="docs/menu.png" width="400" alt="The menu: Disconnect All with the addresses of both connected VPNs, VPN Details, two checked connected profiles and two more to connect">
  <img src="docs/window.png" width="440" alt="The details window: profile list with the kind of each VPN, server, username, password, the splitter with its list and a custom DNS server for one domain">
  <img src="docs/wireguard.png" width="440" alt="A WireGuard tunnel in the details window: name, public key and the config as text">
</p>

- **Profiles**: connect and disconnect each one from the menu bar, several at the same time.
- **Splitter**: choose per profile what goes through the VPN. The list takes IPv4 addresses, networks and host names.
  - *Server decides*: no splitter.
  - *Only these*: only your list goes through the VPN.
  - *All except these*: everything goes through the VPN except your list. The server must allow internet access.
- **DNS**: choose per profile who looks up names. The window shows what the VPN server sent, also when it is not used.
  - *From the VPN*: the DNS servers that the VPN server sends.
  - *This Mac's*: what the server sends is ignored. This is the default for *Only these*.
  - *Custom*: your own DNS servers, asked through the VPN and only for the domains you enter.
- **Passwords** are kept in the macOS Keychain.
- **Certificates**: an unknown server certificate is shown for you to approve, then pinned.
- **Automatic reconnect** per profile (off by default): logs in again after a dropped connection, and also when the VPN looks connected but no traffic comes back. Off, it works like `openconnect` in a terminal.
- **Idle connections** are kept open: when nothing arrives for a while, the app asks the server if it is still there.
- **WireGuard**: import `.conf` files or a zip file with several of them, or start with an empty tunnel and a new key. The config is edited as text.
  - Tunnels are up at the same time as long as their `AllowedIPs` do not overlap. If they do, the second one is not connected and the message shows both networks. Importing them is always possible.
  - With a domain in the DNS line, like `DNS = 10.43.0.10, cluster.local`, that server is asked only for names in this domain and the Mac's own DNS stays in use for the rest. Without a domain, or when all traffic goes through the tunnel, it is asked for everything.
  - Commands in a config (`PostUp` and the like) never run.
  - Tunnels that are up in another app, like WireGuard's own, are noticed only when they use exactly the same network.

Login to an OpenConnect server is by username and password. One-time codes, browser (SSO) login and client certificates are not supported yet.

## Install

Download the DMG from [Releases](https://github.com/MortyTech/openconnect/releases) and drag OpenConnect to Applications. It needs an Apple Silicon Mac with macOS 15 or later. Nothing else has to be installed.

The app is not notarized by Apple, so macOS blocks it the first time. Open it once, then go to System Settings → Privacy & Security and click **Open Anyway**.

On the first connect, macOS asks for an admin password once to install the network helper. It asks again after an update.

### Build it yourself

You need [Homebrew](https://brew.sh) and the Xcode Command Line Tools (`xcode-select --install`).

```sh
brew install openconnect wireguard-go
./build.sh install
```

A build made on your Mac needs the same macOS version or later.

To remove the app, run `packaging/uninstall.sh`.

## Security

Changing routes needs root, so the app has a small helper. This is what it can and cannot do:

- The helper, the OpenConnect client with its libraries and wireguard-go are copied to `/Library/PrivilegedHelperTools/OpenConnect`, owned by root, so other programs cannot replace them.
- One rule in `/etc/sudoers.d` lets your user start only this helper, only with the argument `connect` or `wireguard`, without a password. **This means any program running as your user can also start a VPN connection through it.**
- The helper checks every value again and never accepts scripts, commands from a WireGuard config or extra OpenConnect options.
- For host names that only the VPN's DNS server knows, the helper adds marked lines to `/etc/hosts` and removes them when the VPN goes down.
- A WireGuard config is kept in the macOS Keychain, because it has the private key.
- The VPN password and the WireGuard config go through a pipe, never on a command line. Your username and the server address are visible in the process list.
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

This app's own code is under the [MIT License](LICENSE). The built app also contains the OpenConnect client (LGPL 2.1), wireguard-go (MIT), vpnc-script (GPL 2 or later) and their libraries from Homebrew, under their own licenses. License texts and source links are in `OpenConnect.app/Contents/Resources/Licenses`.

This project is not affiliated with the OpenConnect project, the WireGuard project or any VPN vendor. WireGuard is a registered trademark of Jason A. Donenfeld.
