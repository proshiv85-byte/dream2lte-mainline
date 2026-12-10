#!/bin/bash
# Install the Android-on-mainline test setup on the phone over adb, from TWRP
# or from a running test boot (adbd is root there), then reboot into it:
#
#  - /metadata/mainline/init.rc: the phone's own /system/etc/init/hw/init.rc
#    plus android/init/mainline.rc (loaded through androidboot.init_rc)
#  - /metadata/mainline/vendor/lib64: the graphics stack (android/gfx/build.sh),
#    overlaid onto /vendor/lib64 at early-init
#  - BOOT: out/android/boot-android.img (android/build.sh), verified
#
#   android/install.sh [--no-flash] [--no-reboot]
#
# SYSTEM, VENDOR and USERDATA are not written. To go back, write the stock
# boot image to BOOT (sda7) from TWRP.
set -e
cd "$(dirname "$0")/.."
FLASH=1 REBOOT=1
for a in "$@"; do
	case $a in
	--no-flash) FLASH=0 ;;
	--no-reboot) REBOOT=0 ;;
	*) echo "usage: $0 [--no-flash] [--no-reboot]" >&2; exit 1 ;;
	esac
done
IMG=out/android/boot-android.img
STAGE=out/android-gfx/stage
[ $FLASH = 0 ] || [ -f $IMG ] || { echo "$IMG missing (android/build.sh)" >&2; exit 1; }
[ -d $STAGE/lib64 ] || { echo "$STAGE missing (android/gfx/build.sh)" >&2; exit 1; }

case $(adb get-state 2>/dev/null) in
recovery) MODE=twrp ;;
device) MODE=android ;;
*) echo "phone not reachable over adb" >&2; exit 1 ;;
esac
ph() { adb shell "$@"; }
if [ $MODE = android ] && [ "$(ph id -u | tr -d '\r')" != 0 ]; then
	echo "adbd is not root (only the test boot runs it as root; use TWRP)" >&2; exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
if [ $MODE = twrp ]; then
	M=/tmp/mainline-meta
	ph "mkdir -p $M /tmp/mainline-sys; mount | grep -q ' $M ' || mount /dev/block/by-name/HIDDEN $M"
	ph "mount | grep -q ' /tmp/mainline-sys ' || mount -o ro /dev/block/by-name/SYSTEM /tmp/mainline-sys"
	SYSRC=/tmp/mainline-sys/system/etc/init/hw/init.rc
	PUSHTMP=/tmp
	# TWRP's busybox may lack chcon and ls -Z (a mainline TWRP build has neither)
	TB="toybox "
else
	M=/metadata
	SYSRC=/system/etc/init/hw/init.rc
	PUSHTMP=/data/local/tmp
	TB=
fi

# init.rc: the stock one plus ours
adb pull $SYSRC "$TMP/init.rc" >/dev/null
grep -q '^# ---- mainline test boot' "$TMP/init.rc" && { echo "$SYSRC already has our part?" >&2; exit 1; }
cat android/init/mainline.rc >> "$TMP/init.rc"
ph "mkdir -p $M/mainline/vendor"
adb push "$TMP/init.rc" $M/mainline/init.rc >/dev/null

# task profiles: AOSP's SFMainPolicy/SFRenderEnginePolicy put SurfaceFlinger in the
# system-background cpuset, which Samsung's init limits to the little cores 0-3.
# Pixels override them per device; give it the foreground cpuset (all cores).
# App-switching test: missed frames 93 -> 5. mainline.rc bind-mounts this copy.
adb pull $(dirname $(dirname $(dirname $SYSRC)))/task_profiles.json "$TMP/tp.json" >/dev/null
python3 - "$TMP/tp.json" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
n = 0
for p in d["Profiles"]:
    if p["Name"] in ("SFMainPolicy", "SFRenderEnginePolicy"):
        for a in p["Actions"]:
            if a["Name"] == "JoinCgroup" and a["Params"]["Controller"] == "cpuset":
                a["Params"]["Path"] = "foreground"; n += 1
