#!/usr/bin/env bash
# Smoke test of an installed strata-engine-bin, without a GPU: smoke-test.sh PKGBUILD PKGVER
set -euo pipefail
pkgbuild=$1 pkgver=$2
lib=/usr/lib/strata-bin
home=$(mktemp -d); trap 'rm -rf "$home"' EXIT
export HOME=$home XDG_DATA_HOME=$home/.local/share
comp=$XDG_DATA_HOME/strata/components
fail() { echo "SMOKE TEST FAILED: $*" >&2; exit 1; }

mapfile -t engines < <(bash -c 'source "$1" >/dev/null; printf "%s\n" "${_engines[@]}"' _ "$pkgbuild")
(( ${#engines[@]} )) || fail "no _engines in $pkgbuild"

echo "== strata --version"
v=$(strata --version) || fail "strata --version exited $?"
echo "$v"
[[ $v == "strata $pkgver "* ]] || fail "expected version $pkgver"

echo "== strata components engines"
out=$(strata components engines) || fail "strata components engines exited $?"
echo "$out"
for e in "${engines[@]}"; do
  IFS=: read -r s ver _ <<< "$e"
  if [[ $s == engine ]]; then rel=engine; else rel=shapes/$s/engine; fi
  d=$rel/$ver-linux-x86_64-cuda-cuda13
  [[ -d $lib/components/$d ]] || fail "$lib/components/$d is missing"
  [[ $(readlink "$comp/$d") == "$lib/components/$d" ]] || fail "the launcher did not link $comp/$d"
  grep -Eq "^  $ver +.*in use" <<< "$out" || fail "engine $s $ver is not listed as in use"
done

echo "== strata doctor"
strata doctor --quiet --json | python3 -I -c 'import json,sys; r=json.load(sys.stdin); print("ok:", r["ok"]); sys.exit(0 if r["ok"] else 1)' \
  || fail "strata doctor is not ok"

echo "== shared libraries of the engines"
n=0 missing=""
while IFS= read -r -d '' f; do
  [[ $(head -c4 "$f") == $'\x7fELF' ]] || continue
  n=$((n+1))
  m=$(ldd "$f" 2>/dev/null | grep 'not found' || true)
  [[ -z $m ]] || missing+="$f:"$'\n'"$m"$'\n'
done < <(find "$lib/components" -type f -print0)
[[ -z $missing ]] || fail "unresolved libraries:"$'\n'"$missing"
echo "$n ELF files, all libraries resolved"

echo "smoke test passed"
