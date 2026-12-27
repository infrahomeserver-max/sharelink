#!/bin/bash
# Tests install.sh with invented releases, and stand-ins for curl and the macOS programs. Downloads
# nothing, and installs only below target/install-test.
# Not covered: real downloads, a real Mac, and install.ps1, which has install-test.ps1.
set -uo pipefail
cd "$(dirname "$0")/.."
WORK="$PWD/target/install-test"
WEB="$WORK/web"
FAILED=0
rm -rf "$WORK"
mkdir -p "$WORK/bin" "$WEB" "$WORK/build/sharelink-app"

pass() { echo "PASS  $1"; }
flunk() { echo "FAIL  $1"; cat "$WORK/log"; FAILED=1; }

# The last argument is the address, and the one after -o the file.
cat > "$WORK/bin/curl" << EOF
#!/bin/bash
while [ \$# -gt 1 ]; do if [ "\$1" = -o ]; then out=\$2; fi; shift; done
case "\$1" in
  https://api.github.com/*) cp "$WEB/releases" "\$out" ;;
  https://github.com/infrahomeserver-max/sharelink/releases/download/*) cp "$WEB/\${1#*/download/}" "\$out" 2> /dev/null || exit 22 ;;
  *) exit 6 ;;
esac
EOF
cat > "$WORK/bin/uname" << 'EOF'
#!/bin/bash
if [ "$1" = -s ]; then echo "${SYSTEM% *}"; else echo "${SYSTEM#* }"; fi
EOF
cat > "$WORK/bin/ditto" << 'EOF'
#!/bin/bash
tar -xf "$3" -C "$4"
EOF
chmod +x "$WORK"/bin/*

release() { # release <tag>
  local dir="$WEB/$1" build="$WORK/build"
  mkdir -p "$dir" "$build/sharelink_app.app"
  echo "app $1" > "$build/sharelink-app/sharelink_app"
  echo "app $1" > "$build/sharelink_app.app/program"
  printf '#!/bin/sh\necho "sharelink %s"\n' "$1" > "$build/sharelink"
  chmod +x "$build/sharelink"
  tar -czf "$dir/sharelink-app-linux.tar.gz" -C "$build" sharelink-app
  tar -czf "$dir/sharelink-linux.tar.gz" -C "$build" sharelink
  tar -cf "$dir/sharelink-app-macos.zip" -C "$build" sharelink_app.app
  (cd "$dir" && sha256sum -- * > "$WORK/sums" && mv "$WORK/sums" SHA256SUMS)
}
releases() { # releases <tags, in GitHub's order>, with a + before a real release
  local tag pre
  {
    echo '['
    for tag; do
      case "$tag" in +*) pre=false ;; *) pre=true ;; esac
      printf '  {\n    "tag_name": "%s",\n    "draft": false,\n    "prerelease": %s,\n' "${tag#+}" "$pre"
      printf '    "body": "\\"tag_name\\": \\"v99.0.0\\", \\"prerelease\\": false"\n  },\n'
    done
    echo ']'
  } > "$WEB/releases"
}

install() { # install <home> <system> [options]
  local home="$WORK/$1" system="$2"; shift 2
  mkdir -p "$home"
  HOME="$home" SYSTEM="$system" PATH="$WORK/bin:$PATH" sh install.sh "$@" > "$WORK/log" 2>&1
}
works() { local what="$1"; shift; if install "$@"; then pass "$what"; else flunk "$what"; fi; }
refuses() { # refuses <what> <words in the message> <home> <system> [options]
  local what="$1" words="$2"; shift 2
  if ! install "$@" && grep -q "$words" "$WORK/log"; then pass "$what"; else flunk "$what"; fi
}
has() { if grep -qs "$3" "$WORK/$2"; then pass "$1"; else flunk "$1"; fi; }
clean() { # no leftovers, whether it worked or not
  if [ -z "$(find "$WORK" -name '.sharelink-install.*')" ]; then pass "nothing is left over"; else flunk "nothing is left over"; fi
}

for tag in v0.1.0-test1 v0.1.0-test2 v0.1.0 v0.1.1 v0.1.2 v0.1.10 v0.9.0 v0.10.0 v1.0.0 v1.1.0 v2.0.0; do
  release "$tag"
done
picks() { # picks <what> <version> <tags>
  local what="$1" want="$2"; shift 2
  releases "$@"
  if install pick "Linux x86_64" --cli && grep -qF "Installing Sharelink $want (" "$WORK/log" &&
    grep -qF "Installed Sharelink $want in " "$WORK/log"; then
    pass "$what"
  else flunk "$what"; fi
}
picks "an old test version installs if there is nothing else" v0.1.0-test2 v0.1.0-test2 v0.1.0-test1
picks "a plain version is newer than the old tests" v0.1.0 v0.1.0-test2 v0.1.0
picks "a pre-release installs before 1.0.0" v0.1.1 v0.1.1 v0.1.0-test2
picks "versions are sorted by number" v0.1.10 v0.1.2 v0.1.10 v0.1.1
picks "also in the middle number" v0.10.0 v0.9.0 v0.10.0 v0.1.10
picks "a newer pre-release wins over a real one before 1.0.0" v0.1.2 v0.1.2 +v0.1.1
picks "a real one wins if it is newer" v0.1.2 v0.1.1 +v0.1.2
picks "from 1.0.0 on, a real release installs" v1.1.0 v0.10.0 +v1.0.0 +v1.1.0
picks "and a pre-release does not" v1.0.0 v2.0.0 v1.1.0 +v1.0.0 v0.10.0
picks "not even if it is the only one from 1.0.0 on" v0.10.0 v1.0.0 v0.10.0
picks "tags in another form are left out" v0.1.0 +nightly +v3.0 +v3.0.0-rc.1 +v03.0.0 v0.3.0-rc.1 v0.3.0-test1 v0.1.0

releases v0.1.1
works "the app installs on Linux" linux "Linux x86_64"
has "in the right place" linux/.local/opt/sharelink-app/sharelink_app "app v0.1.1"
has "with a menu entry" linux/.local/share/applications/sharelink.desktop "Exec=\"$WORK/linux/.local/opt/sharelink-app/sharelink_app\""
has "with its icon" linux/.local/share/applications/sharelink.desktop "^Icon=$WORK/linux/.local/opt/sharelink-app/data/sharelink.png\$"
has "which the window finds" linux/.local/share/applications/sharelink.desktop "^StartupWMClass=dev.sharelink.sharelink_app\$"
releases v0.1.2 v0.1.1
works "it updates" linux "Linux x86_64"
has "to the newest version" linux/.local/opt/sharelink-app/sharelink_app "app v0.1.2"
works "the command-line tool installs" linux "Linux x86_64" --cli
has "and is the right one" linux/.local/bin/sharelink "v0.1.2"
SHARELINK_VERSION=v0.1.1 works "a chosen version installs" chosen "Linux x86_64"
has "and is that version" chosen/.local/opt/sharelink-app/sharelink_app "app v0.1.1"
if [ -w /Applications ]; then echo "SKIP  macOS: this computer has a real /Applications"; else
  works "the app installs on macOS" mac "Darwin arm64"
  has "in the user's folder if the shared one is closed" mac/Applications/sharelink_app.app/program "app v0.1.2"
fi
clean

refuses "an Intel Mac is refused" "no build for" other "Darwin x86_64"
refuses "ARM Linux is refused" "no build for" other "Linux aarch64"
refuses "an unknown option is refused" "unknown option" other "Linux x86_64" --all
SHARELINK_VERSION=../x refuses "a strange version is refused" "not a version" other "Linux x86_64"
mkdir -p "$WORK/taken/.local/opt/sharelink-app"
echo mine > "$WORK/taken/.local/opt/sharelink-app/notes"
refuses "another folder with that name is kept" "is not Sharelink" taken "Linux x86_64"
has "with its files" taken/.local/opt/sharelink-app/notes mine

echo x >> "$WEB/v0.1.2/sharelink-app-linux.tar.gz"
refuses "a changed download is refused" "does not match its checksum" linux "Linux x86_64"
has "and the old version still there" linux/.local/opt/sharelink-app/sharelink_app "app v0.1.2"
refuses "also at the first install" "does not match its checksum" fresh "Linux x86_64"
if [ -e "$WORK/fresh/.local/opt/sharelink-app" ]; then flunk "and nothing is installed"; else pass "and nothing is installed"; fi
echo "$(printf '%064d' 0)  other-sharelink-app-linux.tar.gz" > "$WEB/v0.1.2/SHA256SUMS"
refuses "a missing checksum is refused" "no checksum for" fresh "Linux x86_64"
rm "$WEB/v0.1.2/SHA256SUMS"
refuses "a missing list is refused" "no list of checksums" fresh "Linux x86_64"
printf '[\n\n]\n' > "$WEB/releases"
refuses "without a release it says so" "no release yet" fresh "Linux x86_64"
clean

# A download of the script that breaks off must run nothing.
releases v0.1.1
head -c $(($(wc -c < install.sh) - 12)) install.sh > "$WORK/part.sh"
HOME="$WORK/part" SYSTEM="Linux x86_64" PATH="$WORK/bin:$PATH" sh "$WORK/part.sh" > "$WORK/log" 2>&1
if [ -e "$WORK/part" ]; then flunk "half a script does nothing"; else pass "half a script does nothing"; fi
exit $FAILED
