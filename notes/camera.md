# Cameras

State 2026-11-29: the **front camera** (Samsung S5K3H1, 8 MP) works as a raw
(Bayer) camera: 3264x2448 and 1632x1224 at 30 fps through the CSIS1 MIPI
receiver and its own small write DMA, no ISP involved. libcamera's simple
pipeline with the software ISP turns that into a normal camera (`cam`,
GStreamer `libcamerasrc`, PipeWire). The rear camera is not supported (see
below).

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
  subdev (which powers it) but the simple pipeline has no autofocus, so the
  focus stays fixed. Tune it live while a camera app runs:
  `v4l2-ctl -d /dev/v4l-subdev1 -c focus_absolute=N` (0 = far end, 511 =
  close).
- Supplies from the **S2MPB02** camera PMIC on `hsi2c_25` (USI10) at 0x59:
  LDO5 1.05 V (core), LDO6 1.8 V (I/O), LDO13 2.8 V (analog), LDO16 2.8 V
  (AF). LDOn control register 0x1d+n: bit 7 enable, bits 6:0 voltage
  (LDO1-5: 600 mV + 12.5 mV steps, LDO6-18: 25 mV steps).
- The sensor has an output switch, register 0x3092: 0 = straight to the AP,
  1 = through the 73C3 companion chip. The vendor full-resolution table
  sets 1; the driver always writes 0.
- Rear camera (S5K2L2 or IMX333 + OIS, 12 MP dual pixel) goes through the
  **73C3 companion** (preprocessor), which needs its firmware over SPI and
  its own setup. Not attempted.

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

## Kernel pieces

- `drivers/media/i2c/ak7375.c`: AK7372 entry (fixed power-up focus).
- `drivers/regulator/s2mpb02-regulator.c`: S2MPB02 LDOs (new).
- `drivers/media/i2c/s5k3h1.c`: sensor driver (CCI, s5k3m5 style), modes
  3264x2448 (link 736.65 MHz) and 1632x1224 (2x2 binned/scaled, link 359.65
  MHz) from the vendor tables, exposure (0x0202), analogue gain (0x0204,
  32 = 1x, 32..512), digital gain, vblank, test patterns, flips (0x0101).
  Native Bayer order GRBG.
- `drivers/media/platform/samsung/exynos8895-csis/`: CSIS + D-PHY + DMA as a
  media controller centric capture device (`exynos8895-csis`, video node
  linked to the sensor subdev). Only CSIS1 is described (the variant data
  has the PHY isolation/reset bits).

## User space

- libcamera 0.7.2 with three small additions (patch in
  [`tools/libcamera/`](../tools/libcamera)): `exynos8895-csis` in the simple
  pipeline's device list (with the software ISP), a camera sensor helper
  for `s5k3h1` (black level 64, gain = code / 32) and its sensor properties
  (1.12 µm pixels, test pattern modes). Built natively on the phone.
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

- Real autofocus (libcamera's simple pipeline/soft IPA have none; a
  contrast AF algorithm would be needed), the EEPROM calibration data
- Rear camera through the 73C3 companion
- Power: the PHY and CSIS are only on while streaming, but the CAM power
  domain stays on all the time (not modelled, like MFC/GPU)
