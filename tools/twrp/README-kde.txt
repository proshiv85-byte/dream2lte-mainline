ARMtix Linux (Artix, OpenRC) for Samsung Galaxy S8+ Exynos - SM-G955F "dream2lte"
Mainline Linux kernel, KDE image: KDE Plasma (Wayland), sway,
FEX-Emu and Steam (x86 through FEX), Mali GPU with Mesa panfrost
===============================================================================

!!! Flashing this zip ERASES the phone's internal storage (USERDATA) !!!
    Back up first (TWRP -> Backup). The SD card is not touched.

Requirements
  - SM-G955F with an unlocked bootloader and TWRP.
  - VENDOR must still hold Samsung's vendor files (stock Android 9, ROMs based
    on it, or an AOSP build for dream2lte using the same blobs): the WiFi,
    Bluetooth, audio and video decoder firmware is copied from it during
    installation. The CPU frequency plugin is taken from the Samsung kernel in
    BOOT (or from TWRP's kernel). This zip contains no Samsung blobs.

Install
  1. TWRP -> Install -> select this zip -> swipe.  (takes a few minutes)
  2. TWRP -> Reboot -> System.

First boot
  - KDE Plasma starts automatically (user armtix, password armtix;
    root: armtix). Change both with `passwd` / `sudo passwd root`.
  - Desktop choice: first word of ~/.config/armtix-session
      plasma  (default)   sway
    then reboot, or `loginctl terminate-user armtix`.
  - On-screen keyboard: System Settings -> Keyboard -> Virtual Keyboard ->
    Maliit.
  - WiFi: `armtix-wifi` (Konsole) or wpa_cli (ARMtix uses wpa_supplicant +
    dhcpcd; Plasma's network applet, which needs NetworkManager, is not
    included).
  - USB cable to a Linux PC: network, phone = 172.16.42.1
    (ssh armtix@172.16.42.1).

Steam (x86, through FEX)
  1. Get an x86 root filesystem for FEX once (~1-2 GB, needs internet):
       FEXRootFSFetcher
  2. Start "Steam (FEX)" from the app list, or `steam-fex` in a terminal.
     The first start sets Steam up and downloads its client (takes a while).
  Steam and its games run as X11 (Xwayland) programs; OpenGL goes to the GPU
  through FEX's thunks.

What works
  Touch, display (brightness, screen off), GPU (panfrost), WiFi, Bluetooth,
  headphone audio, loudspeaker, hardware video decoding (also in Firefox,
  H.264/HEVC), CPU frequency scaling and idle, thermal, charging, battery,
  USB networking and USB host (OTG), microSD (~18 MB/s reads).

Known limitations
  - No calls/SMS, camera, GPS, fingerprint. Earpiece and microphones are
    silent.
  - The display has a single plane: KWin runs with a software cursor and
    without direct scanout (set in /usr/local/bin/armtix-plasma; with a
    hardware cursor the display controller hangs).
  - 3.5 GB of RAM: Plasma plus Steam is tight; Steam's shader pre-caching
    can be killed for lack of memory (turn it off in Steam's settings).

Back to Android: restore your TWRP backup (at least BOOT + DATA).
