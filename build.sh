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
#      Also that the icon font is in its font cache, and that neither your home
#      folder's path nor an ID of your PC is in the ISO.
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

# The ISO is built outside your home folder: mkarchiso writes the path of its work
# folder into the ISO (boot/syslinux/hdt/modalias.gz), and with it your user name.
# A new, empty folder each time, so old builds can't leak into new ones.
WORK=$(mktemp -d /var/tmp/felineos-build.XXXXXXXX)
# Only root can get in there. If pacman should ever download as another user
# (DownloadUser in archiso/pacman.conf), that user needs a way in.
user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)

# Drop the multi-GB work folder at the end, also when the build fails. Never while
# something is still mounted in it: that could be this PC's own /dev.
drop_work() {
    local mounts
    if ! mounts=$(findmnt -rno TARGET) || grep -qF "$WORK/" <<<"$mounts"; then
        echo "Didn't delete $WORK: something may still be mounted in it. Restart, then delete it." >&2
        return 0
    fi
    rm -rf --one-file-system -- "$WORK"
}
trap drop_work EXIT

# This ISO mustn't be used: rename it, so nobody writes it to a USB stick or publishes it.
reject_iso() {
    mv "$iso" "out/${iso##*/}.broken"
    iso="out/${iso##*/}"
    rm -rf "$ROOT/build"
    chown -R "$SUDO_UID:$SUDO_GID" out repo
    echo >&2
}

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
mkdir -p out
# It only comes into out/ after all checks: a build that's stopped leaves no unchecked one.
mkarchiso -v -w "$WORK" -o "$WORK/out" "$PROFILE"
iso=$(echo "$WORK"/out/*.iso)

# --- 4. Can every program start? ----------------------------------------------
echo "==> Checking the shared libraries of every program in the ISO"
if ! python3 -I packages/felineos-desktop/files/usr/bin/felineos-check-libs "$WORK/x86_64/airootfs"; then
    reject_iso
    echo "NOT USABLE: programs in this ISO can't start (see above), so it was renamed to" >&2
    echo "  $iso.broken" >&2
    echo "Don't write it to a USB stick. Arch fixes these within hours: build again later." >&2
    exit 1
fi

# --- Are the icons in the font cache? -------------------------------------------
# The live system trusts that cache: with fonts missing in it, the desktop shows boxes
# instead of icons (zz-font-cache.hook). Read what's in it: a font search on this copy
# would scan the fonts again and say all is well.
if ! cached=$(chroot "$WORK/x86_64/airootfs" /bin/sh -c 'fc-cat /var/cache/fontconfig/*.cache-*') \
    || [[ $cached != *JetBrainsMonoNerdFont-Regular.ttf* ]]; then
    reject_iso
    echo "NOT USABLE: the icon font isn't in this ISO's font cache, so the desktop would show" >&2
    echo "boxes instead of icons. The ISO was renamed to $iso.broken" >&2
    exit 1
fi

# --- Nothing personal in it? ---------------------------------------------------
# The path of your home folder or of this repo, and the IDs of this PC, in any file (not
# inside compressed ones): grep's exit code 1 is the only good one (0: found, 2: something
# couldn't be read).
echo "==> Checking that your home folder's path and your PC's IDs aren't in the ISO"
# As a whole name: /home/cat is no match in /home/cats.
# shellcheck disable=SC2001  # sed: every special character gets a backslash
whole() { printf '%s([^[:alnum:]_-]|$)\n' "$(sed 's/[][\.*^$+?(){}|]/\\&/g' <<<"$1")"; }
personal() {
    local f id
    whole "${user_home:?}"
    whole "$ROOT"
    for f in /etc/machine-id /sys/class/dmi/id/{product_uuid,product_serial,board_serial,chassis_serial}; do
        read -r id 2>/dev/null <"$f" || continue
        # Not the placeholders of some PCs ("Default string", 00000000, 123456789).
        [[ ${#id} -ge 7 && $id == *[0-9]* && ! $id =~ ^0?123456789 && -n ${id//[0.-]/} ]] || continue
        whole "$id"
    done
}
patterns=$(personal)
found=0
LC_ALL=C grep -rlaiE -D skip -f <(printf '%s\n' "$patterns") \
    "$WORK/iso" "$WORK/efiboot.img" "$WORK/x86_64/airootfs" || found=$?
# By name too: the UUID in there can be written in another byte order.
for f in "$WORK"/x86_64/airootfs/etc/nvme/host{nqn,id}; do
    if [[ -e $f ]]; then echo "$f"; found=0; fi
done
if (( found != 1 )); then
    reject_iso
    echo "NOT FOR PUBLISHING: the files above have your home folder's path or an ID of your PC in" >&2
    echo "them (or couldn't be checked). The ISO was renamed to $iso.broken" >&2
    exit 1
fi

# Hand the results back to the user who ran sudo.
mv "$iso" out/
iso="out/${iso##*/}"
rm -rf "$ROOT/build"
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
