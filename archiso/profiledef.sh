#!/usr/bin/env bash
# shellcheck disable=SC2034

iso_name="felineos"
iso_label="FELINEOS_$(date --date="@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y%m)"
iso_publisher="felineOS <https://github.com/johnyyy4/OS>"
iso_application="felineOS Live"
iso_version="$(date --date="@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y.%m.%d)"
install_dir="feline"
bootmodes=('bios.syslinux'
           'uefi.systemd-boot')
pacman_conf="pacman.conf"
airootfs_image_type="squashfs"
# zstd: unpacks several times faster than xz (faster boot and app starts from USB),
# for a somewhat bigger ISO. Level 22 (max) only costs build time: zstd unpacks
# equally fast at every level, and it keeps the ISO under GitHub's 2 GiB file limit.
airootfs_image_tool_options=('-comp' 'zstd' '-Xcompression-level' '22' '-b' '1M')
bootstrap_tarball_compression=('zstd' '-c' '-T0' '--auto-threads=logical' '--long' '-19')
# Live overlay (tmpfs) size. archiso default is 256M, too small to install
# a few bigger packages on the live system. A percentage scales with RAM; tmpfs only uses what's written.
kernel_params_x86_64="cow_spacesize=50%"
file_permissions=(
  ["/etc/shadow"]="0:0:400"
  ["/etc/sudoers.d"]="0:0:750"
  ["/etc/sudoers.d/10-felineos-live"]="0:0:440"
  ["/root"]="0:0:750"
  ["/root/.automated_script.sh"]="0:0:755"
  ["/root/.gnupg"]="0:0:700"
  ["/usr/local/bin/choose-mirror"]="0:0:755"
  ["/usr/local/bin/Installation_guide"]="0:0:755"
  ["/usr/local/bin/livecd-sound"]="0:0:755"
  ["/usr/local/bin/felineos-live-timezone"]="0:0:755"
  ["/usr/local/bin/felineos-install"]="0:0:755"
  ["/usr/local/bin/steam"]="0:0:755"
)
