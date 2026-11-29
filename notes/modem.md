# Modem (Shannon CP)

State 2026-11-28: the CP boots on mainline, registers on LTE, and mobile data
works on `rmnet0` (13.5 Mbit/s down, ~1 Mbit/s up on my indoor test, ping
15–30 ms). AT commands work. SMS, voice calls (needs the CP↔ABOX audio
path), PIN entry, IMS/VoLTE and suspend with the CP up are untested or
missing.

## Pieces

- **Kernel**: `drivers/misc/samsung-shannon.c` (`CONFIG_SAMSUNG_SHANNON_MODEM`),
  node `modem@15b40000` in `exynos8895.dtsi`, enabled in the board DT with
  the `modem_if@f4c00000` carve-out and the HW-revision straps. It does what
  Samsung's `modem_v1` + `mcu_ipc` + `pmu-cp` drivers do, with the same user
  space ABI:
  - CP power through the secure monitor (`SMC 0x82000700` READ/WRITE_CTRL on
    CP_CTRL_S/NS) and the PMU reset sequencer
  - the AP↔CP mailbox (MCU_IPC at 0x15b40000, SPI 97)
  - `/dev/umts_boot0` with the vendor ioctls (XMIT_BOOT, SECURITY_REQ,
    MODEM_ON, BOOT_ON/OFF, DL_START, STATUS, ...) so Samsung's `cbd` boots
    the CP
  - the SBD ring buffers in the IPC region (same layout as the vendor
    driver, 8 link channels), the legacy boot queue, the zerocopy DL ring of
    the packet data channel (the CP always uses it as zerocopy: each DL slot
    holds a u64 offset into the ZMB area)
  - character devices `umts_ipc0/1` (Samsung IPC), `umts_rfs0` (RFS),
    `umts_router` (AT), `umts_csd`, `umts_dm0`, `umts_ramdump0` and raw-IP
    netdevs `rmnet0..7`
  - debugfs `shannon/rings` (ring pointers), module parameter `dump_rx`
- **User space** ([`tools/modem/`](../tools/modem)):
  - `setup.sh` (once, on the phone): bionic chroot `/root/modem/cbdroot`
    with Samsung's `cbd` from the phone's VENDOR partition, the bootstrap
    linker/libc and liblog/libcutils/libc++/libbase from SYSTEM, and a copy
    of EFS (the CP's NV lives in `efs/nv_data.bin`; the real EFS is only
    mounted read-only)
  - `modem-up.sh`: loads the module, starts `shannond.py`, runs `cbd`, turns
    the radio on, sets the APN (`APN=internet` default) and brings up the
    data call; `rmnet0` gets the address, DNS servers go to
    `/run/shannon-rmnet0.dns`
  - `shannond.py`: owns ipc0/rfs0/router, answers the CP's NV reads/writes,
    logs all IPC to `/root/modem/shannond.log`; `shc` talks to it
    (`shc "at AT+CSQ" status "pdp up 1"`)
  - routing is left alone: use `ping -I rmnet0`, `curl --interface rmnet0`,
    or add a default route via `rmnet0` yourself

## Boot sequence (what cbd does, strace + driver log)

1. reads the TOC of RADIO (`sda10`): BOOT → CP 0x40000000 (= AP 0xf4c00000),
   MAIN → +0x10000, VSS → +0x7a00000, NV (`/efs/nv_data.bin`) → +0x5900000
2. `SECURITY_REQ` mode 2 (re-init), `XMIT_BOOT` for each part,
   `SECURITY_REQ` mode 0 with the BOOT and MAIN sizes: the secure world
   checks the signatures and opens the memory to the CP (returns 0)
3. `MODEM_ON` (mailbox status words, PMU power-up), `BOOT_ON` (waits for
   the CP status bits), `DL_START` (boot magic), `BOOT_OFF` (waits for
   PHONE_START)
4. the CP sends `INIT_START`: the AP builds the SBD descriptors and answers
   `PIF_INIT_DONE`; then `PHONE_START` every 100 ms until `INIT_END`, which
   goes out once `umts_ipc0` and `umts_rfs0` are both open
5. cbd keeps `umts_boot0` open to watch for crashes

## Protocols

- **IPC** (`umts_ipc0`): Samsung IPC as in libsamsung-ipc: header
  `{u16 len, u8 mseq, u8 aseq, u8 group, u8 index, u8 type}`; requests EXEC 1
  / GET 2 / SET 3, answers RESP 2 / NOTI 3; generic response `0x8001` =
  `{group, index, type, u16 code}` (0x8000 = OK). Layouts below are from
  libsec-ril's `IpcProtocol41*::IpcTx*`:
  - `01 07` PHONE_STATE EXEC `{u16 0x0202 normal | 0x0001 LPM}`
  - `0d 1d` mobile data setting SET `{on, roaming}`
  - `0d 01` define PDP context SET (134 B): `{1, cid, type 2=IPv4, apn[101], 0[23]}`
  - `0d 14` LTE attach profile SET (337 B): `{1, id, type, apn[101], 0[23],
    user[100], password[100], auth, roaming type 2, 0}`; without it the LTE
    attach never completes (`+CEREG: 2,2`)
  - `0d 04` PDP context SET (248 B): `{state 1=up 0=down, cid, u32 auth flags,
    user[100], password[100], ...}`
  - `0d 09` NOTI IP configuration: `{cid, ?, ?, ip[4], dns1[4], dns2[4], ...}`;
    data for cid N then flows on PS channel 9+N (`rmnet(N-1)`)
  - `05 01` NOTI SIM status (0x80 no card, 0x82 init done, 0x83 phonebook done)
- **RFS** (`umts_rfs0`): `{u32 len, u8 cmd, u8 id}`, a byte stream (frames are
  split over several reads). cmd 1 NV read `{off, len}` → `{1, off, len, data}`,
  2 NV write `{off, len, data}` → `{1, off, len}`, 0x11 open file
  `{flags, len, path}` → `{fd, errno}` (the CP asks for `CP_AUDIO_SLSI.bin`
  and an ID `\x01`, OMC data under `/vendor/etc`; answered ENOENT for now),
  3 read, 4 write, 5 lseek, 6 close, 7 put, 8 get, 9 rename, 0x0a file info,
  0x0b delete, 0x0c mkdir, 0x13 file info by handle, 0x14 create, 0x15 NV
  write all, 0x16 NV buffer start/end, 0x17 NV restore (from
  `Nv::ProcessRfsMessage`'s jump table)
- **AT** (`umts_router`): 3GPP AT commands (`ATI`, `+CGSN`, `+CPIN?`,
  `+CFUN`, `+COPS`, `+CREG`/`+CEREG`, `+CGDCONT`, `+CGACT`, `+CGPADDR`, ...).
  `AT+CFUN=1` only sticks after the IPC phone state is "normal" and the SIM
  is ready; contexts brought up with `AT+CGACT` are not routed to `rmnet`
  (activate through IPC `0d 04` instead)

## Next

- replace `cbd` with an own loader (the sequence above is all it does), so
  no Android binaries are needed
- serve the RFS file requests (OMC/audio data), write NV back to EFS safely
  (and `nv_data.bin.md5`)
- a tty for the AT channel and a ModemManager/oFono backend, or a small RIL
  for SMS and calls; the CP↔ABOX audio path for voice
- CP crash handling (CRASH_EXIT, watchdog), suspend with the CP running
  (wakelock/status bits), DT binding and cleanup for upstream
