# bf-lua — Betaflight tool for EdgeTX radios

EdgeTX Lua tools for Betaflight that talk over **MSP over CRSF telemetry**
(ELRS / Crossfire), so you can do field work from the radio without a computer.

> **IMPORTANT — telemetry must be ON in Betaflight.**
> All tools (the `bf_tools.lua` launcher and the scripts it launches from
> `SCRIPTS/TOOLS/BFTOOLS/` (`bf_probe.lua`, `bf_modes.lua`) and
> `SCRIPTS/TOOLS/WTSHTF/` (`bf_blackbox.lua`, `bf_idle.lua`))
> need `FEATURE_TELEMETRY` enabled in Betaflight
> (Configurator: **Receiver** tab → **Telemetry** ON; CLI:
> `feature TELEMETRY`). If telemetry is switched OFF, **none of the scripts
> work**: Betaflight does not handle MSP-over-CRSF requests. Phone-only
> (no computer)? See [docs/TELEMETRY.md](docs/TELEMETRY.md) — Serial USB
> Terminal + CLI macros.

One Tools entry — **BF-Tools** (`bf_tools.lua`) — that opens a menu:
`Probe` → `BFTOOLS/bf_probe.lua`, `Modes` → `BFTOOLS/bf_modes.lua`, and
`WTSHTF` → emergency submenu (`Motor idle`, `Blackbox` from
`SCRIPTS/TOOLS/WTSHTF/`):

### `bf_probe.lua` — 3 pages (BF-Tools → Probe) (PAGE> cycles 1 → 2 → 3 → 1)

- **Page 1 — INFO** (read-only): API version, FC variant/version, motor count,
  motor protocol (DShot150/300/600 ...), bidirectional DShot, feature mask,
  mode-range count, CLI setting info (`0x3011`).
- **Page 2 — MOTOR**: spin motors individually or all (1050–1200, 3 s watchdog,
  auto-zero), DShot beep (identify motor), **motor direction** (DShot cmd 7/8
  + save), live RPM / error % / temperature (bidirectional DShot).
- **Page 3 — MAP**: shows the mixer (QUADX / QUADX1234) with the expected motor
  layout and the current `motor_output_reordering`; a wizard spins M1..M4 one
  at a time, you pick the corner each motor is spinning at (FL/FR/RL/RR), and
  it writes the corrected `MSP2_SET_MOTOR_OUTPUT_REORDERING` (0x3002) + EEPROM
  save. This is the "Reorder motors" wizard from Betaflight Configurator,
  done from the radio.
Page keys (`PAGE>` / `PAGE<`) cycle pages 1 → 2 → 3 → 1; `EXIT` on page
2/3 zeroes the motors and returns to page 1; `EXIT` on page 1 quits the
script (`long EXIT` always force-quits).

### `bf_modes.lua` — MODES editor (BF-Tools → Modes)
Lists the FC's mode-range slots (ARMED, ANGLE, HORIZON, BEEPER, PREARM,
CRASHFLIP, USER1..4, GPS RESCUE ...) with AUX channel and step range; a wizard
lets you pick a slot, pick the mode (names read from the FC), capture the
switch by moving it on the radio, and writes `MSP_SET_MODE_RANGE` (35) + EEPROM.
See [docs/MODES.md](docs/MODES.md) for how mode ranges and the capture work.

### `bf_tools.lua` — BF-Tools launcher (the single Tools entry)
EdgeTX's Tools menu scans only the top level of `SCRIPTS/TOOLS/` (subfolders
are skipped by the firmware). So all tools live in subfolders and one visible
**BF-Tools** entry (`bf_tools.lua`, label from `TNS|BF-Tools|TNE`) opens a
menu:
- **Probe** → `BFTOOLS/bf_probe.lua` (info / motor test / map wizard)
- **Modes** → `BFTOOLS/bf_modes.lua` (mode ranges editor)
- **WTSHTF** → emergency submenu (**last entry**):
  - **Motor idle** → `WTSHTF/bf_idle.lua` (motor idle scan / save / restore)
  - **Blackbox** → `WTSHTF/bf_blackbox.lua` (blackbox status / erase / USB MSC)

