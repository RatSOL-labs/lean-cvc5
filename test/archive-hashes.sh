#!/usr/bin/env bash
# Checks that the build refuses each archive it downloads if one byte is added to it, and that it does
# not go on using an archive it downloaded when the hash in lakefile.lean was another one.
# It builds a copy of the repository in a temporary directory, with a `curl` that changes the file.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir "$tmp/bin" "$tmp/repo"
git -C "$root" ls-files -z --cached --others --exclude-standard |
  (cd "$root" && xargs -0 tar -cf -) | tar -xf - -C "$tmp/repo"

cat > "$tmp/bin/curl" <<EOF
#!/usr/bin/env bash
set -e
"$(command -v curl)" "\$@"
while [ \$# -gt 0 ]; do
  if [ "\$1" = -o ]; then printf x >> "\$2"; fi
  shift
done
EOF
chmod +x "$tmp/bin/curl"

# rejects TARGET PATH: building TARGET with that PATH must fail because of its archive
rejects() {
  if out=$(cd "$tmp/repo" && PATH="$2" lake build "$1" 2>&1); then
    echo "FAIL: $1 was built from another archive"; exit 1
  fi
  if ! grep -q "is not the one this version of lean-cvc5 was made with" <<< "$out"; then
    echo "FAIL: $1 failed for another reason:"; echo "$out"; exit 1
  fi
}

# refused TARGET FILE: TARGET must refuse a changed archive and leave no FILE, and after a build with the
# right one, it must not count as up to date if the hash changes
refused() {
  rejects "$1" "$tmp/bin:$PATH"
  if compgen -G "$tmp/repo/$2" > /dev/null; then
    echo "FAIL: $1 left $2"; exit 1
  fi
  echo "ok: $1 refuses a changed archive"
  (cd "$tmp/repo" && lake build "$1" > /dev/null)
  sed -i.bak -E 's/"[0-9a-f]{64}"/"'"$(printf '0%.0s' {1..64})"'"/' "$tmp/repo/lakefile.lean"
  rejects "$1" "$PATH"
  mv "$tmp/repo/lakefile.lean.bak" "$tmp/repo/lakefile.lean"
  echo "ok: $1 is built again when the hash changes"
}

refused cvc5Enums 'cvc5-*'
if [ "$(uname)" = Linux ]; then refused ffi.o '.lake/build/ffi/ffi.o'; fi
