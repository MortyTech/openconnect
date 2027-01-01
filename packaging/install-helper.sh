#!/bin/sh
# Runs once as root (macOS asks for the admin password). Usage: install-helper.sh <user>
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
user=$1
case "$user" in ''|*[!A-Za-z0-9._-]*) echo "Unsupported user name" >&2; exit 1 ;; esac
source=$(cd "$(dirname "$0")" && pwd)/Helper
target=/Library/PrivilegedHelperTools/OpenConnect
rule=/etc/sudoers.d/openconnect-$(id -u "$user")

# Everything that runs as root is a root-owned copy, so no other program can replace it.
rm -rf "$target.new"
mkdir -p "$target.new"
cp -R "$source/." "$target.new/"
xattr -cr "$target.new"
chown -R root:wheel "$target.new"
chmod -R u=rwX,go=rX "$target.new"
rm -rf "$target"
mv "$target.new" "$target"

temp=$(mktemp)
echo "$user ALL=(root) NOPASSWD: $target/openconnect-helper connect, $target/openconnect-helper wireguard" > "$temp"
visudo -cqf "$temp"
install -o root -g wheel -m 0440 "$temp" "$rule"
rm -f "$temp"
