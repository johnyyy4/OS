#!/usr/bin/env bash
# Build the felineOS live ISO with archiso.
# Usage: sudo ./build.sh        (output goes to ./out/)
#
# Steps:
#   1. Build our packages (packages/*) as your normal user into a local repo (./repo)
#   2. Make a copy of the archiso profile that points at that repo
#   3. Run mkarchiso
#   4. Check that every program in the ISO can start (felineos-check-libs): Arch
#      is a rolling release, and an ISO built while a library update is only half
#      published ships broken programs (2026-12-07: fuzzel, i.e. every menu).
#      Also that the icon font is in its font cache.
#   5. Check that the ISO fits on GitHub (at most 2 GiB per file)
set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")"
ROOT=$(pwd)

if [[ $EUID -ne 0 ]]; then
    echo "mkarchiso needs root. Run: sudo ./build.sh" >&2
    exit 1
fi
if [[ -z ${SUDO_USER:-} || $SUDO_USER == root ]]; then
    echo "Run this with sudo from your normal user (makepkg refuses to run as root)." >&2
    exit 1
fi
for cmd in mkarchiso makepkg repo-add python3; do
    command -v "$cmd" >/dev/null || { echo "Missing $cmd. Install: sudo pacman -S archiso base-devel python" >&2; exit 1; }
done

as_user() { sudo -u "$SUDO_USER" -- "$@"; }

# --- 1. Build felineOS packages into a local repo -----------------------------
REPO="$ROOT/repo/x86_64"
rm -rf "$ROOT/repo" "$ROOT/build"
as_user mkdir -p "$REPO" "$ROOT/build/makepkg"

for pkgdir in packages/*/; do
    echo "==> Building package: $pkgdir"
    (cd "$pkgdir" && as_user env PKGDEST="$REPO" BUILDDIR="$ROOT/build/makepkg" SRCDEST="$ROOT/build/makepkg" \
        makepkg --nodeps --force --clean --noconfirm)
done
as_user repo-add -q "$REPO/felineos.db.tar.gz" "$REPO"/*.pkg.tar.zst

# --- 2. Profile copy pointing at the local repo -------------------------------
PROFILE="$ROOT/build/profile"
cp -a archiso "$PROFILE"
sed -i "s|@FELINEOS_REPO@|$REPO|" "$PROFILE/pacman.conf"

# --- 3. Build the ISO ----------------------------------------------------------
# Start from a clean work dir so old builds can't leak into new ones.
rm -rf work
mkdir -p out
mkarchiso -v -w work -o out "$PROFILE"
iso=$(ls -t out/*.iso | head -n 1)   # the one just built

# --- 4. Can every program start? ----------------------------------------------
echo "==> Checking the shared libraries of every program in the ISO"
if ! python3 -I packages/felineos-desktop/files/usr/bin/felineos-check-libs work/x86_64/airootfs; then
    mv "$iso" "$iso.broken"
    rm -rf work "$ROOT/build"
    chown -R "$SUDO_UID:$SUDO_GID" out repo
    echo >&2
    echo "NOT USABLE: programs in this ISO can't start (see above), so it was renamed to" >&2
    echo "  $iso.broken" >&2
    echo "Don't write it to a USB stick. Arch fixes these within hours: build again later." >&2
    exit 1
fi

# --- Are the icons in the font cache? -------------------------------------------
# The live system trusts that cache: with fonts missing in it, the desktop shows boxes
# instead of icons (zz-font-cache.hook). Read what's in it: a font search on this copy
# would scan the fonts again and say all is well.
if ! cached=$(chroot work/x86_64/airootfs /bin/sh -c 'fc-cat /var/cache/fontconfig/*.cache-*') \
    || [[ $cached != *JetBrainsMonoNerdFont-Regular.ttf* ]]; then
    mv "$iso" "$iso.broken"
    rm -rf work "$ROOT/build"
    chown -R "$SUDO_UID:$SUDO_GID" out repo
    echo >&2
    echo "NOT USABLE: the icon font isn't in this ISO's font cache, so the desktop would show" >&2
    echo "boxes instead of icons. The ISO was renamed to $iso.broken" >&2
    exit 1
fi

# Drop the multi-GB work dir and hand the results back to the user who ran sudo.
rm -rf work "$ROOT/build"
chown -R "$SUDO_UID:$SUDO_GID" out repo

# --- 5. Small enough for GitHub? -----------------------------------------------
LIMIT=2147483648   # GitHub Releases: at most 2 GiB per file
size=$(stat -c %s "$iso")
echo
if (( size >= LIMIT )); then
    echo "TOO BIG FOR GITHUB: $iso is $(numfmt --to=iec-i --suffix=B "$size"), the limit is 2 GiB." >&2
    echo "It works on a USB stick, but it can't be published. Make it smaller first (DEVELOPING.md)." >&2
    exit 1
fi
echo "Done. ISO ($(numfmt --to=iec-i --suffix=B $(( LIMIT - size ))) under GitHub's 2 GiB limit):"
ls -lh "$iso"
