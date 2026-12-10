# Cameras

State 2026-12-09: both cameras work as raw (Bayer) cameras through the CSIS
MIPI receivers and their own small write DMA, no ISP involved. libcamera's
simple pipeline with the software ISP turns them into normal cameras (`cam`,
`qcam`, GStreamer `libcamerasrc`, PipeWire):

- **front**: Samsung S5K3H1, 8 MP, 3264x2448 and 1632x1224 at 30 fps (CSIS1)
- **rear**: Samsung S5K2L2, 12 MP dual pixel, behind the 73C3 companion
  chip, 2016x1512 at 30 fps (CSIS0), see [Rear camera](#rear-camera)

## Hardware

- Front camera: S5K3H1 (chip ID 0x3081, rev 0xa3), 2 MIPI lanes to
  **CSIS1** (0x12cb0000, SPI 266), I2C on `hsi2c_27` (USI11) at 0x35,
  MCLK1 26 MHz (CMU_TOP `CIS_CLK1` from OSCCLK, pin gpk0-1 function 2),
  reset gpc0-3 (active low). Autofocus actuator (AK7372 VCM, product ID
  0x0c at reg 0x03) and an EEPROM sit on `hsi2c_28` (0x0c, 0x51).
- AK7372: same registers as the AK7345 (9-bit position in regs 0x00/0x01,
  mode reg 0x02: 0x40 standby at reset, 0 active). In standby the lens
  floats at an end stop and everything is blurry. A sweep showed position
  ~256 sharp at room distance, 0 and 511 (the ends) blurry. Mainline
  `ak7375` driver + an `asahi-kasei,ak7372` entry with a power-up position
  of 300; the sensor node's `lens-focus` links it, libcamera opens the lens
  subdev (which powers it) and the contrast autofocus (see
  [User space](#user-space)) moves it. Manual tuning while a camera app
  runs: `v4l2-ctl -d /dev/v4l-subdevN -c focus_absolute=N`.
- Supplies from the **S2MPB02** camera PMIC on `hsi2c_25` (USI10) at 0x59:
  LDO5 1.05 V (core), LDO6 1.8 V (I/O), LDO13 2.8 V (analog), LDO16 2.8 V
  (AF). LDOn control register 0x1d+n: bit 7 enable, bits 6:0 voltage
  (LDO1-5: 600 mV + 12.5 mV steps, LDO6-18: 25 mV steps).
  BUCK1 (0x0b) and the buck-boost (0x0f), enable bits 7:6 = 11, feed the
  LDOs. They must be on: an AOSP 17 kernel left them at 0x58 (off), the
  chip keeps that over warm resets, and then neither camera answered (front
  NACK, companion id 0) although the LDO enable bits were set. The driver
  now registers them and the DT keeps them always on.
- The sensor has an output switch, register 0x3092: 0 = straight to the AP,
  1 = through the 73C3 companion chip. The vendor full-resolution table
  sets 1; the driver always writes 0.
- Rear camera (S5K2L2 or IMX333 + OIS, 12 MP dual pixel) goes through the
  **73C3 companion** (preprocessor), see [Rear camera](#rear-camera).

## CSIS v5.0 notes (what it took)

- The camera power domains and CMU_CAM clocks are left on by the
  bootloader, all CMU_CAM gates in hardware auto-gating mode, the SysMMU
  (0x12d10000) in bypass: buffers must be below 4 GiB (32-bit DMA
  addresses), CMA is.
- **CAM bus clock**: at boot `dout_cmu_cam_bus` is 533 MHz / 16 = 33 MHz,
  too slow for the DMA: the image FIFO overflows (`INT_SRC0` bit 4) on
  every frame and the DMA aborts. The vendor driver sets the camera DVFS
  through the APM (PM QoS); here the CSIS node takes the ACPM clocks
  `intcam` / `cam` and sets the vendor front-preview levels (670000 /
  650000) while streaming. The APM then switches CAM_BUS to div 2 of a PLL.
- **Common DMA reset**: after a stream was stopped the DMA stays "aborted"
  (`DMA0_ACT_CTRL` bit 16) and the next stream overflows. Resetting the
  CSISx4 common DMA block (0x12ce0008 bit 0) before each start fixes it.
  That reset also clears the per-CSIS DMA registers, so it has to come first.
- DMA programming as in the vendor driver: on each frame start interrupt
  write the next buffer address into all 8 address slots and enable the DMA;
  the values are shadowed and used for the next frame. The DMA frame end
  interrupt completes it.
- **Packet storage mode** stores the CSI-2 payload unchanged, i.e. MIPI
  packed RAW10 (`V4L2_PIX_FMT_SGRBG10P`); lines start every 16 bytes
  (`ALIGN(width * 5 / 4, 16)`, as the vendor). The "legacy" mode with PACK12
  writes a 12-bit packing that no V4L2 format matches.
- The sensor sends 4 lines of CCS embedded data (DT 0x12) before the image;
  in packet mode they would land in the buffer (and push the image 4 lines
  past its end). Interleave mode "by data type" (`CMN_CTRL` bits 11:10 = 1)
  with channel 0 = RAW10 and channel 2 = embedded data (its DMA off) keeps
  them out, as the vendor driver does.
- D-PHY: PMU isolation 0x16480730 bit 0, reset SYSREG_CAM 0x12c21050 bit 2,
  vendor tuning values for the "B" slave PHY, settle 7 (720 Mbps) / 15
  (1.47 Gbps), deskew enable set (calibration only above 1.5 Gbps).
- The vendor fimc-is OTF path (CSIS -> BNS/3AA via the SYSREG_CAM glue
  muxes) is not needed for DMA capture; `CAM_USER_CON1` stays at its reset
  value.

## Rear camera

- This unit: **S5K2L2** (chip ID 0x20c2, rev 0xa3) at 0x2d and the **73C3
  companion** (ID 0x73c3) at 0x3d, both on `hsi2c_1`; AK7371 AF (0x0c) and
  OIS (0x24) on `hsi2c_2`. Sensor MCLK0, companion MCLK2;
  resets: sensor gpc0-4, companion gpc1-1, OIS gpe6-0 (active low). All
  rails from the S2MPB02 (LDO1-4, 7-9, 11, 12, 14, 15, 17 and BUCK2).
- Path: sensor -> companion -> **CSIS0** (0x12ca0000, CSIS v5), 4 lanes at
  2145 Mbps. The companion sends the image on VC0 RAW10 and statistics on
  VC1 (RAW10) and VC0 (user data 0x30): CSIS0 interleaves by VC + DT.
- Companion bring-up as the vendor kernel (CONFIG_USE_DIRECT_IS_CONTROL):
  firmware `companion_fw_2l2_3h1.bin` (from VENDOR, in /usr/lib/firmware)
  over `spi_1` in 28-byte chunks (longer SPI transfers time out), ARM
  reset + go, then **0x0044 = 0** ("no M2M calibration data" - without it
  the firmware streams but never takes a frame), the master setfile writes
  (0x6800 = 0, 0x0008 = 1, over SPI), then config index (7 = 2016x1512,
  matching the sensor's mode 7 of setB), WDR/PDAF/AF statistics off,
  change config, stream enable. The companion frame counter (0x0050)
  counts the frames it takes.
- Power: the sensor and the companion share `hsi2c_1` and each needs the
  other powered: an unpowered sensor holds the bus down (companion chip ID
  reads 0), and the sensor does not answer while the companion is off or in
  reset. The companion driver also holds the sensor's three main rails;
  the sensor driver keeps the companion (the far end of its endpoint)
  runtime-resumed while it is on, and defers its probe until the companion
  is bound.
- **HSI2C FIFO**: the sensor tables use 514-byte burst writes. Mainline
  `i2c-exynos5` gave the Exynos8895 HSI2C a 64-byte FIFO; the real one (as
  the vendor driver uses it) takes 16, longer writes overfill it and time
  out. Fixed to 16 (affects every HSI2C bus, only costs interrupts).
- **CSIS0 storage**: packet storage on CSIS v5 keeps only one pixel in four
  (one byte of every 5-byte RAW10 group). The vendor uses legacy storage
  with PACK12, which packs 10-bit pixels into 12 bits (no V4L2 format).
  Legacy storage without PACK12 writes one pixel per 16 bits, i.e.
  `V4L2_PIX_FMT_SGRBG10` (stride `ALIGN(width * 2, 16)`), which libcamera's
  soft ISP reads. Bayer order GRBG. The companion has already subtracted
  the black level (pixel values go down to 0).
- DVFS: CSIS0 sets the camera levels 690000 / 690000 while streaming (the
  front levels give a FIFO error on every frame at 4 x 2145 Mbps).
- **AF/OIS bus**: `hsi2c_2` only works while the camera module is powered
  (an unpowered OIS controller holds it down: every address times out).
  The lens (AK7371, 9 bits, `ak7375` driver) is a runtime PM consumer of
  the sensor (device link from `lens-focus`); position 0 = infinity end,
  ~100 room distance, 511 = close. The OIS controller (Rumba S4 MCU,
  16-bit registers) has no driver of its own: the sensor driver starts it
  at stream on as the vendor does (calibration "user data" load 0x000f /
  0x0010 / 0x000e, wait 0x000e = 0x14, 0x0039 = 1, fade 0x0238 / 0x023a,
  mode 0x0002 = 0 still / 5 centering, 0x0000 = 1 start) and stops it at
  stream off; `image_stabilization` control on the sensor subdev.
- **Full resolution** (4032x3024, sensor mode 0 = 8064x3024 dual-pixel
  readout, companion config 0) streams. The vendor mode table turns the
  sensor's staggered WDR on (0x021e = 0x0100), which made one green site
  of each 2x2 ~1/12 of the other (it takes the long exposure, 0x0226, left
  at its default); the vendor driver rewrites 0x021e on every exposure
  change. Off in the table, the greens match.
- **Module flash** (F-ROM): 4 MB SPI NOR on spi_0 (`/dev/mtd0`), powered by
  gpe7-7 from the camera I/O rail; answers only while the sensor is powered
  (`echo on > /sys/bus/i2c/devices/0-002d/power/control`). Reading it needed
  spi-s3c64xx fixes (Exynos8895 FIFO level masks, polling instead of the
  RX-ready interrupt, a clamped PIO copy: the old code overran the buffer
  and crashed the kernel). Header "F12LLJA00VM". Loading its calibration
  into the companion (LSC grid 0xcd020, PDAF shading 0xccbdc, grasTuning
  words, 0x0044 = 1; vendor fimc-is-companion_c3.c) was tried: no visible
  change in shading, half the signal, so it is not done.
- Brightness check: companion bypass (`api_debug_out` 0x003a = 0x99) passes
  the sensor data through (black level 64 then included).
- Video node: the CSIS0 node; `media-ctl -p` on the graph with
  `s5c73c3` finds it (the numbering depends on probe order).

      V=$(for m in /dev/media*; do media-ctl -d $m -p | grep -q s5c73c3 && media-ctl -d $m -e exynos8895-csis; done)
      v4l2-ctl -d $V -v width=2016,height=1512,pixelformat=BA10 \
          --stream-mmap --stream-skip=10 --stream-count=1 --stream-to=frame.raw

## Kernel pieces

- `drivers/media/i2c/ak7375.c`: AK7372 (front) and AK7371 (rear) entries.
- `drivers/regulator/s2mpb02-regulator.c`: S2MPB02 LDOs, BUCK2, and
  BUCK1/buck-boost as always-on switches (new).
- The companion's chip id read can return 0 early in boot (around the
  ACPM plugin load): the probe retries, then defers.
- `drivers/media/i2c/s5k3h1.c`: sensor driver (CCI, s5k3m5 style), modes
  3264x2448 (link 736.65 MHz) and 1632x1224 (2x2 binned/scaled, link 359.65
  MHz) from the vendor tables, exposure (0x0202), analogue gain (0x0204,
  32 = 1x, 32..512), digital gain, vblank, test patterns, flips (0x0101).
  Native Bayer order GRBG.
- `drivers/media/platform/samsung/exynos8895-csis/`: CSIS + D-PHY + DMA as a
  media controller centric capture device (`exynos8895-csis`, video node
  linked to the sensor subdev). CSIS0 and CSIS1 variants (PHY isolation and
  reset bits, interleave mode, storage mode, DVFS levels).
- `drivers/media/i2c/s5k2l2.c`: rear sensor driver (vendor setB tables),
  exposure, analogue gain (32 = 1x, 32..512), vblank, lens device link,
  OIS start/stop and `image_stabilization`.
- `drivers/media/spi/s5c73c3.c`: the 73C3 companion as a bridge subdev
  between the sensor and CSIS0 (firmware over SPI, registers over I2C).
- `drivers/i2c/busses/i2c-exynos5.c`: Exynos8895 HSI2C FIFO depth 16.

## User space

- libcamera 0.7.2 with three small additions (patch in
  [`tools/libcamera/`](../tools/libcamera)): `exynos8895-csis` in the simple
  pipeline's device list (with the software ISP), a camera sensor helper
  for `s5k3h1` (black level 64, gain = code / 32) and `s5k2l2` (black
  level 0, behind the companion; gain = code / 32), and their sensor
  properties (1.12 / 1.4 µm pixels). Built natively on the phone
  (`QCAM=enabled` also builds the `qcam` viewer).
- Second patch: **contrast autofocus** in the soft IPA (`Af` algorithm,
  enabled by the `s5k2l2.yaml` / `s5k3h1.yaml` tuning files): the soft ISP
  statistics gain a focus measure (differences of 4-sample green blocks in
  the centre, minus 0.35 x the Gr/Gb difference as a noise estimate); the
  IPA waits for a steady exposure, sweeps the lens coarse (48) then fine
  (12) and parks at the peak (or at `defaultPosition` if the curve is
  flat), and sweeps again when the scene changes (AfMode continuous by
  default, auto + AfTrigger, manual). A new IPA signal carries the lens
  position to the simple pipeline, which sets it on the sensor's lens.
  Also fixes the GPU debayer's statistics window, which lost its x/y
  offset: with a cropped output, AGC/AWB metered the top left corner.
- Third patch: **low light, colour, speed, defect pixels**. At 30 fps both
  sensors run out of exposure and analogue gain (16x) in an evening room,
  which looked dim next to the vendor ISP. The AGC now lengthens the frame
  through VBLANK (a delayed control the pipeline writes first) up to twice
  the nominal frame time (15 fps), then adds up to 4x digital gain in the
  debayering. It used to take >10 s to adapt: statistics only every 4th
  frame, small proportional steps, and qcam streamed full resolution (the
  default for every role) at 7.5 fps. Now statistics every 2nd frame (the
  sensors' control delay), steps up to 2x / 0.5x per update, and viewfinder
  / video streams default to the binned modes (<= ~4 MP): min to max gain in
  ~40 frames. Defect pixels (the front sensor has a few dozen hot ones at
  high gain; its own 0x0B06 single defect correction does nothing) are found
  by scanning one band of rows per frame for samples well above their four
  same colour neighbours, three scans in a row, and replaced in the raw
  buffer on the CPU before the GPU reads it (`LIBCAMERA_NO_DPC=1` disables).
  Capture buffers are cached (V4L2_MEMORY_FLAG_NON_COHERENT, allowed by the
  CSIS driver). Generic colour correction matrices in the tuning files (no
  colour chart yet: rows sum to 1). Fourth patch: highlights fade to
  white instead of clipping per channel (no green halo around lights).
  No noise reduction or lens shading
  correction yet. Loading the rear module's calibration into the companion
  did not fix colour or shading.
- dma-buf heaps (`/dev/dma_heap/*`) for the software ISP: kernel config +
  udev rule [`rootfs/70-dma-heap.rules`](../rootfs/70-dma-heap.rules)
  (group `video`).
- Raw capture without libcamera:

      media-ctl -d /dev/media0 -V '"s5k3h1 3-0035":0[fmt:SGRBG10_1X10/1632x1224]'
      v4l2-ctl -d /dev/v4l-subdev0 -c analogue_gain=128
      v4l2-ctl -d /dev/videoN --set-fmt-video=width=1632,height=1224,pixelformat=pgAA \
          --stream-mmap=4 --stream-skip=10 --stream-count=1 --stream-to=frame.raw

  (the video node number depends on probe order: the MFC registers two
  nodes too).

## Next

- **Rear image regression with patch 0003 (open, 2026-12-09)**: front looks
  good, rear got worse in exposure and colour. User's test: RGB PC fans
  glowing ~#c99999 show as white blobs with a green halo. Suspects, in
  order:
  1. AGC overshoot/pumping: the companion adds latency, so the rear's real
     control delay is probably >2 frames (camera_sensor_properties says 2),
     and the new big steps (0.5 gain, 2x/0.5x per update, stats every 2nd
     frame) oscillate. Measure the delay (step exposure, watch frame mean),
     set s5k2l2 exposure/gain/vblank delays to match, or use smaller steps
     per sensor (tuning file option).
  2. Highlight handling in the shader: AWB gains clamp each channel at 1,
     then the CCM mixes clipped channels -> clipped light sources go white
     and their edges get colour fringes (green: G is unclamped longest).
     Fix: desaturate towards white as any channel nears clipping, or clamp
     after the CCM only.
  3. Mean-based AGC (MSV target 2.5) overexposes scenes with bright
     sources; the vendor ISP protects highlights. Add a highlight limit
     (e.g. top 1-2 % of the histogram below saturation).
  4. The rear's colour matrix is the generic one, shared with the front;
     the companion may already apply its own colour processing/gains.
  Compare with `LIBCAMERA_NO_DPC=1` and with patch 0003 reverted to see
  which part regressed.
  Update: a capture of the PC (`/tmp/pc.ppm` era) showed 66 ms, 16x, 1.5x
  digital gain with the fans clipped: suspect 3 confirmed as the main
  cause (0003 raised the exposure ceiling). Highlight protection added to
  the AGC (>1 % near clipping: no brightening, >4 %: darken) but NOT yet
  verified: the next capture was black (phone moved). User then confirmed
  "much better", but the green fringe around bright lights remains: next is
  suspect 2 (shader: AWB gains clamp each channel at 1, then the CCM mixes
  clipped channels; desaturate towards white near clipping or clamp after
  the CCM only).
  Fixed 2026-12-10 with patch 0004 (highlight desaturation in the GPU
  debayer shaders: fade to white once a channel passes 0.85 after the
  gains); user confirmed the halo is gone. Still poor (user): autofocus
  and how fast/well exposure adapts to light.
  Patch 0005 (2026-12-10): AGC on total exposure with a continuous
  top-10 % highlight limit, dead band, partial steps and a one-period
  hold-off after each change (no more swinging, the room no longer goes
  dark around a lamp); AF hill-climbs from the current lens position
  (user: "MUCH better"). Open: in the dark, grey-world AWB gave R/B
  gains < 1 under the pink PC fans -> whole picture green and clipped
  lights green (the halo comes back when exposure/AWB go wrong).
  Patch 0006 (2026-12-10): AWB sums only unclipped pixels (clipped ones
  read neutral and pulled the gains to 1) and R/B gains >= 1. Same PC
  scene, lights off: gains 0.92/0.92 -> 1.51/1.13, fans pinkish white,
  no green ring; the darkest shadows still lean slightly green (22,28,26).

- **Exposure still not right (open, user 2026-12-10, "still bad")**.
  No swinging since 0005, but the user is not happy with the result.
  Ideas for next time:
  - Get specifics first: too dark / too bright / slow, which scenes.
    Capture frames + `IPASoftExposure:DEBUG` (`cam -c 1 ... --file`;
    ignore the bogus `...-065511.ppm` file cam writes at the end).
  - The target is the MSV of a 5-bin histogram of *linear* Y (optimum
    2.5): it has no notion of the gamma/contrast applied later; a
    mid-grey target in linear light (~0.18 after black level) is the
    usual choice (RPi: weighted mean Y target ~0.16 + quantile limits).
  - The top-10 % highlight limit (0.9 of range) may darken scenes with
    big bright areas too much; RPi's "normal" mode only has a lower
    bound (top 2 % >= 0.5) and lets lights clip.
  - Centre-weighted metering (the vendor ISP meters the centre).
  - Measure the rear's real control delay (step exposure, watch the
    frame mean) instead of the hold-off guess.

- Rear camera: verifying OIS on a moving phone, the companion's AF/WDR
  features; front camera EEPROM calibration
- Power: the PHY and CSIS are only on while streaming, but the CAM power
  domain stays on all the time (not modelled, like MFC/GPU)
