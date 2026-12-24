#!/bin/sh
# Removes the root helper and the app. Profiles stay in ~/Library/Application Support/OpenConnect.
set -eu
osascript -e 'quit app "OpenConnect"' || true
sudo sh -c 'rm -rf /Library/PrivilegedHelperTools/OpenConnect /etc/sudoers.d/openconnect-*'
rm -rf /Applications/OpenConnect.app
