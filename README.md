# felineOS 😼

An Arch-based Linux distro focused on cats, gaming, built to be lightweight and easy to rice

**Status:** early alpha. Boots, installs (also next to Windows) and runs Steam; tested in VMs and on one laptop. Expect bugs, and back up your data before installing next to another OS.

## Roadmap
1. **Base ISO**: boots, felineOS branding, reproducible build 
2. **Gaming base**: Steam, Proton, gamescope, MangoHud, GameMode, AMD/Intel drivers
3. **Desktop**: Hyprland (Wayland) with a default felineOS rice and cat-themed color themes (Tabby, Tuxedo, Forest)
4. **Installer**: `felineos-install` on the live ISO ("Install felineOS" in the app menu), whole disk or next to Windows
5. **Later**: Steam console mode, NVIDIA support, disk encryption

## Download
Get the newest ISO from [Releases](https://github.com/johnyyy4/OS/releases) (the `iso-...` pre-releases; `repo-x86_64` is the package repo, not a download). Each release has:
- `felineos-YYYY.MM.DD-x86_64.iso`: the live USB image (about 2 GB)
- `....iso.sha256`: checksum, to check the download isn't broken
- `....iso.sig`: GPG signature, to check the ISO really comes from us

**Check it** (optional, Linux):
```sh
sha256sum -c felineos-*.iso.sha256
curl -sO https://raw.githubusercontent.com/johnyyy4/OS/main/keyring/pokoplokop2008.asc
gpg --import pokoplokop2008.asc
gpg --verify felineos-*.iso.sig felineos-*.iso   # "Good signature", key F9F3 FA24 FB6A F301 53C4  A129 4F65 0D87 9952 E8B5
```
On Windows: `certutil -hashfile felineos-....iso SHA256` and compare with the `.sha256` file.

**Write it to a USB stick** (at least 4 GB; everything on it is erased):
- [Ventoy](https://www.ventoy.net): copy the ISO onto the stick, works next to other ISOs
- Windows: [Rufus](https://rufus.ie) (pick "DD image mode" if it asks) or [balenaEtcher](https://etcher.balena.io)
- Linux: `sudo dd if=felineos-....iso of=/dev/sdX bs=4M status=progress oflag=sync` (`/dev/sdX` = the stick, check with `lsblk`; the wrong letter erases that disk)

**Boot it:** turn off **Secure Boot** in the firmware settings, then pick the USB stick in the boot menu (often F12, F11, F8 or Esc at power-on). The live system logs in by itself (user `feline`, password `feline`). Connect to the internet with the network icon in the bar, try things, then **Install felineOS** from the app menu (Super+Space).

**On the live USB:** Steam isn't included, to keep the download small; the installer puts it on your installed system. Docs and man pages are left out of the live USB too.

**Not supported yet:** NVIDIA GPUs (no driver set up), disk encryption, Secure Boot. Needs a 64-bit PC (x86_64) with UEFI or BIOS.

## Building
Requires an Arch Linux host.

```sh
sudo pacman -S archiso base-devel
sudo ./build.sh
```

`build.sh` first builds our own packages (`packages/*`) into a local repo in `repo/`, then builds the ISO with them. The ISO ends up in `out/`.

Last, it checks that every program in the ISO can start (`felineos-check-libs`). Arch sometimes publishes a new library a little before the programs rebuilt for it; an ISO built in that window has programs that can't start (on 2026-12-07 that was fuzzel, so every felineOS menu was dead). Such an ISO is renamed to `*.iso.broken`: wait a few hours and build again.

## Installing
Boot the live USB, connect to the internet (network icon in the bar), then open **Install felineOS** from the app menu (Super+Space). The installer asks how to install, then for a disk, keyboard layout, timezone, computer name and user:

- **Erase a whole disk**: felineOS gets the whole disk.
- **Next to Windows (dual boot)**, UEFI + GPT only: felineOS goes into the disk's largest free space and shares the existing EFI partition (never formatted); Windows appears in the felineOS boot menu. First shrink Windows in Disk Management (at least 32 GB, leave it "Unallocated"), turn off Fast Startup, and suspend BitLocker if it's on.

It picks the fastest mirrors for your country, then installs:

- btrfs (zstd compression) with subvolumes `@`, `@home`, `@log`, `@pkg`, `@snapshots`
- snapper snapshots before and after every pacman update (snap-pac), bootable from the GRUB menu ("felineOS snapshots")
- linux-zen, with linux-lts as a fallback under "Advanced options"
- GRUB for UEFI and BIOS, zram swap (tuned like Fedora/CachyOS: swappiness 180), greetd + tuigreet login, NetworkManager
- pacman with 10 parallel downloads and colors; makepkg builds on all CPU cores
- ufw firewall: incoming connections blocked, except Steam Remote Play and Steam LAN transfers from your local network (`sudo ufw status`; open more with `sudo ufw allow PORT`)
- weekly package cache cleanup (keeps the 2 newest versions), power modes (power-profiles-daemon)

Not supported yet: disk encryption, Secure Boot (turn it off in the firmware settings), NVIDIA drivers.

## felineOS packages
Everything felineOS-specific is shipped as normal pacman packages, so installed systems get fixes through `pacman -Syu`:
- `felineos-desktop`: Hyprland and desktop apps, the felineOS tools (`felineos-settings`, `-wifi`, `-power`, `-powermode`, `-lock`, `-theme`, `-wallpaper`, `-update`, `-menu`, `-check-libs`), color themes, lock screen and idle settings, defaults in `/usr/share/felineos/config` and `/etc/xdg/kitty`, wallpapers. We never overwrite files owned by other packages.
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

**Keys:** a new or lost key means changing `keyring/*.asc` and the fingerprint lists in `packages/felineos-keyring/PKGBUILD`, then bumping its `pkgrel` and publishing. A lost key goes into `_revoked`, not just deleted.

### Themes
**Settings → Colors** (or `felineos-theme set tuxedo`) switches the colors of Hyprland, Waybar, fuzzel, mako, kitty, the lock screen and the GTK accent, live.
- A theme is a palette: `/usr/share/felineos/themes/*.palette` (a few named hex colors). To make your own, copy one, change the colors, and run `felineos-theme set /path/to/mine.palette`.
- `felineos-theme` fills the palette into the templates in `/usr/share/felineos/theme-templates`. The default (Tabby) is generated into `/usr/share/felineos/config` when the package is built; your chosen theme goes to `~/.config/felineos/theme` and wins over it. `felineos-theme reset` goes back to Tabby.
- **Colors from the wallpaper or one color:** Settings → Colors → *From the wallpaper* (or `felineos-theme from-wallpaper`) makes a theme from your wallpaper with matugen, and it follows when you change the wallpaper. *Pick a color…* builds a theme around one color: color wheel, eyedropper, or a hex code (`felineos-theme from-color ff8c42`). `felineos-theme from-image FILE` works with any picture.
- In kitty only the background, text, cursor and selection follow the theme; the 16 terminal colors stay the same so `ls`, git and vim stay readable.

### Ricing
- **Hyprland:** `~/.config/hypr/hyprland.lua` loads the felineOS defaults with `dofile(...)`. Add your changes below that line and they override the defaults, while you still get theme updates.
- **Waybar, fuzzel, mako, hyprlock:** copy the generated file from `/usr/share/felineos/config/<app>/` to `~/.config/<app>/` and edit your copy. Yours wins over every theme.
- **Idle times** (dim 5 min, lock 10, screen off 11, suspend 30 only on battery: plugged in or a desktop PC it stays on, so downloads keep going): copy `/usr/share/felineos/config/hypr/hypridle.conf` to `~/.config/hypr/`.
- **kitty:** copy `/etc/xdg/kitty/kitty.conf` to `~/.config/kitty/kitty.conf`.

## Testing in a VM
Boot the ISO in QEMU/virt-manager with **UEFI, Secure Boot off**. archiso images aren't signed for Secure Boot.
Hyprland needs 3D acceleration: use a **Virtio** video device with **3D acceleration** on, and Spice display with **OpenGL** on.
To test dual boot, install Windows 11 in a UEFI VM first (no TPM needed if you bypass its checks), shrink C:, then install felineOS "next to Windows".

The live system logs in as user `feline` (password `feline`, shown on the lock screen; sudo needs no password) and starts Hyprland. It has a password because hyprlock hangs on accounts without one.
In the background it guesses the timezone from your public IP (ipapi.co, fallback ip-api.com), retrying for 5 minutes so you have time to join Wi-Fi; offline it stays on UTC.

## Display
Resolution is automatic: Hyprland uses each monitor's native resolution (1080p, 1440p, 4K...).
**TODO:** some high-refresh monitors report 60 Hz as their preferred mode; we still need an automatic "highest refresh rate at native resolution" step.
To change resolution, refresh rate, scale or layout by hand: Settings → Displays (nwg-displays). It saves to `~/.config/hypr/monitors.lua`, which the felineOS defaults load automatically.

## Settings
There is no desktop right-click menu (Hyprland has no desktop to click). Settings live in one menu, opened with **Super + I**, the gear in the top bar, a right-click on the cat button, or "Settings" in the app launcher:

| Entry | Opens |
|---|---|
| Wi-Fi | felineOS Wi-Fi menu (also: click the network icon in the bar) |
| Bluetooth | Blueman |
| Displays | nwg-displays |
| Sound | pavucontrol |
| Wallpaper | felineOS wallpaper, `~/Pictures/Wallpapers`, `~/Pictures` or any file (`felineos-wallpaper`); offers to match the colors |
| Colors | felineOS color theme (Tabby, Tuxedo, Forest), from the wallpaper, or around a picked color |
| Appearance | nwg-look (GTK theme, icons, cursor, fonts) |
| Network connections | nm-connection-editor (VPN, static IP, enterprise Wi-Fi) |
| Power mode | power saver / balanced / performance |
| Power | lock / log out / suspend / reboot / shut down |

**Updates:** the pacman icon in the bar shows how many updates are waiting (checked hourly, right-click to check now). Click it to update everything (Arch and felineOS packages) in a terminal: type your password when asked. From a terminal: `sudo pacman -Syu`. Afterwards it checks that every program can still start (`felineos-check-libs`) and tells you if Arch is halfway through an update (then update again a few hours later).

**Menus:** every felineOS menu (apps, Settings, Power, Wi-Fi...) is fuzzel, started through `felineos-menu`. If fuzzel can't start, you get a notification saying so instead of nothing happening.

**Games:** fullscreen games get direct scanout (lower input lag) and VRR/FreeSync. If a fullscreen game flickers, add `hl.config({ render = { direct_scanout = 0 } })` to your `~/.config/hypr/hyprland.lua`.

Networking is NetworkManager; Wi-Fi from a terminal: `nmtui`. GTK apps default to a dark theme (adw-gtk3-dark) with the theme's accent color.

## Default keybinds
| Keys | Action |
|---|---|
| Super + Enter | Terminal (kitty) |
| Super + Space or Super + A | App launcher (fuzzel) |
| Super + Q | Close window |
| Super + E | File manager (Thunar) |
| Super + G | Steam |
| Super + B | Browser (Firefox) |
| Super + I | Settings |
| Super + V | Toggle floating |
| Super + 1–0 | Switch workspace |
| Super + Shift + 1–0 | Move window to workspace |
| Print | Screenshot a region to clipboard |
| Super + L | Lock screen (if it ever hangs: Ctrl+Alt+F2, log in, run `felineos-lock --restart`, then Ctrl+Alt+F1) |
| Super + Shift + E | Power menu (lock, log out, suspend, reboot, shut down) |

## Layout
- `archiso/`: the archiso profile, based on the official `releng` profile
  - `profiledef.sh`: ISO name, label, boot modes
  - `packages.x86_64`: packages included in the live system
  - `airootfs/`: files copied into the live system
- `packages/`: felineOS's own packages (PKGBUILD + `files/` laid out like the target system)
  - `efiboot/`, `grub/`, `syslinux/`: boot menus
- `assets/wallpapers/`: wallpaper sources (SVG). Re-render with `rsvg-convert -w 3840 -h 2160 black-cat.svg -o black-cat.png`
- `build.sh`: builds the ISO
- `scripts/publish-repo.sh`: publishes the signed `[felineos]` package repo
- `keyring/`: the team's public package signing keys

## Team
- johnyyy4
- pokoplokop2008

## License
felineOS is free software, licensed under the [GNU General Public License v3.0 or later](LICENSE) (GPL-3.0-or-later).
The `archiso/` profile is based on Arch Linux's official `releng` profile from [archiso](https://gitlab.archlinux.org/archlinux/archiso), which is also GPL-3.0-or-later.
Packages installed into the ISO or by the installer (Hyprland, Steam, Mesa, ...) keep their own licenses.