Dial (`EVT_VIRTUAL_NEXT` / `PREV`) selects, `ENTER` runs the selected tool (or
opens the WTSHTF submenu), `EXIT` inside a tool returns to the menu, `EXIT` in
the WTSHTF submenu returns to the root menu, and `EXIT` on the root menu leaves
Tools. Each child is loaded with `loadScript()` and `init` / `run` / `exit`
are forwarded; only one child is loaded at a time (Boxer Lua heap is small —
a single merged script already panicked with "not enough memory").

### `bf_blackbox.lua` — BLACKBOX status + erase (BF-Tools → WTSHTF → Blackbox)
- **Page 1 — BLACKBOX**: shows armed state, blackbox device + sample rate,
  onboard flash size / used / free and state (`READY`, `FULL - erase!`,
  `NO FLASH`, `NOT READY`, `erasing...`). `ENTER` refreshes, values also
  auto-refresh about once a second.
- **Page 2 — ERASE FLASH** (`PAGE>`/`PAGE<` switches pages): erases all logs
  on the onboard flash with a double-ENTER confirm, only when the FC is
  disarmed and the blackbox device is `FLASH`. `EXIT` goes back.
- **Page 3 — USB MSC MODE**: tells you to connect the FC USB-C to a phone
  (USB OTG host), then on double ENTER sends `MSP_REBOOT` mode 2 so the FC
  reboots into USB mass-storage mode. The phone then mounts the flash as a
  drive — copy the `.bbl` files with any file manager (no Betaflight app
  needed), then power-cycle the FC to leave MSC mode. Also works for normal
  USB-to-Configurator use.
- `.bbl` logs are downloaded over USB (phone OTG or PC), not over CRSF (too
  slow). See [docs/BLACKBOX.md](docs/BLACKBOX.md).

### `bf_idle.lua` — motor idle scan / save / restore (BF-Tools → WTSHTF → Motor idle)
**PROPS OFF, bench only.** Tests motors disarmed via `MSP_SET_MOTOR` (214)
and reads DShot RPM (`MSP_MOTOR_TELEMETRY`, 139) to find the minimum
`motor_idle` where all motors spin:
- Page 1: current `motor_idle` (e.g. `550 (5.5%)`), backup value from SD,
  last scan result, DShot telemetry on/off.
- Page 2 — SCAN: double ENTER starts at current idle and raises `motor_idle`
  by **+10 units (0.1%) every 1.2 s** until all motors report >= 300 RPM
  (2 reads), or ENTER stops manually; motors are zeroed on stop/abort/armed.
- Page 3 — APPLY: after a scan, double ENTER saves the found `motor_idle`
  (`MSP_SET_ADVANCED_CONFIG` 91 + EEPROM 250 + reboot); old value is written
  to `/SCRIPTS/TOOLS/WTSHTF/bf_idle_backup.txt` (an older
  `/SCRIPTS/TOOLS/bf_idle_backup.txt` is still read as fallback). With no
  scan result it offers **RESTORE** from that backup file.
See [docs/IDLE.md](docs/IDLE.md).

> Why separate files: on 128×64 radios (Boxer) the Lua heap is small — a single
> script with probe + motor + map + modes together failed to load with
> "script panic, not enough memory". Keeping the motor/map probe, modes editor
> and WTSHTF tools as separate scripts keeps each file within the limit.

## Requirements

- EdgeTX 2.10.x; tested on RadioMaster Boxer (128x64 mono). The layout block
  reads `LCD_W`/`LCD_H` and adapts to 212x64 mono and 480x272 colour radios
  (`lcd.sizeText` fallback, `lcd.RGB` branch, `MIDSIZE` on colour, `fit()`),
  with offline bbox tests for all three profiles and Companion simulator checks
  on Boxer and TX16S.
- Internal (or external) ELRS/Crossfire link running CRSF
- **Telemetry ON in Betaflight** (Configurator: Receiver tab → Telemetry;
  CLI: `feature TELEMETRY`; phone USB terminal route:
  [docs/TELEMETRY.md](docs/TELEMETRY.md)) for **all scripts** — without
  `FEATURE_TELEMETRY` there is no MSP over CRSF (the telemetry task is gated
  by that feature in firmware), so no script works when telemetry is off;
  `bf_idle.lua` also needs bidirectional DShot for RPM auto-stop (manual
  stop works without it)
