# Android on mainline: status and next steps (2026-11-23)

Where the AOSP 17 test boot stands, to continue later. Details of every fix: README.md
("Fixes 2026-11-23"). Uncommitted changes in android/ (build.sh, install.sh,
kernel.fragment, init/*).

## Phone state at the end of the session

- SYSTEM/VENDOR: AOSP 17 ROM (`../aosp17-dream2lte-20261002-1421.zip`), flashed 2026-11-23
  over the One UI 6 port (that zip is on the web server / `../oneui6/release`).
- BOOT: `out/android/boot-android.img` (mainline 7.3 + android/kernel.fragment, DEV_RECOVERY=1:
  a plain `adb reboot` lands in TWRP, use `adb shell reboot normal`).
- /metadata/mainline: init.rc, gfx libs, modules, Wi-Fi firmware, postboot.sh,
  display_settings.xml, vendor-manifest.xml (install.sh writes all of it).
- USERDATA untouched (still the One UI 6 data); /data is a tmpfs.
- SYSTEM partition is the repartitioned 12 GiB one (`../oneui6`, gptresize).
- Back to stock AOSP 17 on 4.4: flash the zip's boot.img to BOOT.

## Measured now (simulated input over adb)

| | start of session | now |
|---|---|---|
| Launcher scroll jank | 46.7% (median 21 ms) | 5.3% (median 11 ms) |
| App open/close (icon + Home): SF missed frames | ~15% | ~1% (8 of 843) |
| App open/close: launcher jank | 12.5% | 3.3% (median 10, p90 14 ms) |
| Boot to boot_completed | ~150 s | ~110 s |
| Restart loops / ANRs | camera, lhd, RIL, phone | none |
| Wi-Fi | no | scans 2.4/5 GHz (connect untested) |

User verdict: "much better, but still not how it was on 4.4".

## Next steps (in the order I'd do them)

1. **Display path latency.** SF still reports one-vsync-late presents (`sfPredictionErrors
   16ms=13` per 8 transitions) and many `appBufferStuffing` frames: frames reach the panel
   a refresh later than SF expects. Look at when exynosdrm/DECON (command-mode panel)
   signals the atomic-commit out-fence and the vblank event vs the TE, and at
   drm_hwcomposer's present fence. This is the most likely gap to the 4.4 feel.
2. **Hardware composition.** Every frame is GPU-composed (`clientCompositionFrames` =
   all): drm_hwcomposer gets only one plane. Exposing DECON's other windows as DRM planes
   would take most of SurfaceFlinger's GPU work away.
3. **SF/vsync tuning** (cheap to try): `debug.sf.late.sf.duration` / `late.app.duration`,
   `debug.sf.use_phase_offsets_as_durations` (read at SF start: restart the framework).
4. **CPU input/launch boost**: the Pixel power HAL's boost nodes don't exist on mainline;
   a uclamp/schedutil boost on touch could help first-frame latency.
5. **Persistent /data** (every boot is a first boot: no saved Wi-Fi, recompiles in
   postboot.sh, cold JIT): needs a partition; USERDATA holds One UI 6 data (user's call).
6. **Audio**: load the ABOX/CS47L93/MAX98506 modules (`SND_SOC=m`) + Calliope firmware;
   the vendor audio HAL expects the 4.4 card, so a tinyalsa HAL matched to the mainline
   card (mixer `Output` = Headphones/Speaker) is needed.
7. Bluetooth (BCM4361 on UART1: hci_uart vs the vendor UART HAL), NFC (HAL crashes once),
   suspend (panics; a wakelock is held), 32-bit graphics libs, GPU DVFS tuning.

## Measuring

    adb shell 'svc power stayon true; wm dismiss-keyguard'
    # icon taps at 1080x2220: Phone (123,1941), Messages (330,1941)
    dumpsys gfxinfo com.android.launcher3 reset; dumpsys SurfaceFlinger --timestats -clear -enable
    ... interact ...
    dumpsys SurfaceFlinger --timestats -dump | grep -E '^(missedFrames|totalFrames|jankyFrames|sf.*JankyFrames|app.*JankyFrames) '
    dumpsys gfxinfo com.android.launcher3 | grep -E 'Janky|percentile'
