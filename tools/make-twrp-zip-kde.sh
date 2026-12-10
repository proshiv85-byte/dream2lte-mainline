#!/usr/bin/env bash
# TWRP zip of ARMtix with the mainline kernel, KDE Plasma,
# FEX and Steam (steam-fex):
#
#   tools/make-twrp-zip-kde.sh [ssh-target]
#
# Like tools/make-twrp-zip.sh, but the rootfs is not the running system: it
# is the chroot $CHROOT on the phone (default /home/armtix/kde-build/root), a
# copy of a freshly flashed ARMtix with Plasma installed in it (seatd replaced
# by elogind, which KWin needs; kwin_wayland without its file capability, see
# /etc/pacman.d/hooks/90-armtix-kwin-nocap.hook; armtix-plasma and
# armtix-session in /usr/local/bin). The kernel, boot image and modules are
# reused from $KERNEL_FROM (the staging dir of an earlier mainline zip), so
# the image runs the kernel the chroot was tested with.
#
# Sanitized with ARMtix's tools/rootfs_export.py like the other images; the
# home directory is ARMtix's curated overlay with the mainline fixes, plus
# the session choice (~/.config/armtix-session, default plasma).
#
# Output: $OUTDIR/ARMtix-dream2lte-mainline-kde-<date>.zip
set -euo pipefail
TOP="$(cd "$(dirname "$0")/.." && pwd)"
cd "$TOP"
TARGET=${1:-root@172.16.42.1}
ARTIXP=${ARTIXP:-$HOME/work/artixp}
CHROOT=${CHROOT:-/home/armtix/kde-build/root}
KERNEL_FROM=${KERNEL_FROM:-$TOP/out/twrp-zip-refresh/armtix}
OUTDIR=${OUTDIR:-$ARTIXP/work/deploy-kde}
DATE=$(date +%Y%m%d)
OUT=$OUTDIR/ARMtix-dream2lte-mainline-kde-$DATE.zip
STAGE=$TOP/out/twrp-zip-kde
SSH=(ssh -o ConnectTimeout=10 ${SSH_EXTRA:-} "$TARGET")

[ -f "$ARTIXP/tools/rootfs_export.py" ] || { echo "no $ARTIXP/tools/rootfs_export.py (set ARTIXP)" >&2; exit 1; }
OVERLAY_HOME=$ARTIXP/work/rootfs/overlay/home/armtix
[ -d "$OVERLAY_HOME" ] || OVERLAY_HOME=$ARTIXP/rootfs/overlay/home/armtix
[ -d "$OVERLAY_HOME" ] || { echo "no ARMtix overlay home in $ARTIXP" >&2; exit 1; }
for f in boot.img mainline.tar.xz kfw busybox build-info; do
	[ -f "$KERNEL_FROM/$f" ] || { echo "no $KERNEL_FROM/$f (set KERNEL_FROM)" >&2; exit 1; }
done
"${SSH[@]}" "test -x $CHROOT/usr/bin/startplasma-wayland && test -x $CHROOT/usr/local/bin/armtix-session" ||
	{ echo "$TARGET:$CHROOT is not a finished Plasma chroot" >&2; exit 1; }

# Samsung firmware on the phone's rootfs: never in the zip
BLOBS="
usr/lib/firmware/brcm/brcmfmac4361-pcie.bin
usr/lib/firmware/brcm/brcmfmac4361-pcie.txt
usr/lib/firmware/brcm/brcmfmac4361-pcie.clm_blob
usr/lib/firmware/brcm/BCM4347B0.hcd
usr/lib/firmware/calliope_sram.bin
usr/lib/firmware/calliope_dram.bin
usr/lib/firmware/calliope_iva.bin
usr/lib/firmware/abox/SoundBoosterParam.bin
usr/lib/firmware/abox/dsm.bin
usr/lib/firmware/abox/dsm_tune.bin
usr/lib/firmware/abox/APBargeIn_AUDIO_SLSI.bin
usr/lib/firmware/abox/APBiBF_AUDIO_SLSI.bin
usr/lib/firmware/abox/AP_AUDIO_SLSI.bin
usr/lib/firmware/s5p-mfc-v11.fw
usr/lib/firmware/companion_fw_2l2_3h1.bin
usr/lib/firmware/exynos8895_acpm_dvfs.fw
"
# development leftovers, OpenRC's cached dependency tree (rebuilt at boot)
DEV_FILES="
etc/udev/rules.d/10-microsd.rules
etc/modprobe.d/cpuidle-test.conf
var/cache/rc/deptree
var/cache/rc/depconfig
"

