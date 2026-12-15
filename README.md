# felineOS 😼

An Arch-based Linux distro focused on cats, gaming, built to be lightweight and easy to rice

**Status:** early alpha. Boots, installs (also next to Windows) and runs Steam; tested in VMs and on one laptop. Expect bugs, and back up your data before installing next to another OS.

## Roadmap
1. **Base ISO**: boots, felineOS branding, reproducible build 
2. **Gaming base**: Steam, Proton, gamescope, MangoHud, GameMode, AMD/Intel drivers
3. **Desktop**: Hyprland (Wayland) with a default felineOS rice and cat-themed color themes (Forest (default), Tabby, Tuxedo)
4. **Installer**: graphical felineOS installer on the live ISO ("Install felineOS" in the app menu), whole disk or next to Windows; text installer as a backup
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

**On the live USB:** Steam isn't included, to keep the download small; the installer puts it on your installed system. Docs and man pages are left out of the live USB too. Its clock switches to your timezone once you're online (offline it stays on UTC).

**Not supported yet:** NVIDIA GPUs (no driver set up), disk encryption, Secure Boot. Needs a 64-bit PC (x86_64) with UEFI or BIOS.

## Installing
Boot the live USB, then open **Install felineOS** from the app menu (Super+Space). The installer first asks how much help you want:

- **I'm new to Linux**: every step explains what it means.
- **I know what I'm doing**: compact steps, plus the size of the felineOS partition (next to Windows), extra packages from the Arch repos, and the option to leave out the gaming set (Steam, Proton tools, GameMode, MangoHud).

Then: internet (Wi-Fi if needed), keyboard layout (every layout and variant, guessed from your location, with a box to try it and an optional second layout switched with Alt+Shift), disk, account, and a summary where you can change the timezone. Nothing on the disk changes until you press Install (erasing a disk takes two clicks). The install page shows the progress, tips and, if you want, the details.

**Install felineOS (text)** in the app menu is the same installer in a terminal, as a backup. Both log to `/tmp/felineos-install.log` (copied to `/var/log/felineos-install.log` on the installed system).

Install types:

- **Erase a whole disk**: felineOS gets the whole disk.
- **Next to Windows (dual boot)**, UEFI + GPT only: felineOS goes into the disk's largest free space and shares the existing EFI partition (never formatted); Windows appears in the felineOS boot menu. First shrink Windows in Disk Management (at least 32 GB, leave it "Unallocated"), turn off Fast Startup, and suspend BitLocker if it's on.

It picks the fastest mirrors for your country, then installs:

- btrfs (zstd compression) with subvolumes `@`, `@home`, `@log`, `@pkg`, `@snapshots`
- snapper snapshots before and after every pacman update (snap-pac), bootable from the GRUB menu ("felineOS snapshots"); **Undo** in the felineOS panel (or Settings > Restore the system) puts the system back to one of them (your files stay). It first saves the current system as a snapshot ("Before restoring …"), so a restore can be undone the same way
- linux-zen, with linux-lts as a fallback under "Advanced options"
- GRUB for UEFI and BIOS, zram swap (tuned like Fedora/CachyOS: swappiness 180), greetd + tuigreet login, NetworkManager
- pacman with 10 parallel downloads and colors; makepkg builds on all CPU cores
- ufw firewall: incoming connections blocked, except Steam Remote Play and Steam LAN transfers from your local network (`sudo ufw status`; open more with `sudo ufw allow PORT`)
- weekly package cache cleanup (keeps the 2 newest versions), power modes (power-profiles-daemon)

Not supported yet: disk encryption, Secure Boot (turn it off in the firmware settings), NVIDIA drivers.

## Settings
There is no desktop right-click menu (Hyprland has no desktop to click). Settings live in one menu, opened with **Super + I**, the gear in the top bar, a right-click on the cat button, or "Settings" in the app launcher:

| Entry | Opens |
|---|---|
| Wi-Fi | felineOS Wi-Fi menu (also: click the network icon in the bar) |
| Bluetooth | Blueman |
| Displays | nwg-displays |
| Sound | pavucontrol |
| Keyboard layout | layout and variant, optional second layout (Alt+Shift switches); `felineos-keyboard set pl` |
| Wallpaper | felineOS wallpaper, `~/Pictures/Wallpapers`, `~/Pictures` or any file (`felineos-wallpaper`); offers to match the colors |
| Colors | felineOS color theme (Forest, Tabby, Tuxedo), from the wallpaper, or around a picked color |
| Appearance | nwg-look (GTK theme, icons, cursor, fonts) |
| Network connections | nm-connection-editor (VPN, static IP, enterprise Wi-Fi) |
| Power mode | saver / balanced / performance / performance+ (see the felineOS panel below) |
| Power | lock / log out / suspend / reboot / shut down |