- Tested against Betaflight **2026.6.1** (MSP API 1.48), DShot + bidirectional
  DShot, 4 motors, QUADX
- Recommend `Telem Ratio` 1:4 or 1:8 on ELRS (1:64 makes replies slow/timeout)

## Install

**Easiest — one command (Linux/macOS).** Plug the radio in via USB (or insert
the SD card) and run:

```bash
curl -fsSL https://raw.githubusercontent.com/Mado540/bf-lua/main/install.sh | sh
```

Without an argument the installer scans `/media/$USER/*`, `/run/media/$USER/*`,
`/media/*`, `/Volumes/*` and `/mnt/*` for writable mounts. If there is exactly
one it is used; if there are several you get a numbered menu (mounts that
already contain `SCRIPTS/` or `RADIO/` are marked `(EdgeTX)`) and can also type
a path. You can also pass the SD card root directly (the folder that contains
`SCRIPTS/`):

```bash
curl -fsSL https://raw.githubusercontent.com/Mado540/bf-lua/main/install.sh \
  | sh -s -- /media/$USER/SDCARD
```

`install.sh` downloads all five files into the two subfolders
(`SCRIPTS/TOOLS/bf_tools.lua`, `SCRIPTS/TOOLS/BFTOOLS/{bf_probe,bf_modes}.lua`,
`SCRIPTS/TOOLS/WTSHTF/{bf_blackbox,bf_idle}.lua`) and deletes the old top-level
`bf_probe.lua` / `bf_modes.lua` / `wtshtf.lua` if present. When run interactively
it prints the selected SD card path; if the folder has no `SCRIPTS/` or `RADIO/`
it warns before continuing.

**Manual — copy the files keeping the two subfolders:**

```
SCRIPTS/TOOLS/bf_tools.lua
SCRIPTS/TOOLS/BFTOOLS/bf_probe.lua
SCRIPTS/TOOLS/BFTOOLS/bf_modes.lua
SCRIPTS/TOOLS/WTSHTF/bf_blackbox.lua
SCRIPTS/TOOLS/WTSHTF/bf_idle.lua
```

**macOS:** the one-command installer above works as is (SD cards mount under
`/Volumes/`, which the scan already covers), e.g.
`curl -fsSL https://raw.githubusercontent.com/Mado540/bf-lua/main/install.sh | sh -s -- /Volumes/SDCARD`.

