# strata-engine-bin auto-update

A GitHub Actions job that keeps the AUR package [strata-engine-bin](https://aur.archlinux.org/packages/strata-engine-bin)
in step with the releases of [Strata](https://github.com/Niko1221/Strata).

Every 4 hours (and on demand), in an `archlinux:base-devel` container, [nvchecker](https://github.com/lilydjwen/nvchecker)
([`nvchecker.toml`](nvchecker.toml)) compares the latest Strata release with [`oldver.json`](oldver.json), the
release the package was last updated to. Only when there is a new one, [`ci/update.sh`](ci/update.sh):

1. clones the AUR repo;
2. downloads the Terminal (strata-control) the package ships now and checks it against the sha256 pinned in `.SRCINFO`;
3. runs the package's own `update-from-feed.py` against the latest release, with the Terminal from step 2 checking the
   update feed's Ed25519 signature. A release signed by a key the previous release didn't trust fails the job;
4. if anything changed, **test build**: `makepkg -f` downloads all ~2.3 GB of sources, checks the new sha256sums and
   builds the package; `package()` itself checks every engine folder file by file against its `engine-component.json`
   and the shape engines' signatures;
5. **install and smoke test** ([`ci/smoke-test.sh`](ci/smoke-test.sh), no GPU needed): `pacman -U` (pulls in
   nvidia-utils), then `strata --version` must name the new release, the launcher must link every engine of
   `_engines` into a fresh user folder and `strata components engines --backend cuda` must list each one as fitting and
   in use (the runner has no GPU: without `--backend` Strata picks no engine),
   `strata doctor` must be ok, and `ldd` must resolve every library of every engine binary;
6. only if all of that passed: commits `PKGBUILD` + `.SRCINFO` ("Bump to X", or "Update engines (X-N)" when only the engines changed) and pushes
   to the AUR over SSH, checking the host key in [`ci/aur_known_hosts`](ci/aur_known_hosts);
7. records the release with `nvtake` and commits `oldver.json` here ("strata-engine-bin: auto updated to X").

A failed step records nothing, so the next run tries the same release again. When `update.sh` finds the AUR already
at the release (you pushed it by hand), it pushes nothing and the release is still recorded.

## Setup

- **AUR**: add the public key of a dedicated key pair to *My Account → SSH Public Key* on aur.archlinux.org
  (one key per line, so the new key can go next to your own).
- **Repository secret** `AUR_SSH_PRIVATE_KEY`: the private key.
- **Repository variables** `AUR_GIT_NAME`, `AUR_GIT_EMAIL`: the commit identity.

## Manual runs

*Actions → Update strata-engine-bin → Run workflow*: optional release tag (packaged even if nvchecker sees nothing new), dry run (no push), force build (build and
test the current version even if it is up to date; never pushes then), skip build (only check the sources' hashes).

Locally, as a normal user on Arch: `DRY_RUN=1 ci/update.sh` (`AUR_REF=<commit>` resets the AUR clone first, for
testing; `TAG=v0.2.28` picks a release). Outside GitHub Actions it builds but does not install the package unless
`INSTALL_TEST=1` (that runs `sudo pacman -U`: use a container).

GitHub turns scheduled workflows off after 60 days without activity in the repository. The `oldver.json` commits keep it
active while Strata keeps releasing; after a long quiet spell, re-enable the workflow on the Actions tab.
