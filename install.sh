#!/bin/sh
# Installs or updates Sharelink for the current user, on Linux and macOS. Does not use sudo.
#
#   curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.sh | sh
#   ... | sh -s -- --cli                    the command-line tool instead of the app
#   ... | SHARELINK_VERSION=<tag> sh        a certain version instead of the newest
#
# Until version 1.0.0, the newest release may be one that GitHub marks as a pre-release. From then
# on, those are left out.
#
# Every download is compared with the release's SHA256SUMS before anything is unpacked. That finds
# damaged and swapped files. It does not prove who made them: the builds are not signed yet.
set -eu

REPO=infrahomeserver-max/sharelink
TMP=

fail() {
  echo "Sharelink was not installed: $1" >&2
  exit 1
}

download() { # download <address> <file>
  curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 -o "$2" "$1"
}

checksum() {
  if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1
}

# Puts the new version in place, or the old one back if that fails.
replace() { # replace <new> <installed>
  if [ -e "$2" ]; then mv "$2" "$TMP/old"; fi
  if ! mv "$1" "$2"; then
    if [ -e "$TMP/old" ]; then mv "$TMP/old" "$2"; fi
    fail "could not write $2"
  fi
}

# Reads lines with a tag and whether it is a pre-release (true or false). Prints the newest version
# that may be installed. The first tests, called v0.1.0-testN, come before v0.1.0. Tags in any other
# form are left out.
pick_newest() {
  n='(0|[1-9][0-9]*)'
  # Each becomes "major minor patch kind number tag".
  sed -nE -e "s/^(v0\.$n\.$n) (true|false)\$/0 \2 \3 1 0 \1/p" \
    -e "s/^(v([1-9][0-9]*)\.$n\.$n) false\$/\2 \3 \4 1 0 \1/p" \
    -e "s/^(v0\.1\.0-test$n) true\$/0 1 0 0 \2 \1/p" |
    sort -k 1,1n -k 2,2n -k 3,3n -k 4,4n -k 5,5n | tail -n 1 | cut -d ' ' -f 6
}

newest() {
  # GitHub's address for the "latest" release leaves out pre-releases, so this asks for the list.
  download "https://api.github.com/repos/$REPO/releases?per_page=100" "$TMP/releases" ||
    fail "could not ask GitHub for the newest version"
  # In each release, "tag_name" comes before "prerelease".
  grep -oE '"tag_name": *"[^"]*"|"prerelease": *(true|false)' "$TMP/releases" |
    cut -d : -f 2 | tr -d ' "' | paste -d ' ' - - | pick_newest
}

main() {
  what=app
  for option; do
    case "$option" in
      --cli) what=cli ;;
      *) fail "unknown option $option. There is only --cli" ;;
    esac
  done
  [ "$(id -u)" != 0 ] || fail "run it as your normal user, without sudo"
  command -v curl > /dev/null || fail "it needs curl"

  case "$(uname -s) $(uname -m)" in
    'Linux x86_64') system=linux; kind=tar.gz ;;
    'Darwin arm64') system=macos; kind=zip ;;
    *) fail "there is no build for $(uname -s) on $(uname -m). See 'Build from source' in the README" ;;
  esac

  if [ "$what" = cli ]; then
    file="sharelink-$system.tar.gz"; folder="$HOME/.local/bin"; name=sharelink
  elif [ "$system" = linux ]; then
    file="sharelink-app-linux.$kind"; folder="$HOME/.local/opt"; name=sharelink-app
  else
    file="sharelink-app-macos.$kind"; folder=/Applications; name=sharelink_app.app
    [ -w "$folder" ] || folder="$HOME/Applications"
  fi

  mkdir -p "$folder"
  # In the same folder, so that putting the new version in place is only a rename.
  TMP=$(mktemp -d "$folder/.sharelink-install.XXXXXX")
  trap 'rm -rf "$TMP"' EXIT
  trap 'exit 1' HUP INT TERM

  tag=${SHARELINK_VERSION:-$(newest)}
  [ -n "$tag" ] || fail "there is no release yet"
  case "$tag" in
    *[!A-Za-z0-9.-]*) fail "$tag is not a version" ;;
  esac

  echo "Installing Sharelink $tag ($file)"
  from="https://github.com/$REPO/releases/download/$tag"
  download "$from/SHA256SUMS" "$TMP/SHA256SUMS" || fail "version $tag has no list of checksums"
  download "$from/$file" "$TMP/$file" || fail "could not download $file"

  want=$(awk -v file="$file" '$2 == file { print $1 }' "$TMP/SHA256SUMS")
  [ "${#want}" = 64 ] || fail "there is no checksum for $file"
  [ "$(checksum "$TMP/$file")" = "$want" ] ||
    fail "$file does not match its checksum. It is damaged, or someone changed it"
  echo "The checksum is right"

  mkdir "$TMP/new"
  case "$file" in
    *.zip) ditto -x -k "$TMP/$file" "$TMP/new" ;;
    *) tar -xzf "$TMP/$file" -C "$TMP/new" ;;
  esac
  [ -e "$TMP/new/$name" ] || fail "$file does not contain $name"

  if [ "$what" = cli ]; then
    "$TMP/new/$name" --version > /dev/null || fail "it does not run on this system"
  elif [ "$system" = linux ] && [ -e "$folder/$name" ] && [ ! -e "$folder/$name/sharelink_app" ]; then
    fail "$folder/$name exists, but is not Sharelink"
  fi
  replace "$TMP/new/$name" "$folder/$name"
  echo "Installed Sharelink $tag in $folder/$name"

  if [ "$what" = cli ]; then
    case ":$PATH:" in
      *":$folder:"*) echo "Start it with: sharelink --help" ;;
      *) echo "Start it with: $folder/sharelink --help (this folder is not in your PATH)" ;;
    esac
  elif [ "$system" = linux ]; then
    mkdir -p "$HOME/.local/share/applications"
    cat > "$HOME/.local/share/applications/sharelink.desktop" << EOF
[Desktop Entry]
Type=Application
Name=Sharelink
Comment=Send files between your devices
Exec="$folder/$name/sharelink_app"
Icon=$folder/$name/data/sharelink.png
StartupWMClass=dev.sharelink.sharelink_app
Categories=Network;FileTransfer;
EOF
    echo "Start Sharelink from the application menu, or with: $folder/$name/sharelink_app"
  else
    echo "Start it with: open \"$folder/$name\""
  fi
  echo "If it was open during an update, close it and start it again."
}

# On the last line, so that a download that breaks off runs nothing.
main "$@"