**Windows (no WSL/Git Bash):** the radio shows up as a drive letter, but which
one depends on what else is connected — don't guess it. Either check
**File Explorer → This PC** (or `Get-Volume` in PowerShell), or let
`install.ps1` find the candidates itself: it lists removable drives and any
drive that already has `SCRIPTS\` or `RADIO\` (marked `(EdgeTX)`), uses the
only one automatically, and shows a numbered menu (or lets you type a path)
when there are several:

```powershell
$s = "$env:TEMP\bf-install.ps1"
Invoke-WebRequest -UseBasicParsing -Uri https://raw.githubusercontent.com/Mado540/bf-lua/main/install.ps1 -OutFile $s
powershell -ExecutionPolicy Bypass -File $s
```

Or pass the right drive directly: `powershell -ExecutionPolicy Bypass -File $s -Path E:\`.
The script downloads all five files (`SCRIPTS\TOOLS\bf_tools.lua`,
`BFTOOLS\{bf_probe,bf_modes}.lua`, `WTSHTF\{bf_blackbox,bf_idle}.lua`) and
removes the old top-level `bf_probe.lua` / `bf_modes.lua` / `wtshtf.lua`.
You can also just download the five raw files in a browser and copy them from
`Downloads` into the same folders in File Explorer (repo folder `wtshtf/` →
SD `WTSHTF\`). Remember to **Eject** the drive in the system tray before
unplugging.

**iPhone / iPad (iOS/iPadOS, no computer):** the **Files** app can read/write
external drives (USB-C on newer iPhones/iPads; older Lightning models need a
Camera/Lightning-to-USB adapter). The steps are the same as Android below:

- in Safari tap each raw link and pick **Download** (files land in
  **Files → Downloads**); check names end in `.lua`;
- connect the radio via USB (or a card reader), open **Files → Browse**, pick
  the external drive, create `SCRIPTS/TOOLS/BFTOOLS/` and
  `SCRIPTS/TOOLS/WTSHTF/`, and move/copy the files into the same layout as the
  manual list above (on iOS do it with long-press -> **Move**/**Copy**);
- delete old top-level `bf_probe.lua`, `bf_modes.lua`, `wtshtf.lua` if present;
- make sure the copy finished, then disconnect the drive and start the radio:
  `SYS` → **Tools** → **BF-Tools**.

**Phone only (Android, no computer):** the radio and its SD card show up as a
plain USB drive, so a file manager is enough.

1. Connect the radio to the phone with a USB-C **OTG** adapter/cable (or just
   take the microSD card out of the radio and put it into the phone/card
   reader). If the phone asks what to do with the USB device, allow it / open
   it in **Files**.
2. Download the five raw files with the phone browser — tap each link (or
   long-press -> Download):
   - `https://raw.githubusercontent.com/Mado540/bf-lua/main/bf_tools.lua`
   - `https://raw.githubusercontent.com/Mado540/bf-lua/main/BFTOOLS/bf_probe.lua`
   - `https://raw.githubusercontent.com/Mado540/bf-lua/main/BFTOOLS/bf_modes.lua`
   - `https://raw.githubusercontent.com/Mado540/bf-lua/main/wtshtf/bf_blackbox.lua`
   - `https://raw.githubusercontent.com/Mado540/bf-lua/main/wtshtf/bf_idle.lua`
   (note: the repo folder is `wtshtf/`, on the SD card it must be `WTSHTF/`).
   Check that the downloaded names end in `.lua` (not `.txt`).
3. In **Files** open the USB drive, then create the folders
   `SCRIPTS/TOOLS/BFTOOLS/` and `SCRIPTS/TOOLS/WTSHTF/` (use the existing
   `SCRIPTS/TOOLS/` if the SD card already has EdgeTX on it). Copy the
   downloaded files into place:
   ```
   SCRIPTS/TOOLS/bf_tools.lua
   SCRIPTS/TOOLS/BFTOOLS/bf_probe.lua
   SCRIPTS/TOOLS/BFTOOLS/bf_modes.lua
   SCRIPTS/TOOLS/WTSHTF/bf_blackbox.lua
   SCRIPTS/TOOLS/WTSHTF/bf_idle.lua
   ```
4. If the old layout is still there, delete the top-level
   `SCRIPTS/TOOLS/bf_probe.lua`, `SCRIPTS/TOOLS/bf_modes.lua` and
   `SCRIPTS/TOOLS/wtshtf.lua` (otherwise they show as extra Tools entries).
5. **Eject / unmount** the USB drive in Android before unplugging (or before
   putting the card back into the radio) — FAT caching can otherwise lose
   files. Then on the radio: `SYS` → **Tools** → **BF-Tools**.

`install.sh` (Termux) is not recommended on Android: the OTG drive is not a
normal shell path under Termux storage permissions, so the file manager route
above is simpler and reliable.

Then on the radio: `SYS` → **Tools** → **BF-Tools**; choose `Probe`, `Modes`
or `WTSHTF` → `Motor idle` / `Blackbox`.
Do **not** copy the child scripts directly into `SCRIPTS/TOOLS/` — they would
show up as extra top-level entries. If you had the older layout, delete the
old top-level `bf_probe.lua`, `bf_modes.lua` and `wtshtf.lua`.
The motor-idle backup file stays at `SCRIPTS/TOOLS/WTSHTF/bf_idle_backup.txt`.

## Safety

**PROPS OFF — every time, before powering the quad.** Bench only. Battery
connected (motors need pack power; USB alone does not power ESCs).

**Larger quads:** every value above 1000 in the motor page — default 1100,
wizard 1080, and 1050–1200 — can already start the motors and spin the
propellers. On a 5-inch / long-range / larger quad that can cut fingers or
launch the craft; "it was fine on a tiny whoop with props on" does **not**
apply. Remove all propellers before using **page 2 (MOTOR)** or **page 3
(MAP wizard)**, and secure the quad. `bf_modes.lua` does not spin motors.

