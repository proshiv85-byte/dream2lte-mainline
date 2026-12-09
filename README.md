# dream2lte-mainline

Mainline Linux for the **Samsung Galaxy S8+ (SM-G955F, "dream2lte", Exynos 8895)**,
made for the [ARMtix (Artix Linux) port](https://github.com/proshiv85-byte/armtix-on-s8plus).

> [!NOTE]
> **Almost all of the hardware works** (see the table below). Still missing:
> the earpiece and microphones, calls and SMS, and deep sleep.
> Nothing here is upstream yet, so keep a working boot image and TWRP at hand
> when flashing.

The kernel is current mainline (7.3 and the start of the 7.4 merge window, the
commit in [`patches/BASE`](patches/BASE)) plus the patches in [`patches/`](patches/).
It boots the ARMtix root filesystem from the internal UFS (the USERDATA partition, `sda27` on most units, `sda28` on some).

## Status

| Hardware | State |
|---|---|
| CPUs (8 cores), RAM (3.5 GB usable) | works, idle cores are powered down |
| CPU frequency scaling | works: A53 455–1690 MHz, Mongoose 741–2314 MHz, via the APM firmware (needs the DVFS plugin, see below) |
| GPU (Mali-G71 MP20) | works: `panfrost` + Mesa (OpenGL ES 3.1, OpenGL 3.1, reported as 3.3 for apps, see Rootfs notes), DVFS 260–546 MHz, sway renders on it |
| WiFi (BCM4361) | works: scan and connect, 2.4 + 5 GHz, via `brcmfmac` (needs the Samsung firmware, see below) |
| Thermal | works: CPU, GPU and ISP sensors, CPUs throttle at 80 °C (big) / 90 °C (little), shutdown at 115 °C; battery, charger and USB connector thermistors |
| microSD | works: SD high-speed mode (41.6 MHz), reads ~18 MB/s, writes as fast as the card allows (~6 MB/s on mine). No UHS (1.8 V) modes yet |
| Display | works: DRM driver (`exynosdrm`), GPU buffers flipped straight to the panel at 60 Hz; brightness (`/sys/class/backlight/panel`), screen off (`swaymsg "output * power off"`) |
| Touchscreen (STM FTS8) | works |
| Buttons | works |
| UFS storage | works (HS-G3, 2 lanes), verified reads/writes |
| USB device mode | works, high-speed (RNDIS/NCM/... via configfs). SuperSpeed (USB 3) support is in the PHY driver but untested: no USB 3 cable at hand yet |
| Battery fuel gauge | works (MAX77865 FG, `max17042` driver) |
| Charging | works: computer port 500 mA, charging port (CDP) 1.5 A, wall charger 2.1 A, Quick Charge 2.0 chargers at 9 V (1.65 A in, 2.5 A to the battery), slower or stopped when the battery is too cold or too hot. USB PD (up to 15 W) and Type-C 1.5 / 3 A are in but untested; no Samsung AFC yet |
| RTC | works (S2MPS17, through the APM firmware), with a wake-up alarm (`rtcwake`, `/sys/class/rtc/rtc0/wakealarm`) |
| Reboot, reboot to recovery | works; hardware watchdog available |
| Power off | works. Plugging a charger into the powered-off phone starts off-mode charging (battery screen, hold power to boot, unplug to power off), see Booting |
| Video decoding (MFC) | works: H.264, HEVC, VP8, VP9 through V4L2 (the older codecs it lists are untested), e.g. FFmpeg's `h264_v4l2m2m`; in Firefox for H.264/HEVC with the patched libavcodec below (1080p at ~4% CPU); VP9 in Firefox still in software |
| Bluetooth | works (BCM4361 over UART1, BlueZ): pairing, A2DP headphones through PulseAudio. Needs the vendor patch file, see Rootfs notes |
| USB host (OTG) | works through the USB-C controller (S2MM005) with 5 V from the charger (up to 1.5 A). Devices without the CC resistor (cheap USB-C gadgets) aren't detected, also not by the Samsung kernel: `echo source > /sys/class/typec/port0/port_type` forces host mode, `dual` goes back (do that before plugging in a PC or charger) |
| Audio | headphone jack playback works (ABOX with the vendor Calliope firmware, CS47L93 codec), 48 kHz; needs the firmware, see Rootfs notes. loudspeaker works too (MAX98506 on UAIF4, [notes](notes/loudspeaker.md)); earpiece, mics and jack detection not yet. USB audio devices work |
| Vibration, notification LED | works: the MAX77865 haptic block on SoC PWM1 as a force-feedback input device (`max77865-haptic`, `fftest`), driven at the motor's 160 Hz (the PWM's timers count from OSCCLK, patches 0063/0064), the RGB LED as `red/green/blue:status` LED class devices (`max77865-pmic`, patch by [homecharlygit](https://github.com/homecharlygit) from the [ztOS S8+ port](https://github.com/homecharlygit/ztOS/tree/samsung-dream2lte)) |
| Suspend | suspend-to-idle (s2idle, `echo mem > /sys/power/state`): devices and the screen are off, the CPUs idle until the power key or the RTC alarm wakes the phone. No deep sleep yet (the SoC stays powered) |
| Modem (Shannon CP) | boots, registers on LTE, mobile data works on `rmnet0` (~13 Mbit/s down on my test); AT commands on `/dev/umts_router`. Needs Samsung's `cbd` from the phone's VENDOR partition in a small chroot and the test tools in [`tools/modem`](tools/modem), see [notes/modem.md](notes/modem.md). No SMS/calls/ModemManager yet |
| Cameras | front camera (S5K3H1, 8 MP) works: raw capture at 3264x2448 / 1632x1224, 30 fps, through the CSIS MIPI receiver's own DMA (no Samsung ISP); libcamera's software ISP makes it a normal camera (needs the libcamera patches in [`tools/libcamera`](tools/libcamera)), see [notes/camera.md](notes/camera.md). Contrast autofocus (libcamera patch). Rear camera (S5K2L2, 12 MP, behind the 73C3 companion chip) works at 2016x1512, 30 fps, through CSIS0, with autofocus and OIS; full resolution streams but needs calibration |

## What's in the patches

- `exynos8895-dream2lte.dts` (based on the upstream Galaxy S8 one), with the
  firmware's secure memory carve-outs reserved
- UFS: Exynos8895 host and PHY support for `ufs-exynos` / `phy-samsung-ufs`
  (+ a `get_upmcrs` hook in the UFS core: this host reports power mode
  results in its UniPro block)
- USB: Exynos8895 USB DRD PHY (`phy-exynos5-usbdrd`) and DWC3 glue; DWC3
  switches between device and host mode (default: device) from the Type-C
  controller
- S2MM005 USB-C controller (new driver, `s2mm005`): its firmware runs
  Type-C and USB PD; the driver follows the attach state for the USB role
  and VBUS, and as a sink reports the Rp current and the USB PD contract (it
  asks the firmware for the best PDO up to 15 W / 9 V, like the vendor
  kernel) as the `s2mm005-source` power supply for the charger
- front camera: S2MPB02 camera PMIC LDOs (new `s2mpb02-regulator`), S5K3H1
  sensor driver (new `s5k3h1`), and an Exynos8895 CSIS driver (new
  `exynos8895-csis`): MIPI CSI-2 receiver, D-PHY and its write DMA for raw
  Bayer frames, with the camera DVFS level set through the APM while
  streaming
- Shannon modem (new driver, `samsung-shannon`): CP power through the
  secure monitor, the AP↔CP mailbox, firmware loading with Samsung's `cbd`
  (same `umts_boot0` ioctls as the vendor driver), the SBD shared memory
  rings, `umts_*` IPC/AT character devices and `rmnet` raw-IP interfaces
- PMIC access: the APM firmware drives the SPEEDY bus to the PMIC itself
  (voltage changes), so PMIC registers are read and written through it
  (`i2c-exynos-acpm-pmic`), as on the vendor kernel. Accessing SPEEDY
  directly from Linux while the firmware does DVFS hangs the phone. The
  direct SPEEDY driver (`i2c-exynos-speedy`) is still in the patches but
  unused.
- S2MPS17 PMIC: touchscreen and audio codec regulators (LDO32, LDO33) and RTC
- display: Exynos8895 DECON-F driver for `exynosdrm`. It keeps the display
  path set up by the bootloader (command mode panel, DSC, DSI) and only
  flips buffers; with the name `exynos`, Mesa scans out panfrost-rendered
  buffers directly. Panel commands go through the DSI host: the panel
  sleeps while the screen is off, and brightness sets how long each frame
  is lit (AOR), on the bootloader's gamma curve. No render node on this SoC
  (Mesa would leak scanout buffers through it). `exynosdrm` also accepts
  devices without a SysMMU when `EXYNOS_IOMMU` is set (enabled for ABOX)
- CPU idle: PSCI core power-down; `exynos8895-cpupm` sets the core's PMU
  power configuration around it (and disarms the cluster power-down the
  bootloader leaves enabled, which loses the L2 contents)
- microSD: card supplies (S2MPS17 LDO2 + switched VDD) and slot; the
  Exynos8895 `dw_mmc` data timeout register uses the extended layout
  (multiplier in TMOUT[10:8], like ARTPEC-8), without which every read above
  ~7 MHz timed out at once; an mmc block fix for requests stuck in
  single-block mode after a retry
- watchdog: Exynos8895 variant of `s3c2410_wdt`; the APM firmware is
  stopped before a reset like on the vendor kernel
- MAX77865 charger: charge current by charger type (BC1.2 detection of the
  MUIC), battery temperature limits like the vendor kernel, and the
  charger's watchdog cleared regularly (without it, charging stopped about
  a minute and a half after boot); USB routing of the MUIC; input limits
  from the S2MM005 (Type-C current, USB PD contract); 9 V with Quick
  Charge 2.0 on D+/D- through the MUIC; the 5 V boost for USB host mode as
  a regulator
- video codec: MFC v11 support for `s5p-mfc` (v10 interface; firmware start,
  buffer sizes, keyframe and timestamp fixes, single-buffer NV12 output),
  and fixes for players like Firefox: more capture buffers, restart after a
  drain (`V4L2_DEC_CMD_START`) for loops and seeks
- audio: an ABOX driver (`snd-soc-exynos8895-abox`) that boots the vendor
  Calliope firmware on the ABOX Cortex-A7, talks its IPC protocol and plays
  through RDMA0 and the mixer to UAIF0 (or UAIF4); the dream2lte sound card
  with the CS47L93 codec on SPI (headphones on HPOUT2, FLL1 from a 26 MHz
  MCLK1 out of the SoC's XCLKOUT, hence the Exynos8895 variant of
  `exynos-clkout`); ABOX, its SysMMU and power domain in the DT. A MAX98506
  loudspeaker amplifier on UAIF4 (pins gph3-0..3, not the vendor DT's
  gph0-5..7, see [notes](notes/loudspeaker.md)). The UAIFs are started in
  prepare, before the RDMA's trigger, so the DMA can't free-run ahead of the
  I2S port that paces it (fix by homecharlygit, from the ztOS S8+ port)
- vibration motor and notification LED: a new `max77865-pmic` driver for the
  MAX77865's haptic block (driven from SoC PWM1 at 20.48 kHz, memless
  force feedback) and its RGB LED; the SoC PWM block in the DT (by
  homecharlygit, from the ztOS S8+ port)