assert n == 2, "SurfaceFlinger task profiles not found"
json.dump(d, open(sys.argv[1], "w"), indent=2)
PYEOF
adb push "$TMP/tp.json" $M/mainline/task_profiles.json >/dev/null
# the power HAL's config with mainline's nodes: the vendor one writes the 4.4 interactive
# governor's and the Mali driver's nodes, so no hint boosted anything (see mainline.rc)
adb push android/powerhint.json $M/mainline/powerhint.json >/dev/null
ph "chmod 644 $M/mainline/powerhint.json; { ${TB}chcon u:object_r:vendor_configs_file:s0 $M/mainline/powerhint.json; true; }"
ph "chmod 644 $M/mainline/task_profiles.json; { ${TB}chcon u:object_r:task_profiles_file:s0 $M/mainline/task_profiles.json; true; }"
# graphics libraries: only when they changed. From a running test boot the old files stay
# mapped through the /vendor/lib64 overlay, so replacing them pins their space on the
# 44 MB /metadata until the next reboot ("No space left on device").
want=$(cd $STAGE && find lib64 -type f | sort | xargs md5sum | md5sum | cut -d' ' -f1)
have=$(ph "cd $M/mainline/vendor 2>/dev/null && find lib64 -type f | sort | xargs md5sum | md5sum" | cut -d' ' -f1)
if [ "$want" = "$have" ]; then
	echo "graphics libraries unchanged"
	ph "chmod u=rwX,go=rX $M/mainline/init.rc; { ${TB}chcon u:object_r:metadata_file:s0 $M/mainline/init.rc; true; }"
else
tar -C $STAGE -cf "$TMP/gfx.tar" lib64
adb push "$TMP/gfx.tar" $PUSHTMP/mainline-gfx.tar >/dev/null
ph "cd $M/mainline/vendor && rm -rf lib64 && tar -xf $PUSHTMP/mainline-gfx.tar && rm $PUSHTMP/mainline-gfx.tar &&
    chown -R 0:0 lib64 && chmod -R u=rwX,go=rX lib64 $M/mainline/init.rc &&
    { ${TB}chcon -R u:object_r:vendor_file:s0 lib64; ${TB}chcon u:object_r:metadata_file:s0 $M/mainline/init.rc; true; } && sync"
# TWRP's busybox chcon returns 1 even when it relabels: check the labels instead
ph "${TB}ls -Z $M/mainline/vendor/lib64/hw/hwcomposer.drm.so" | grep -q vendor_file ||
	{ echo "relabeling /metadata/mainline failed" >&2; exit 1; }