rm -rf "$STAGE"; mkdir -p "$STAGE/META-INF/com/google/android" "$STAGE/armtix" "$OUTDIR"
A=$STAGE/armtix
echo ">> kernel, boot image, modules (from $KERNEL_FROM)"
cp "$KERNEL_FROM"/{boot.img,mainline.tar.xz,kfw,busybox} "$A/"
KVER_LINE=$(sed -n 's/^KERNEL_VERSION=//p' "$KERNEL_FROM/build-info")
KVER=$(echo "$KVER_LINE" | tr -d '"' | cut -d' ' -f1)
printf 'BUILD_DATE=%s\nKERNEL_VERSION=%s\nVARIANT=kde\n' "$DATE" "$KVER_LINE" > "$A/build-info"
cp tools/twrp/update-binary "$STAGE/META-INF/com/google/android/update-binary"
echo "# dummy - the installer is update-binary" > "$STAGE/META-INF/com/google/android/updater-script"
cp tools/twrp/README-kde.txt "$STAGE/README.txt"

echo ">> home (ARMtix overlay + mainline fixes + session choice)"
H=$STAGE/home
cp -a "$OVERLAY_HOME" "$H"
# sway: the real output name (DSI-1) comes from output.conf, written by
# armtix-sway; restore the brightness at login
sed -i 's|^set \$out FBDEV-fb0$|&\n# real output name (DSI-1 on mainline), written by armtix-sway\ninclude ~/.config/sway/output.conf|' "$H/.config/sway/config"
sed -i 's|^exec armtix-screen apply$|exec armtix-brightness restore\n&|' "$H/.config/sway/config"
grep -q '^include ~/.config/sway/output.conf' "$H/.config/sway/config" || { echo "sway config: output.conf include not added" >&2; exit 1; }
# dusk theme (sway), applied the way armtix-theme does
T=$H/.config/armtix-themes/dusk
mkdir -p "$T"
(cd rootfs/theme-dusk && find . -type f ! -name README.md ! -name bashrc ! -name wallpaper.py |
	cpio -pdm --quiet "$T")
python3 rootfs/theme-dusk/wallpaper.py 1440 2960 "$T/sway/wallpaper.png" >/dev/null
python3 rootfs/theme-dusk/wallpaper.py 2960 1440 "$T/sway/wallpaper-landscape.png" >/dev/null
(cd "$T" && find . -type f ! -name osk.conf | cpio -pdm --quiet "$H/.config")
cp -f "$T/osk.conf" "$H/.config/armtix-osk.conf"
echo dusk > "$H/.config/armtix-themes/current"
cp rootfs/theme-dusk/bashrc "$H/.bashrc"
mkdir -p "$H/.config/btop"
printf 'color_theme = "dusk"\n' > "$H/.config/btop/btop.conf"
# tty1 autologin starts the desktop from ~/.config/armtix-session
sed -i 's|^\texec armtix-sway$|\texec armtix-session|; s|-> sway (GPU via libhybris)\.|-> the desktop in ~/.config/armtix-session (armtix-session).|' "$H/.bash_profile"
grep -q '^	exec armtix-session$' "$H/.bash_profile" || { echo ".bash_profile: armtix-session not set" >&2; exit 1; }
cat > "$H/.config/armtix-session" <<'EOF'
plasma
# Desktop started on the phone screen at login (first word of line 1):
#   plasma   KDE Plasma (default)
#   sway     sway (ARMtix's original desktop)
# Takes effect at the next login: reboot, or `loginctl terminate-user armtix`.
EOF
# KWin's virtual keyboard (maliit): the only one KWin shows on the lock
# screen; wvkbd (armtix-osk) is a plain layer-shell client, hidden there
grep -q '^\[Wayland\]' "$H/.config/kwinrc" 2>/dev/null && { echo "kwinrc: [Wayland] already there" >&2; exit 1; }
cat >> "$H/.config/kwinrc" <<'EOF'

