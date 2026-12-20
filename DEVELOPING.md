# Developing felineOS

How the ISO and the felineOS packages are built, tested and published. To use felineOS, see the [README](README.md).

## Building the ISO
Requires an Arch Linux host.

```sh
sudo pacman -S archiso base-devel
sudo ./build.sh
```

`build.sh` first builds our own packages (`packages/*`) into a local repo in `repo/`, then builds the ISO with them. The ISO ends up in `out/`.

Last, it checks that every program in the ISO can start (`felineos-check-libs`). Arch sometimes publishes a new library a little before the programs rebuilt for it; an ISO built in that window has programs that can't start (on 2026-12-07 that was fuzzel, so every felineOS menu was dead). Such an ISO is renamed to `*.iso.broken`: wait a few hours and build again.

## Testing in a VM
Boot the ISO in QEMU/virt-manager with **UEFI, Secure Boot off**. archiso images aren't signed for Secure Boot.
Hyprland needs 3D acceleration: use a **Virtio** video device with **3D acceleration** on, and Spice display with **OpenGL** on.
To test dual boot, install Windows 11 in a UEFI VM first (no TPM needed if you bypass its checks), shrink C:, then install felineOS "next to Windows".

The live system logs in as user `feline` (password `feline`, shown on the lock screen; sudo needs no password) and starts Hyprland. It has a password because hyprlock hangs on accounts without one.
In the background it guesses the timezone from your public IP (ipapi.co, fallback ip-api.com), retrying for 5 minutes so you have time to join Wi-Fi; offline it stays on UTC.

### Testing the installer without a new ISO
The graphical installer (`archiso/airootfs/usr/local/share/felineos-installer/shell.qml`) only asks questions; `felineos-install` does the work, and it can be driven without the window. Give the VM a second, empty disk, copy the new `felineos-install` into the running live system, and:

```sh
sudo felineos-install probe | jq .          # what the installer sees: disks, boot mode, guesses
id=$(sudo felineos-install probe | jq -r '.disks[] | select(.name == "/dev/vdb") | .id')
printf '%s\n' MODE=erase DISK=/dev/vdb "DISK_ID=$id" KB=pl TZ=Europe/Warsaw HOSTNAME=test \
    USERNAME=tester PASSWORD=test123 END | sudo felineos-install run
```

`DISK_ID` must be the `id` the probe gave for that disk: if the disk was swapped since the probe, `run` stops before touching anything.

Other answers: `MODE=alongside`, `SIZE_GIB=40` (alongside only), `KB_VARIANT`, `KB2` (second layout), `FULLNAME`, `EXTRA_PKGS="obs-studio htop"`, `NO_GAMING=yes`. It prints `@@PROGRESS`, `@@ERROR` or `@@DONE` lines and logs to `/tmp/felineos-install.log`. Installed systems get `felineos-desktop` from the online repo, so publish desktop changes before testing them this way.

## Releasing an ISO
ISOs are GitHub pre-releases named `iso-YYYY.MM.DD`, with a checksum and a GPG signature (see Download in the README).

1. `sudo ./build.sh`, then boot the new ISO in a VM and check: the desktop starts by itself, Super+Space, Super+I, Super+L (unlock with `feline`), Super+G (Steam notice). `build.sh`'s own check doesn't catch everything (a missing live user once broke the whole desktop).
2. GitHub allows at most **2 GiB per file**: the ISO must stay under 2147483648 bytes. `build.sh` checks it. That's why the squashfs uses zstd level 22, the live ISO leaves out files it never uses (docs, man pages, translations, C headers, unused JetBrains Mono styles: `NoExtract` in `archiso/pacman.conf`, build only; installed systems get everything), and Steam (`felineos-gaming`) isn't on it (the installer installs it).
3. Checksum, signature (your felineOS key; gpg asks for your passphrase) and the release:
```sh
cd out
sha256sum felineos-YYYY.MM.DD-x86_64.iso > felineos-YYYY.MM.DD-x86_64.iso.sha256
gpg --local-user YOUR_KEY_FINGERPRINT --detach-sign felineos-YYYY.MM.DD-x86_64.iso
gh release create iso-YYYY.MM.DD -R johnyyy4/OS --prerelease --title "felineOS YYYY.MM.DD (early alpha)" \
    --notes "..." felineos-YYYY.MM.DD-x86_64.iso felineos-YYYY.MM.DD-x86_64.iso.sha256 felineos-YYYY.MM.DD-x86_64.iso.sig
```