- Bluetooth: BCM4361 on UART1 for `hci_bcm`/`btbcm` (its placeholder
  address is marked unconfigured, so userspace sets the real one)
- ADC: Exynos8895 variant of `exynos_adc`; the battery, charger and USB
  connector thermistors are read through it with `generic-adc-thermal`
- `stmfts`: FTS8 variant (`st,stmfts8`)
- ACPM (the APM power-management firmware): loading of the firmware plugins
  the 8895 expects from the kernel, DVFS clocks for `clk-acpm`, mailbox and
  OPP tables, so `cpufreq-dt` drives the CPU clusters
- PCIe: Exynos8895 host driver (`pcie-exynos8895`, DesignWare based) for the
  WiFi chip; its outbound window is only 4 MiB, so the chip's 4 MiB RAM BAR
  is clipped and the register BAR moved above it on the bus
- `brcmfmac`: BCM4361 support (PCIe, Samsung's firmware); BSS max idle is
  turned off, the firmware crashed while joining some Wi-Fi 7 routers with it
- GPU: Mali-G71 node for `panfrost`, clocked through ACPM like the CPUs
- `exynos8895_tmu`: temperature sensors of the 8895 TMU, thermal zones with
  cpufreq cooling

The vendor kernel (Samsung 4.4) was used as the reference for the hardware
sequences; the code was written for mainline with an AI assistant (Claude),
see the `Assisted-by` tags. No `Signed-off-by` is added: these are not
submissions.

## Using it

- brightness: `echo 1500 > /sys/class/backlight/panel/brightness` (0–2916;
  `brightnessctl` works too). It is not saved across reboots.
- screen off and on: `swaymsg "output * power off"` / `power on`, or
  swayidle
- charger: `/sys/class/power_supply/max77865-charger/` shows the charger
  type (`usb_type`), the current limits and the battery temperature state
  (`health`). `echo inhibit-charge > charge_behaviour` stops charging while
  the phone keeps running from USB; writing `constant_charge_current` (µA)
  lowers the charge current. `voltage_now` is the charger's voltage (9 V with
  Quick Charge); `echo N > /sys/module/max77865_charger/parameters/fast_charge`
  keeps chargers at 5 V (or `max77865_charger.fast_charge=0` on the command
  line).