[Wayland]
InputMethod=/usr/share/applications/com.github.maliit.keyboard.desktop
VirtualKeyboardEnabled=true
EOF

echo ">> file capabilities (chroot)"
"${SSH[@]}" "getcap -r $CHROOT/usr 2>/dev/null" | awk -v r="$CHROOT" '{sub("^" r, "", $1); print $1, $2}' > "$A/caps.txt"
cat "$A/caps.txt"
grep -q '^/usr/bin/kwin_wayland ' "$A/caps.txt" && { echo "kwin_wayland still has a file capability" >&2; exit 1; }
grep -q '^/usr/bin/newuidmap ' "$A/caps.txt" || { echo "newuidmap has no file capability (lost in the chroot copy?)" >&2; exit 1; }

echo ">> rootfs (streamed from $TARGET:$CHROOT, sanitized, xz)"
{
	printf '%s\n' $BLOBS $DEV_FILES
	# the chroot's modules: the zip has the ones matching its kernel
	"${SSH[@]}" "cd $CHROOT && find usr/lib/modules/$KVER 2>/dev/null"
} > "$STAGE/drop-list.txt"
"${SSH[@]}" "sync; tar -C $CHROOT --one-file-system --numeric-owner -cpf - \
	--exclude=./swapfile --exclude=./vendor --exclude='./var/cache/pacman/pkg/*' \
	--exclude=./home/armtix/.config/mozilla --exclude=./home/armtix/.cache \
	--exclude='./tmp/*' --exclude='./var/tmp/*' --exclude='./mnt/system/*' \
	--exclude='./proc/*' --exclude='./sys/*' --exclude='./dev/*' --exclude='./run/*' . 2>/dev/null; true" |
	python3 "$ARTIXP/tools/rootfs_export.py" --shadow-hash "$(openssl passwd -6 armtix)" \
		--drop-list "$STAGE/drop-list.txt" --home "$H" |
	xz -T0 -6 > "$A/rootfs.tar.xz"

echo ">> checks"
xz -dc "$A/rootfs.tar.xz" | tar -t > "$STAGE/rootfs.list"
if grep -xF -f <(sed 's|^|./|' "$STAGE/drop-list.txt") "$STAGE/rootfs.list"; then
	echo "dropped files still in the rootfs" >&2; exit 1
fi
for f in ./usr/bin/startplasma-wayland ./usr/bin/kwin_wayland ./usr/bin/steam-fex ./usr/bin/FEX \
	./usr/lib/fex-compat/fex-compat.so ./usr/local/bin/armtix-session ./usr/local/bin/armtix-plasma \
	./etc/runlevels/boot/elogind ./home/armtix/.config/armtix-session ./home/armtix/.config/sway/config; do
	grep -qxF "$f" "$STAGE/rootfs.list" || { echo "missing in the rootfs: $f" >&2; exit 1; }
done
grep -qxF ./etc/runlevels/boot/seatd "$STAGE/rootfs.list" && { echo "seatd still enabled" >&2; exit 1; }
grep -qxF ./usr/bin/startplasmamobile "$STAGE/rootfs.list" && { echo "Plasma Mobile is still installed" >&2; exit 1; }
(cd "$A" && sha256sum boot.img rootfs.tar.xz mainline.tar.xz > sha256sums)
ls -la "$A"

echo ">> zip"
rm -f "$OUT"
(cd "$STAGE" && zip -r -0 -q "$OUT" META-INF armtix README.txt)
ls -la "$OUT"; (cd "$(dirname "$OUT")" && sha256sum "$(basename "$OUT")") | tee "$OUT.sha256"
