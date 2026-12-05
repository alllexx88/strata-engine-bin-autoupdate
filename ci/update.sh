#!/usr/bin/env bash
# Bump the AUR package strata-engine-bin to the latest Strata release and push it to the AUR.
# Runs as an unprivileged user (makepkg refuses root) on Arch Linux with git, openssh, python and base-devel.
#
# Environment:
#   AUR_PKG              package name (default strata-engine-bin)
#   TAG                  release tag to package, e.g. v0.2.29 (default: the latest release)
#   DRY_RUN=1            do everything but commit and push
#   FORCE_BUILD=1        build (and test) even when the package is up to date; nothing is pushed then
#   SKIP_BUILD=1         only download the sources and check the new sha256sums (makepkg --verifysource)
#   INSTALL_TEST=1       install the built package with sudo pacman -U and smoke-test it (default: 1 on GitHub
#                        Actions, 0 elsewhere so a local run does not change your system)
#   AUR_REF              reset the AUR clone to this commit first (for testing)
#   AUR_SSH_PRIVATE_KEY  SSH key allowed to push to the package (needed unless DRY_RUN=1)
#   GIT_AUTHOR_NAME / GIT_AUTHOR_EMAIL  commit identity
#
# Trust: update-from-feed.py checks the new release's signed update feed with the keys of the Terminal the package
# currently ships. That Terminal is downloaded from the URL in the AUR .SRCINFO and checked against its pinned sha256,
# so a new release is accepted only if it is signed by a key the previous release already trusted.
set -euo pipefail

pkg=${AUR_PKG:-strata-engine-bin}
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
output=${GITHUB_OUTPUT:-/dev/null}

git clone -q "https://aur.archlinux.org/$pkg.git" "$work/aur"
cd "$work/aur"
if [[ -n ${AUR_REF:-} ]]; then git reset -q --hard "$AUR_REF"; fi
old=$(awk -F' = ' '$1=="\tpkgver"{v=$2} $1=="\tpkgrel"{r=$2} END{print v"-"r}' .SRCINFO)
echo "AUR has $pkg $old"

# the Terminal the package ships now: its keys verify the new feed
src=$(awk -F' = ' '$1=="\tsource"{print $2; exit}' .SRCINFO); src=${src#*::}
sum=$(awk -F' = ' '$1=="\tsha256sums"{print $2; exit}' .SRCINFO)
[[ $src == https://github.com/*/strata-control-*-linux-x86_64.tar.gz && $sum =~ ^[0-9a-f]{64}$ ]] \
  || { echo "unexpected first source/sha256 in .SRCINFO: $src $sum" >&2; exit 1; }
curl -fsSL --retry 3 -o "$work/terminal.tar.gz" "$src"
echo "$sum  $work/terminal.tar.gz" | sha256sum -c --quiet
mkdir "$work/terminal"
tar xzf "$work/terminal.tar.gz" -C "$work/terminal"
rm "$work/terminal.tar.gz"

python3 -I ./update-from-feed.py --terminal "$work/terminal" ${TAG:+--tag "$TAG"}
rm -rf "$work/terminal"

changed=1
if git diff --quiet -- PKGBUILD .SRCINFO; then
  changed=0
  echo "up to date"
  echo "updated=false" >> "$output"
  echo "**$pkg** is up to date ($old)." >> "$summary"
  [[ ${FORCE_BUILD:-0} == 1 ]] || exit 0
  echo "FORCE_BUILD=1: building $old anyway"
fi
new=$(awk -F' = ' '$1=="\tpkgver"{v=$2} $1=="\tpkgrel"{r=$2} END{print v"-"r}' .SRCINFO)
git --no-pager diff --stat

if [[ ${SKIP_BUILD:-0} == 1 ]]; then
  # downloads every source and checks it against the new sha256sums
  makepkg --verifysource --noconfirm
else
  # Test build. package() itself checks every engine folder against its engine-component.json (and the shape
  # engines' signatures). Fast zstd: the package is only installed here, never published.
  { cat /etc/makepkg.conf; echo "PKGEXT='.pkg.tar.zst'"; echo 'COMPRESSZST=(zstd -1 -T0 -c -z -q -)'; } > "$work/makepkg.conf"
  # --nodeps: nvidia-utils is a runtime dependency only; pacman -U pulls it in below
  makepkg -f --nodeps --noconfirm --config "$work/makepkg.conf"
  pkgfile=$(ls "$work/aur/$pkg-${new}-x86_64.pkg.tar.zst")
  rm -rf src pkg; rm -f -- *.tar.gz LICENSE-*   # free the disk before installing
  echo "built $(du -h "$pkgfile" | cut -f1) $pkgfile"

  if [[ ${INSTALL_TEST:-$([[ ${GITHUB_ACTIONS:-} == true ]] && echo 1 || echo 0)} == 1 ]]; then
    sudo pacman -U --noconfirm "$pkgfile"
    rm -f "$pkgfile"
    "$here/smoke-test.sh" "$work/aur/PKGBUILD" "${new%-*}"
  else
    echo "INSTALL_TEST=0: not installing the package"
  fi
fi

[[ $changed == 1 ]] && {
  echo "**$pkg** $old → $new"
  echo
  echo '```diff'
  git --no-pager diff -- PKGBUILD
  echo '```'
} >> "$summary"
if [[ $changed == 1 ]]; then echo "updated=true" >> "$output"; echo "version=$new" >> "$output"; fi

if [[ $changed == 0 ]]; then
  echo "nothing to push"
  exit 0
fi
if [[ ${DRY_RUN:-0} == 1 ]]; then
  echo "dry run: not committing or pushing $new"
  exit 0
fi

[[ -n ${AUR_SSH_PRIVATE_KEY:-} ]] || { echo "AUR_SSH_PRIVATE_KEY is not set" >&2; exit 1; }
install -d -m 700 "$work/ssh"
printf '%s\n' "$AUR_SSH_PRIVATE_KEY" > "$work/ssh/key"
chmod 600 "$work/ssh/key"
export GIT_SSH_COMMAND="ssh -i $work/ssh/key -o IdentitiesOnly=yes -o UserKnownHostsFile=$here/aur_known_hosts -o StrictHostKeyChecking=yes"

if [[ ${old%-*} == "${new%-*}" ]]; then msg="Update engines ($new)"; else msg="Bump to ${new%-*}"; fi
git add PKGBUILD .SRCINFO
git -c user.name="${GIT_AUTHOR_NAME:?}" -c user.email="${GIT_AUTHOR_EMAIL:?}" commit -q -m "$msg"
git push -q "ssh://aur@aur.archlinux.org/$pkg.git" HEAD:master
echo "pushed $pkg $new"