- USB-C: `/sys/class/power_supply/s2mm005-source/` shows what a USB-C
  charger offers (`usb_type` C or PD, `voltage_now`, `current_max`), and
  `/sys/class/typec/port0/power_operation_mode` the Type-C current
- audio: the `Output` mixer control picks `Headphones` or `Speaker` (`amixer
  sset Output Headphones`); [`rootfs/armtix-audio`](rootfs/armtix-audio)
  sets the headphone route at boot

## Booting

S-Boot loads the boot.img kernel at `0x80080000` and only accepts boot images
with a Samsung DTBH. A mainline Image must sit on a 2 MiB boundary, so the
boot image carries a tiny shim ([`shim/shim.S`](shim/shim.S)) that

1. enables the display controller's trigger so the framebuffer keeps refreshing,
2. copies the DTB and the Image to aligned addresses and jumps to the kernel,
3. with `DEV_RECOVERY=1`, presets the Samsung reboot reason to "recovery" so a
   crash or reset of the new kernel lands in TWRP instead of boot looping,
4. copies S-Boot's boot mode (`androidboot.mode=` in the bootargs of the DTB
   S-Boot passes) into `/chosen/dream2lte,sboot-mode` of our DTB, or `none`,
5. hands a real boot.img ramdisk over to the kernel: S-Boot loads it to
   `0x89000000` and puts its bounds into the DTB it passes; the shim copies
   them into `/chosen/linux,initrd-start/-end` of ours
   ([`shim/initrd.c`](shim/initrd.c)). The zero-filled dummy ramdisk of our
   own boot images is left alone,
