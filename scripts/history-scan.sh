#!/usr/bin/env bash
# Looks through the whole git history, on every branch and tag, for things that must not be public.
# Uses only git and grep. It finds known kinds of secrets, not every possible one.
# Usage, from the project folder: bash scripts/history-scan.sh
# Shows only counts and places, since the output itself could hold a secret. The matching lines are
# in target/logs/history-scan/, which git ignores.
set -euo pipefail
# The history has pictures. Without this and grep's -a, a search ends at the first odd byte.
export LC_ALL=C
OUT=target/logs/history-scan
mkdir -p "$OUT"

# Every line ever added, with its commit and file, and every commit message.
git log --all --format='commit %h' -p --unified=0 --no-color --no-ext-diff --text \
  | awk '/^commit [0-9a-f]+$/ { c = $2; next }
         /^\+\+\+ / { f = substr($0, 7); next }
         /^\+/ { print c ":" f ": " substr($0, 2) }' > "$OUT/added.txt"
git log --all --format='%h:message: %B' > "$OUT/messages.txt"
git log --all --format='%an <%ae> / %cn <%ce>' | sort | uniq -c > "$OUT/people.txt"
git log --all --format= --name-only --diff-filter=A | sort -u > "$OUT/paths.txt"
git tag -l --format='%(refname:short) %(contents)' > "$OUT/tags.txt"

echo "commits: $(git rev-list --all --count), files ever added: $(wc -l < "$OUT/paths.txt"), lines: $(wc -l < "$OUT/added.txt")"

look() { # look <name> <pattern> [grep options]
  local name="$1" pattern="$2"; shift 2
  grep -ahE "$@" -e "$pattern" "$OUT/added.txt" "$OUT/messages.txt" "$OUT/tags.txt" > "$OUT/$name.txt" || true
  echo "$name: $(wc -l < "$OUT/$name.txt") lines"
  cut -d: -f2 "$OUT/$name.txt" | sort | uniq -c | sort -rn > "$OUT/$name-files.txt"
  head -12 "$OUT/$name-files.txt"
}

# Proves that the search works to the last line, whatever is in between.
printf 'test:self-check: ghp_%036d\n' 0 >> "$OUT/added.txt"
look self-check 'ghp_0{36}'
if [ "$(grep -ac 'self-check' "$OUT/self-check.txt")" -lt 1 ]; then echo "FAIL  the search is broken"; exit 1; fi

look private-keys 'BEGIN [A-Z ]*PRIVATE KEY|PuTTY-User-Key-File-[0-9]|AGE-SECRET-KEY-[0-9A-Z]|b3BlbnNzaC1rZXk[A-Za-z0-9+/]'
look tokens 'gh[pousr]_[A-Za-z0-9]{20}|github_pat_[A-Za-z0-9_]{20}|glpat-[A-Za-z0-9_-]{16}|(AKIA|ASIA)[A-Z0-9]{16}|AIza[A-Za-z0-9_-]{30}|xox[abprs]-[A-Za-z0-9-]{10}|sk-[A-Za-z0-9_-]{20}|[sr]k_live_[A-Za-z0-9]{10}|npm_[A-Za-z0-9]{30}|eyJ[A-Za-z0-9_-]{10,}\.eyJ|cio[A-Za-z0-9]{32}'
look url-logins '[a-z]+://[^/ :@"]+:[^/ @"]+@'
look assignments '(password|passwd|secret|token|api_?key|storepass|keypass|credential)[a-z_]*["'"'"']? *[:=] *["'"'"'][^"'"'"' ]{6,}' -i
look long-hex '(^|[^0-9a-f])[0-9a-f]{64}([^0-9a-f]|$)'
look pairing-links 'sharelink://pair/1/[0-9a-f]{16}'
look home-paths '(/home/|/Users/|/srv/|C:\\+Users\\+)[A-Za-z0-9_.-]+'
look addresses '(^|[^0-9.])([0-9]{1,3}\.){3}[0-9]{1,3}([^0-9.]|$)'
look emails '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z]{2,}'

echo "file names that could hold secrets:"
grep -iE '(^|/)\.env|\.(pem|key|jks|keystore|p12|pfx|kdbx|ovpn|mobileprovision)$|id_(rsa|ed25519|ecdsa)|credential|secret|key\.properties|local\.properties|google-services|settings\.local|\.(log|sqlite|db)$' "$OUT/paths.txt" || echo "  none"
echo "authors:"
cat "$OUT/people.txt"