**Updates** (installed systems; the live USB doesn't update itself, the installer gets the newest packages): the pacman icon in the bar shows how many updates are waiting (checked once an hour, and again soon after a check that failed, e.g. while offline; right-click to check now). Click it to update everything (Arch and felineOS packages) in a terminal: type your password when asked. It first shows Arch Linux news since your last update, and stops to ask when a news item says an update needs manual intervention (`felineos-update news` prints them). From a terminal: `sudo pacman -Syu`. Afterwards it checks that every program can still start (`felineos-check-libs`) and tells you if Arch is halfway through an update (then update again a few hours later).

**Welcome window:** opens at the first login after installing: keyboard shortcuts, theme and wallpaper, gaming setup (Steam, Proton, launch options to copy, power mode), and how updates and Undo work. Open it again with "Welcome" in the app menu or Settings (`felineos-welcome`).

**felineOS panel:** click the power button at the right end of the bar (right-click: the plain power menu). It slides out with this PC's info (system, kernel, CPU, GPU, uptime), **felineOS updates** (your felineOS packages, which have a new version, how many updates are waiting, an Update button, and Undo: restore the system from before an update, then restart; your files stay), the **power mode** in one click, quick access (apps, settings, wallpaper, colors, displays, Wi-Fi) and lock / suspend / log out / reboot / shut down (the last three ask for a second click). Escape or a click elsewhere closes it. Power modes:
- **Saver**: longer battery. **Balanced**: everyday use. **Performance**: full speed for games.
- **Performance+**: full speed plus a light desktop with no blur, shadows, animations or rounded corners, for more FPS on weaker PCs. It stays on (also after a reboot) until you pick another mode.

From a terminal: `felineos-powermode set performance-plus` (or `power-saver`, `balanced`, `performance`).

**Dynamic island:** the pill in the middle of the top bar shows the time, CPU usage and temperature, GPU usage and temperature, RAM in use and the CPU fan speed (temperatures and fan only if your PC has those sensors; Intel's built-in GPU has no temperature of its own). Its colors follow your theme, including colors from the wallpaper or a picked color. Point at it to open it: the date, and each item with details and a meter. It hides during fullscreen games. To choose what it shows, or add your own items (any command, e.g. battery or free disk space), copy `/usr/share/felineos/island/island.conf` to `~/.config/felineos/island/island.conf` and edit it: the file explains how, and changes show within 2 seconds.

**Menus:** every felineOS menu (apps, Settings, Power, Wi-Fi...) is fuzzel, started through `felineos-menu`. If fuzzel can't start, you get a notification saying so instead of nothing happening.

**Games:** fullscreen games get direct scanout (lower input lag), VRR/FreeSync and may tear for even lower latency (Steam games; a game's own vsync still works). A fullscreen window keeps the screen from dimming and locking, so playing with only a controller is fine. The kernel doesn't slow down games that use "split locks" (like SteamOS). If a fullscreen game flickers, add `hl.config({ render = { direct_scanout = 0 } })` to your `~/.config/hypr/hyprland.lua`.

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
| Super + F | Fullscreen on / off |
| Super + 1–0 | Switch workspace |
| Super + Shift + 1–0 | Move window to workspace |
| Print | Screenshot a region to clipboard |
| Super + L | Lock screen (if it ever hangs: Ctrl+Alt+F2, log in, run `felineos-lock --restart`, then Ctrl+Alt+F1) |
| Super + Shift + E | Power menu (lock, log out, suspend, reboot, shut down) |

## Display
Resolution and refresh rate are automatic: each monitor gets its native resolution (1080p, 1440p, 4K...) at the highest refresh rate it offers there (e.g. 1080p 100 Hz even when the monitor calls 60 Hz its preferred mode). felineOS never lowers the resolution to get more Hz.
To change resolution, refresh rate, scale or layout by hand: Settings → Displays (nwg-displays). It saves to `~/.config/hypr/monitors.lua`, which the felineOS defaults load automatically.

## Themes
**Settings → Colors** (or `felineos-theme set tuxedo`) switches the colors of Hyprland, Waybar, the dynamic island, fuzzel, mako, kitty, the lock screen and the GTK accent, live.
- A theme is a palette: `/usr/share/felineos/themes/*.palette` (a few named hex colors). To make your own, copy one, change the colors, and run `felineos-theme set /path/to/mine.palette`.
- Your chosen theme is saved in `~/.config/felineos/theme`; `felineos-theme reset` goes back to Forest.
- **Colors from the wallpaper or one color:** Settings → Colors → *From the wallpaper* (or `felineos-theme from-wallpaper`) makes a theme from your wallpaper with matugen, and it follows when you change the wallpaper. *Pick a color…* builds a theme around one color: color wheel, eyedropper, or a hex code (`felineos-theme from-color ff8c42`). `felineos-theme from-image FILE` works with any picture.
- In kitty only the background, text, cursor and selection follow the theme; the 16 terminal colors stay the same so `ls`, git and vim stay readable.

## Ricing
- **Hyprland:** `~/.config/hypr/hyprland.lua` loads the felineOS defaults with `dofile(...)`. Add your changes below that line and they override the defaults, while you still get theme updates.
- **Waybar, fuzzel, mako, hyprlock:** copy the generated file from `/usr/share/felineos/config/<app>/` to `~/.config/<app>/` and edit your copy. Yours wins over every theme.
- **Idle times** (dim 5 min, lock 10, screen off 11, suspend 30 only on battery: plugged in or a desktop PC it stays on, so downloads keep going): copy `/usr/share/felineos/config/hypr/hypridle.conf` to `~/.config/hypr/`.
- **kitty:** copy `/etc/xdg/kitty/kitty.conf` to `~/.config/kitty/kitty.conf`.

## Building and helping out
Building the ISO, testing it, the package repo and releases: see [DEVELOPING.md](DEVELOPING.md).

## Team
- johnyyy4
- pokoplokop2008

## License
felineOS is free software, licensed under the [GNU General Public License v3.0 or later](LICENSE) (GPL-3.0-or-later).
The `archiso/` profile is based on Arch Linux's official `releng` profile from [archiso](https://gitlab.archlinux.org/archlinux/archiso), which is also GPL-3.0-or-later.
Packages installed into the ISO or by the installer (Hyprland, Steam, Mesa, ...) keep their own licenses.