6. with `LZ4=1`, carries the Image LZ4-compressed (legacy format, `lz4 -l`)
   and unpacks it ([`shim/lz4.c`](shim/lz4.c)), for kernels that don't fit
   the 40 MiB BOOT partition uncompressed (postmarketOS). This runs with the
   MMU and caches off, so it adds about 15 s to the boot.

[`shim/shim.lds`](shim/shim.lds) keeps all shim code and data below the
payload, which the Image is copied or unpacked over; without it, lld puts
`.rodata` after the payload.

Otherwise the DTB passed by S-Boot is ignored, the kernel command line is
built in. A small initramfs mounts the USERDATA partition (found by its GPT name) and switches to `/sbin/init`.

**Off-mode charging:** plugging a charger into the powered-off phone powers
it on with the boot mode `charger`. The initramfs then runs
[`tools/chgmode.c`](tools/chgmode.c) instead of booting: it shows the battery
level for 5 s and then turns the screen black (the panel is AMOLED; in the
initramfs the framebuffer is simpledrm, which can't put the panel to sleep),
a short press of the power key shows it again, holding the power key for
1.5 s boots the system, and unplugging the charger powers the phone off. The
kernel's charger driver charges meanwhile (QC 2.0 included).

## Building

Needs an `aarch64-linux-gnu-` cross toolchain, `dtc`, python3 and a static
aarch64 busybox (e.g. from the Alpine `busybox-static` package).

```sh
tools/get-linux.sh                     # mainline at patches/BASE + patches
BUSYBOX=/path/to/busybox.static ./build.sh
tools/extract-dtbh.py your-current-boot.img backup/dt-4.4.img
DEV_RECOVERY=0 make -C shim
tools/mkbootimg.py --kernel shim/shim.bin --dt backup/dt-4.4.img -o out/boot-mainline.img
```

Install `out/modules/lib/modules/<version>` to `/usr/lib/modules/` on the phone.

### CPU frequency firmware

CPU clocks and voltages are set by the APM firmware, which only accepts
requests after the kernel has loaded its DVFS plugin,
`exynos8895_acpm_dvfs.fw`. The plugin is Samsung's and is not included here.
It ships (as `firmware/exynos8895_acpm_dvfs.fw.ihex`) in Samsung's kernel
source releases for the S8/S8+ (opensource.samsung.com):

```sh
tools/get-firmware.sh /path/to/samsung/kernel/source   # -> out/firmware/
```

Install it as `/usr/lib/firmware/exynos8895_acpm_dvfs.fw` (`tools/flash-ssh.sh`
does that). Without it the CPUs stay at the bootloader's clocks, about half
of their top speed.

### Video decoder firmware

The MFC firmware is `firmware/mfc_fw.bin` on the phone's VENDOR partition.
Install it as `/usr/lib/firmware/s5p-mfc-v11.fw`:

```sh
mount -o ro,noload /dev/disk/by-partlabel/VENDOR /mnt
cp /mnt/firmware/mfc_fw.bin /usr/lib/firmware/s5p-mfc-v11.fw
umount /mnt
```

### Hardware video decoding in Firefox

Firefox decodes through the system FFmpeg, but needs its V4L2 decoders to
output DRM-PRIME frames (dmabufs), which Arch's FFmpeg doesn't do.
[`tools/ffmpeg-v4l2/build.sh`](tools/ffmpeg-v4l2/build.sh) cross-compiles the
phone's FFmpeg version with LibreELEC's v4l2-drmprime patches (plus a
timestamp fix for Firefox) against a copy of the phone's libraries and the
same configure options, checks that the exports match, and with `install`
replaces only `libavcodec` on the phone (original kept in
`/root/mainline/ffmpeg-orig`):

```sh
PH="ssh root@172.16.42.1" tools/ffmpeg-v4l2/build.sh install
```

An FFmpeg update from pacman overwrites it; run the script again after one.
VP9 is decoded by Firefox's own bundled decoders, so it stays in software.

### Mesa fix for the Mali-G71 (rounded corners)

On the G71, panfrost's shader derivatives (`dFdx`/`dFdy`/`fwidth`) are
wrong: the cross-lane read they rely on returns zero there. Anything that
antialiases with `fwidth()` breaks, e.g. Firefox draws its rounded tabs and
address bar as half transparent blocks, and GTK4 too.
[`tools/mesa-g71`](tools/mesa-g71) patches Mesa to return a tiny positive
derivative, scaled to the input, on the G71 (correct shapes, hard edges;
plus a fix for the lane constant of the G72/G31 path). Zero would not do:
GTK4 builds a pixel-sized box from `fwidth()` and gets 0/0 coverage, so it
draws no text or icons. The script cross-builds a panfrost-only Mesa and installs it to
`/opt/mesa-g71`, which [`gpu-env`](rootfs/armtix-gpu-env) uses when present. Nothing in `/usr` is
replaced, so pacman updates don't break it; rebuild after a Mesa update:

```sh
PH="ssh root@172.16.42.1" tools/mesa-g71/build.sh install
```

### WiFi firmware

The WiFi firmware is Samsung's and comes from the phone's vendor partition
(`/vendor/etc/wifi`). Which files fit depends on the WiFi module; the vendor
kernel prints its choice (`dhd_bus_download_firmware: firmware path=...`).
For the SM-G955F used here it is the B0 firmware with the `r02j` NVRAM:

```sh
cd /usr/lib/firmware/brcm
cp /vendor/etc/wifi/bcmdhd_sta.bin_b0    brcmfmac4361-pcie.bin
cp /vendor/etc/wifi/nvram.txt_r02j_b0    brcmfmac4361-pcie.txt
cp /vendor/etc/wifi/bcmdhd_clm.blob      brcmfmac4361-pcie.clm_blob
```

The `_b2` firmware loads but never starts on this module.

## ARMtix TWRP zip

The easiest way to try it: `ARMtix-dream2lte-mainline-*.zip` from the
[ARMtix releases](https://github.com/proshiv85-byte/armtix-on-s8plus/releases),
flashed from TWRP. It **erases internal storage** (USERDATA), installs ARMtix
with this kernel and flashes BOOT. The zip has no Samsung blobs: its
installer ([`tools/twrp/update-binary`](tools/twrp/update-binary)) copies the
WiFi, Bluetooth, audio and video decoder firmware from the phone's VENDOR
partition and takes the CPU frequency plugin out of the Samsung kernel in
BOOT, or TWRP's kernel in RECOVERY ([`tools/twrp/kfw.c`](tools/twrp/kfw.c)
finds it through the kernel's built-in firmware table).

[`tools/make-twrp-zip.sh`](tools/make-twrp-zip.sh) builds the zip: the
kernel and boot image, the modules, and the rootfs streamed from a phone
running this kernel, sanitized with ARMtix's `rootfs_export.py` (no WiFi
passwords, SSH keys, logs or personal data; passwords reset to `armtix`;
Samsung firmware left out). The home directory is ARMtix's `rootfs/overlay`
with the mainline fixes (sway output name, brightness restore, the dusk
theme). Needs a checkout of the ARMtix project (`ARTIXP`, default
`~/work/artixp`):

```sh
tools/make-twrp-zip.sh [root@172.16.42.1]   # -> out/ARMtix-dream2lte-mainline-<date>.zip
```

## Flashing

**Back up your BOOT partition first** (`dd if=/dev/block/sda7 of=...` in TWRP).

- from TWRP: `tools/flash-twrp.sh` (adb)
- from a running Linux on the phone: `tools/flash-ssh.sh` (also installs the
  modules and the CPU frequency plugin, reboots and waits for ssh).
  `PHONE=<ip>` reaches it another way than USB (e.g. WiFi, when the phone is
  on a charger), `NOREBOOT=1` only writes BOOT. It builds the shim with
  `DEV_RECOVERY=1` unless told otherwise, so a crash or reset of the new
  kernel lands in TWRP; with `DEV_RECOVERY=0` resets reboot normally

To go back, write your old boot image to `sda7` from TWRP.

## Rootfs notes (ARMtix)

ARMtix was made for the 4.4 kernel. To run the same rootfs on both kernels:

- [`rootfs/usbnet`](rootfs/usbnet): the `usbnet` service uses the Samsung
  `android_usb` flow on 4.4 and plain configfs on mainline
- sway: on mainline the screen is the DRM output `DSI-1` instead of
  `FBDEV-fb0`; [`armtix-sway`](rootfs/armtix-sway) writes the right name to
  `~/.config/sway/output.conf`. The sway config must include it after its
  own `set $out FBDEV-fb0` (`include ~/.config/sway/output.conf`), or the
  scale and the touchscreen mapping go to a screen that doesn't exist (tiny
  UI, dead touch)