fi
# Wi-Fi: modules (android/build.sh), the modprobe helper, and the firmware copied on the
# phone from the vendor partition (Samsung's files stay on the phone)
MODS=out/android/modules
if [ -d $MODS ]; then
	# the VENDOR partition itself, not /vendor: on a test boot files there are bind-mounted
	VEN=$PUSHTMP/mainline-ven
	ph "mkdir -p $VEN; mount | grep -q ' $VEN ' || mount -o ro /dev/block/by-name/VENDOR $VEN"
	ph "rm -rf $M/mainline/modules && mkdir -p $M/mainline/modules $M/mainline/firmware/brcm"
	for f in $MODS/*.ko; do adb push "$f" $M/mainline/modules/ >/dev/null; done
	adb push android/init/modprobe.sh $M/mainline/modprobe.sh >/dev/null
	adb push android/init/postboot.sh $M/mainline/postboot.sh >/dev/null
	adb push android/init/display_settings.xml $M/mainline/display_settings.xml >/dev/null
	adb push android/init/vintf-empty.xml $M/mainline/vintf-empty.xml >/dev/null
	# the phone's vendor manifest minus the radio HALs (no modem driver on mainline)
	adb pull $VEN/etc/vintf/manifest.xml "$TMP/vendor-manifest.xml" >/dev/null
	python3 -I - "$TMP/vendor-manifest.xml" <<'PYEOF'
import re, sys
p = sys.argv[1]; s = open(p).read()
drop = lambda m: re.match(r"(android|vendor\.samsung)\.hardware\.radio(\.|$)", m) is not None
out, n = [], 0
for part in re.split(r"(\s*<hal\b.*?</hal>)", s, flags=re.S):
    m = re.search(r"<hal\b.*?<name>([^<]+)</name>", part, re.S)
    if m and drop(m.group(1)):
        n += 1; continue
    out.append(part)
assert n > 0, "no radio HALs found"
open(p, "w").write("".join(out))
print("  vendor manifest: %d radio HALs removed" % n)
PYEOF
	adb push "$TMP/vendor-manifest.xml" $M/mainline/vendor-manifest.xml >/dev/null
	# the vendor fstab without the mounted UFS entries the test DTB renames (see
	# mainline.rc); the raw emmc ones stay: "reboot recovery" needs /misc in the fstab
	# (init writes the bootloader message there; mainline.rc gives it a RAM file)
	ph "grep -v -E '^/dev/block/platform/11120000.ufs/.*[[:space:]](ext4|f2fs)[[:space:]]' $VEN/etc/fstab.samsungexynos8895 > $M/mainline/fstab.samsungexynos8895"
	ph "cd $M/mainline/firmware/brcm &&
	    cp $VEN/etc/wifi/bcmdhd_sta.bin_b0 brcmfmac4361-pcie.bin &&
	    cp $VEN/etc/wifi/nvram.txt_r02j_b0 brcmfmac4361-pcie.txt &&
	    cp $VEN/etc/wifi/bcmdhd_clm.blob brcmfmac4361-pcie.clm_blob &&
	    cp $VEN/firmware/companion_fw_2l2_3h1.bin $M/mainline/firmware/ &&
	    chmod 644 $M/mainline/firmware/companion_fw_2l2_3h1.bin &&
	    chmod 755 $M/mainline/modprobe.sh $M/mainline/postboot.sh && chmod 644 $M/mainline/modules/*.ko $M/mainline/vintf-empty.xml $M/mainline/vendor-manifest.xml $M/mainline/fstab.samsungexynos8895 $M/mainline/display_settings.xml * &&
	    { ${TB}chcon -R u:object_r:metadata_file:s0 $M/mainline/modules $M/mainline/firmware $M/mainline/modprobe.sh $M/mainline/postboot.sh; ${TB}chcon u:object_r:vendor_configs_file:s0 $M/mainline/vintf-empty.xml $M/mainline/vendor-manifest.xml $M/mainline/fstab.samsungexynos8895; true; }"
	ph "umount $VEN; rmdir $VEN" || true
	echo "installed $(ls $MODS | wc -l) modules and the Wi-Fi firmware"
fi
echo "installed init.rc and $(du -sh $STAGE/lib64 | cut -f1) of libraries to /metadata/mainline"
if [ $MODE = twrp ]; then
	ph "cd /; umount $M; umount /tmp/mainline-sys" || true
fi

if [ $FLASH = 1 ]; then
	SIZE=$(stat -c %s $IMG)
	SUM=$(sha256sum $IMG | cut -d' ' -f1)
	adb push $IMG $PUSHTMP/boot-android.img >/dev/null
	ph "dd if=$PUSHTMP/boot-android.img of=/dev/block/by-name/BOOT bs=1M 2>/dev/null && sync && rm $PUSHTMP/boot-android.img"
	GOT=$(ph "head -c $SIZE /dev/block/by-name/BOOT | sha256sum" | cut -d' ' -f1)
	[ "$GOT" = "$SUM" ] || { echo "BOOT verify FAILED" >&2; exit 1; }
	echo "flashed and verified $IMG"
fi

if [ $REBOOT = 1 ]; then
	# "normal" sets S-Boot's reboot reason; a plain reboot keeps the shim's
	# DEV_RECOVERY preset and ends up in TWRP
	if [ $MODE = twrp ]; then adb reboot; else ph "reboot normal"; fi
fi