## felineOS packages
Everything felineOS-specific is shipped as normal pacman packages, so installed systems get fixes through `pacman -Syu`:
- `felineos-desktop`: Hyprland and desktop apps, the felineOS tools (`felineos-settings`, `-wifi`, `-keyboard`, `-power`, `-powermode`, `-panel`, `-island`, `-lock`, `-theme`, `-wallpaper`, `-update`, `-rollback`, `-welcome`, `-menu`, `-check-libs`), color themes, lock screen and idle settings, defaults in `/usr/share/felineos/config` and `/etc/xdg/kitty`, wallpapers. We never overwrite files owned by other packages.
- `felineos-gaming`: Steam, gamescope, MangoHud, GameMode, Mesa and Vulkan drivers for AMD and Intel.
- `felineos-keyring`: the team's public signing keys (from `keyring/`), so pacman can verify the `[felineos]` repo. Also ships `/etc/pacman.d/felineos-mirrorlist`.

### Package repo
Installed systems get our packages from a signed pacman repo on GitHub Releases (tag `repo-x86_64`), with this in `/etc/pacman.conf`:
```ini
[felineos]
SigLevel = Required
Include = /etc/pacman.d/felineos-mirrorlist
```
pacman only accepts packages and databases signed by a key in `felineos-keyring`.

**Publishing:** bump `pkgrel` (or `pkgver`) of every package you changed, commit, push, then run:
```bash
./scripts/publish-repo.sh            # add --dry-run to build and sign without uploading
```
It builds only packages that are newer than the published ones, signs them with your key (gpg asks for your passphrase), and uploads them. It refuses to publish uncommitted work, or a changed package whose version wasn't bumped.
It builds from a copy of the committed source, and keeps your PC out of the packages: makepkg's `.BUILDINFO` would otherwise list every package installed on your PC and your home folder (the script refuses to publish if it does).

**Keys:** a new or lost key means changing `keyring/*.asc` and the fingerprint lists in `packages/felineos-keyring/PKGBUILD`, then bumping its `pkgrel` and publishing. A lost key goes into `_revoked`, not just deleted.

### Theme files
- `felineos-theme` fills the palette into the templates in `/usr/share/felineos/theme-templates`. The default (Forest) is generated into `/usr/share/felineos/config` when the package is built; your chosen theme goes to `~/.config/felineos/theme` and wins over it. `felineos-theme reset` goes back to Forest.

### Quickshell windows
The island, the panel and the welcome window are QML files run by Quickshell (`/usr/share/felineos/{island,panel,welcome}/shell.qml`); a running one's log: `qs log -p <that file>`. Their launchers turn Quickshell's crash window off (`QS_DISABLE_CRASH_HANDLER=1`): it asks users to report crashes to Quickshell, and it restarts the window under another process name, so our scripts couldn't find it any more. Crashes are in `coredumpctl`; `felineos-island` restarts the island itself, and the panel starts again at the next click.

## Layout
- `archiso/`: the archiso profile, based on the official `releng` profile
  - `profiledef.sh`: ISO name, label, boot modes
  - `packages.x86_64`: packages included in the live system
  - `airootfs/`: files copied into the live system
  - `efiboot/`, `syslinux/`: boot menus (UEFI, BIOS); `grub/loopback.cfg`: menu for booting the ISO file from GRUB (e.g. Ventoy)
- `packages/`: felineOS's own packages (PKGBUILD + `files/` laid out like the target system)
- `assets/wallpapers/`: wallpaper sources (SVG). Re-render with `rsvg-convert -w 3840 -h 2160 black-cat.svg -o black-cat.png`
- `build.sh`: builds the ISO
- `scripts/publish-repo.sh`: publishes the signed `[felineos]` package repo
- `keyring/`: the team's public package signing keys
