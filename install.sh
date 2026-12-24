#!/bin/sh
# Installs or updates Sharelink for the current user, on Linux and macOS. Does not use sudo.
#
#   curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.sh | sh
#   ... | sh -s -- --cli                    the command-line tool instead of the app
#   ... | sh -s -- --pre                    the newest version, even if it is a test version
#   ... | SHARELINK_VERSION=<tag> sh        a certain version instead of the newest
#
# Without --pre, it installs the newest finished release. Until there is one, it installs the newest
# test version, and says so.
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

# Turns tags into "major minor patch kind number tag", lowest version first. The kind is 2 for a real
# release, 1 for -rc.N and 0 for the first tests, called -testN. Sorted as plain semantic versions,
# those would come after every rc. Other tags are left out.
sort_versions() {
  n='(0|[1-9][0-9]*)'
  sed -nE -e "s/^v$n\.$n\.$n\$/\1 \2 \3 2 0 &/p" \
    -e "s/^v$n\.$n\.$n-rc\.$n\$/\1 \2 \3 1 \4 &/p" \
    -e "s/^v$n\.$n\.$n-test$n\$/\1 \2 \3 0 \4 &/p" |
    sort -k 1,1n -k 2,2n -k 3,3n -k 4,4n -k 5,5n
}

newest() { # newest <yes: also test versions>
  # GitHub's address for the "latest" release leaves out test versions, so this asks for the list.
  download "https://api.github.com/repos/$REPO/releases?per_page=100" "$TMP/releases" ||
    fail "could not ask GitHub for the newest version"
  grep -o '"tag_name": *"[^"]*"' "$TMP/releases" | cut -d '"' -f 4 | sort_versions |
    awk -v pre="$1" '{ any = $6 } $4 == 2 { real = $6 } END { print (pre == "yes" || real == "") ? any : real }'
}

main() {
  what=app
  pre=no
  for option; do
    case "$option" in
      --cli) what=cli ;;
      --pre) pre=yes ;;
      *) fail "unknown option $option. There are --cli and --pre" ;;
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

  tag=${SHARELINK_VERSION:-$(newest "$pre")}
  [ -n "$tag" ] || fail "there is no release yet"
  case "$tag" in
    *[!A-Za-z0-9.-]*) fail "$tag is not a version" ;;
    *-*) echo "$tag is a test version" ;;
  esac

  echo "Downloading $file, version $tag"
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
  echo "Installed $folder/$name"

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
