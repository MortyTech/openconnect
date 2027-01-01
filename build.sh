#!/bin/bash
# Builds build/OpenConnect.app. "./build.sh install" also copies it to /Applications,
# "./build.sh dmg" also makes build/OpenConnect-<version>-<arch>.dmg. VERSION=1.2.3 sets the version.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=build/OpenConnect.app
helper=$app/Contents/Resources/Helper
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$helper/bin" "$helper/lib"
cp packaging/Info.plist "$app/Contents/"
plist() { /usr/libexec/PlistBuddy -c "Set :$1 $2" "$app/Contents/Info.plist"; }
if [[ -n ${VERSION:-} ]]; then plist CFBundleShortVersionString "$VERSION"; plist CFBundleVersion "$VERSION"; fi
# Homebrew's libraries run only on the macOS version they were made for, or later.
plist LSMinimumSystemVersion "$(sw_vers -productVersion | cut -d. -f1).0"
cp "$bin/OpenConnect" "$app/Contents/MacOS/"
cp packaging/install-helper.sh packaging/AppIcon.icns "$app/Contents/Resources/"
cp "$bin/openconnect-helper" "$helper/"

# Bundle Homebrew's openconnect with its libraries, and wireguard-go, which needs none: the root helper must not run files from
# /opt/homebrew, which any program of the user can change.
brew=$(brew --prefix)
cp "$brew/etc/vpnc/vpnc-script" "$helper/"
cp -L "$brew/bin/openconnect" "$brew/bin/wireguard-go" "$helper/bin/"
chmod u+w "$helper/bin/wireguard-go"
codesign -fs - "$helper/bin/wireguard-go" 2>/dev/null
licenses=$app/Contents/Resources/Licenses
mkdir "$licenses"
echo "Homebrew packages in this app and where their source code is:" > "$licenses/SOURCES.txt"
echo "vpnc-script (GPL-2.0-or-later): https://gitlab.com/openconnect/vpnc-scripts" >> "$licenses/SOURCES.txt"
# Copies the license files of the Homebrew package that a file belongs to.
license() {
  local cellar name version
  cellar=$(realpath "$1"); cellar=${cellar#"$brew"/Cellar/}
  name=${cellar%%/*}; version=${cellar#*/}; version=${version%%/*}
  [[ -d $licenses/$name ]] && return
  mkdir "$licenses/$name"
  find "$brew/Cellar/$name/$version" -maxdepth 1 -type f \( -iname 'COPYING*' -o -iname 'LICEN[CS]E*' -o -iname 'COPYRIGHT*' \) -exec cp {} "$licenses/$name/" \;
  brew info --json=v2 "$name" | /usr/bin/plutil -extract formulae.0 json -o "$licenses/info" -
  echo "$name $version ($(plutil -extract license raw "$licenses/info")): $(plutil -extract urls.stable.url raw "$licenses/info")" >> "$licenses/SOURCES.txt"
  rm "$licenses/info"
}
license "$brew/bin/openconnect"
license "$brew/bin/wireguard-go"
deps() { otool -L "$1" | awk 'NR>1 {print $1}' | grep -vE '^(/usr/lib|/System)/' || true; }
queue=("$helper/bin/openconnect")
while ((${#queue[@]})); do
  file=${queue[0]}; queue=("${queue[@]:1}")
  chmod u+w "$file"
  changes=()
  for dep in $(deps "$file"); do
    name=$(basename "$dep")
    [[ $name == "$(basename "$file")" ]] && continue
    [[ $dep == "$brew"/* ]] || { echo "Unexpected library path $dep in $file" >&2; exit 1; }
    changes+=(-change "$dep" "@executable_path/../lib/$name")
    [[ -e $helper/lib/$name ]] || { cp -L "$dep" "$helper/lib/$name"; queue+=("$helper/lib/$name"); license "$dep"; }
  done
  [[ $file == */lib/* ]] && changes+=(-id "@executable_path/../lib/$(basename "$file")")
  install_name_tool "${changes[@]}" "$file" 2>/dev/null
  codesign -fs - "$file" 2>/dev/null
done

# The app compares this with the installed helper to know when to install it again.
(cd "$helper" && find . -type f | sort | xargs shasum -a 256 | shasum -a 256 | cut -c1-64) > "$app/Contents/Resources/id"
mv "$app/Contents/Resources/id" "$helper/BUILD_ID"
codesign -fs - "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"

if [[ ${1:-} == install ]]; then
  rm -rf /Applications/OpenConnect.app
  cp -R "$app" /Applications/
  echo "Installed /Applications/OpenConnect.app"
fi

if [[ ${1:-} == dmg ]]; then
  stage=$(mktemp -d)
  trap 'rm -rf "$stage"' EXIT
  cp -R "$app" "$stage/"
  ln -s /Applications "$stage/Applications"
  dmg=build/OpenConnect-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")-$(uname -m).dmg
  rm -f "$dmg"
  hdiutil create -quiet -volname OpenConnect -srcfolder "$stage" -format UDZO "$dmg"
  echo "Made $dmg"
fi