The script:

- zeroes the motors at start, on spin timeout (3 s), on STOP, when leaving
  page 2/3, on EXIT, and when it sees `armed`
- refuses to spin / run the wizard unless it has read a "disarmed" status from
  the FC (`MSP_STATUS_EX` armed flag)
- EEPROM writes only after an explicit double ENTER confirm
- never touches receiver/port configuration
- `bf_blackbox.lua` erases flash only after a double ENTER confirm, only while
  the FC reports disarmed and the blackbox device is `FLASH` (no motor activity)
- `bf_idle.lua` **spins motors (props off!)** disarmed via `MSP_SET_MOTOR`:
  double-ENTER start, only while disarmed, zeroes motors on stop/abort/armed/exit
- `bf_idle.lua` `motor_idle` save/restore only after double ENTER + EEPROM;
  old value saved in `/SCRIPTS/TOOLS/WTSHTF/bf_idle_backup.txt` (old
  top-level backup is read as fallback)

Note: Betaflight does not time out `motor_disarmed[]` by itself — if the radio
link is lost while a motor is spinning it stays at the last value. Keep the
spin window short, values low, the quad fixed and the radio close.

## MSP notes (Betaflight 2026.6.1)

- `MSP2_CLI_SETTING` (0x3010) **get** returns ERR on 2026.6.1 (reply buffer is
  sized from the request name — fixed in later master); **set** (`"name=value"`)
  works. `MSP2_CLI_SETTING_INFO` (0x3011) works.
- `MSP2_CLI_COMMAND` (0x3012) is only compiled for SITL, not on real FCs.
- `MSP2_SEND_DSHOT_COMMAND` (0x3003): `[type(1=blocking), motorIndex(0..n-1 or 255),
  count, cmd...]`; cmd 1..5 beacon, 7 normal, 8 reversed, 12 save.
- `MSP2_SET_MOTOR_OUTPUT_REORDERING` (0x3002): `[count, v0..v(n-1)]` — logical
  motor i drives physical output `v[i]`; `MSP2_MOTOR_OUTPUT_REORDERING` (0x3001)
  reads `[MAX_SUPPORTED_MOTORS(8), v0..v7]`.
- Motor page telemetry: `MSP_MOTOR_TELEMETRY` (139) = `count`, then per motor
  13 bytes: u32 rpm, u16 invalidPct (/100 = %), u8 temp, u16 voltage, u16 current,
  u16 mAh.

## Tests

Offline harness (Lua 5.4 via `lupa`), fakes the FC and checks the MSP
transport, chunking, probe values, motor page (spin/zero/armed block/beep/dir)
and the map wizard (corner choices -> reorder -> 0x3002 payload); also checks
blackbox status parsing (device/rate/flash size/used/free/full), the
double-ENTER erase guard (armed block, no-flash board) the USB MSC reboot
page (`MSP_REBOOT` mode 2), motor-idle scan/save/restore + backup file
handling (`bf_idle.lua`), and the BF-Tools launcher menu (`bf_tools.lua`: load
from the BFTOOLS/ and WTSHTF/ folders, selection, WTSHTF submenu open/back,
child EXIT returns to menu, load-failure message). Each test runs the full
scenario on three screen profiles — 128x64 mono, 212x64 mono and 480x272 colour
— and checks every drawn text box stays inside the screen and does not overlap
the next line, plus the expected font/colour flag branch:

```bash
python3 - <<'PY'
from lupa import LuaRuntime
for t in ('tests/test_bf_probe.lua', 'tests/test_bf_modes.lua', 'tests/test_bf_blackbox.lua', 'tests/test_bf_idle.lua', 'tests/test_bf_tools.lua'):
    L = LuaRuntime(unpack_returned_tuples=True)
    L.execute(open(t).read())
PY
```

Run from the repository root (the harness loads `BFTOOLS/bf_probe.lua`,
`BFTOOLS/bf_modes.lua`, `bf_tools.lua`, `wtshtf/bf_blackbox.lua` and
`wtshtf/bf_idle.lua`).

## License

MIT