- GPU environment: [`rootfs/armtix-gpu-env`](rootfs/armtix-gpu-env)
  (`/usr/local/lib/armtix/gpu-env`, sourced by `armtix-sway`) picks the
  driver: Mesa `panfrost` on mainline (no `GALLIUM_DRIVER=llvmpipe`, no
  libhybris), libhybris on 4.4
- OpenGL 3.3: panfrost reports OpenGL 3.1 on the G71, and programs that ask
  for 3.3 fail to create a context. Of what 3.2 and 3.3 add it only lacks
  geometry shaders and timer queries, so `gpu-env` sets
  `MESA_GL_VERSION_OVERRIDE=3.3` and `MESA_GLSL_VERSION_OVERRIDE=330` (core
  and compatibility profile). Programs using geometry shaders get an error
  when they compile one. Set the two variables to `3.1` / `140` for an app
  to see the real versions
- graphical programs from SSH or a text console:
  [`rootfs/armtix-session.sh`](rootfs/armtix-session.sh) in
  `/etc/profile.d` gives login shells the running sway session's
  `WAYLAND_DISPLAY`, `DISPLAY` (Xwayland), `SWAYSOCK` and the GPU
  environment, so programs open on the phone screen without setup (root
  gets the socket's full path). Without it, GLFW programs fail with
  "Failed to detect any supported platform". One-shot `ssh phone command`
  doesn't read login scripts: `ssh -t phone 'bash -lc command'`
- PulseAudio: sinks that may be missing (the 4.4 speaker sink, cards that
  aren't plugged in) have to be optional (`.nofail`), otherwise waybar's
  volume module hangs
- [`rootfs/60-by-name.rules`](rootfs/60-by-name.rules): udev rule for the
  Android-style `/dev/block/by-name/<GPT name>` links (`BOOT`, `USERDATA`,
  `EFS`, ...) to the UFS partitions, as on the vendor kernel; the TWRP zip
  installs it to `/etc/udev/rules.d`
- [`rootfs/firefox-user.js`](rootfs/firefox-user.js): Firefox settings for
  the phone (copy to the profile as `user.js`): pinch zoom in and out with
  phone-style page layout
- Bluetooth: install `bluez bluez-utils bluez-openrc` and copy the patch
  file from the vendor partition, `/vendor/firmware/bcm4361B0_semco.hcd` (or
  `_murata`, whichever matches the `WIFI` entry in
  `/efs/FactoryApp/HwPartInform`), to `/usr/lib/firmware/brcm/BCM4347B0.hcd`.
  [`rootfs/armtix-btaddr`](rootfs/armtix-btaddr) (`/etc/init.d`, default
  runlevel, with `bluetoothd`) sets the phone's real address from EFS; the
  chip starts with a placeholder one
- USB sound cards: [`armtix-sway`](rootfs/armtix-sway) uses libudev-zero
  only on 4.4 now; with it PulseAudio's `module-udev-detect` finds no cards.
  A custom `default.pa` needs `module-udev-detect`, and a fixed
  `module-alsa-sink` must name its card (`hw:CARD=...`), not `hw:0,0`, or it
  grabs whatever card comes first
- Audio: the ABOX firmware comes from the vendor partition:
  `/vendor/firmware/calliope_{sram,dram,iva}.bin` to `/usr/lib/firmware/`,
  and `SoundBoosterParam.bin`, `dsm.bin`, `dsm_tune.bin`,
  `APBargeIn_AUDIO_SLSI.bin`, `APBiBF_AUDIO_SLSI.bin`, `AP_AUDIO_SLSI.bin`
  to `/usr/lib/firmware/abox/`. [`rootfs/armtix-audio`](rootfs/armtix-audio)
  (`/etc/init.d`) routes the codec to the headphone output on mainline
- Bluetooth audio: install `pulseaudio-bluetooth`; a custom
  `~/.config/pulse/default.pa` must load `module-bluetooth-policy`,
  `module-bluetooth-discover` and `module-switch-on-connect` itself.
  Without a sound server registering A2DP, connecting a headset fails with
  `br-connection-unknown`
- [`rootfs/init-wrapper`](rootfs/init-wrapper): bring-up helper used with
  `DEV=1` builds; collects logs and returns to TWRP if USB networking does not
  come up

## Development

`DEV=1 ./build.sh` builds with a verbose log and the init wrapper. Kernel
messages survive resets in ramoops at `0x92000000`, the same place as the
vendor kernel's pstore, so TWRP shows the last mainline log as
`/sys/fs/pstore/pmsg-ramoops-0` (`tools/getlog.sh`). `tools/i2c`, `tools/devmem`
and `tools/gpioget` are small static helpers for poking hardware on the phone.

## License

The kernel patches are GPL-2.0, like the kernel. Everything else here is
GPL-2.0 as well.
