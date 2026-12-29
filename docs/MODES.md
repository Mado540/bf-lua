# Mode switches (ARM, flight modes) — how it works

> **Requires telemetry ON in Betaflight** (`feature TELEMETRY`, Receiver tab →
> Telemetry ON). With telemetry off, `bf_modes.lua` (and `bf_probe.lua`) cannot
> talk MSP over CRSF and do not work.

## What a "mode range" is in Betaflight

Every mode — `ARMED`, `ANGLE`, `HORIZON`, `BEEPER`, `PREARM`,
`CRASHFLIP` (turtle), `USER1..4`, `GPS RESCUE`, ... — is switched on when an
**AUX channel is inside a range**. Betaflight stores up to **20** range slots.

`MSP_MODE_RANGES` (34) returns 20 × 4 bytes:

| byte | field | meaning |
|---|---|---|
| 0 | `permanentId` | which mode (ID from the FC's own box list) |
| 1 | `auxChannelIndex` | 0 = AUX1 = radio channel 5 (AETR + AUX1..), 1 = AUX2 = ch6, ... |
| 2 | `startStep` | range start |
| 3 | `endStep` | range end |

Steps are 0..48 and map to microseconds: `value = 900 + 25 * step`
(0 = 900 µs, 24 = 1500 µs, 48 = 2100 µs).
A slot with aux = 0 and start = end = 0 is unused ("empty").

Example: `ARMED  AUX1  16-48` → ARM is active while AUX1 (ch5) is above
1300 µs. Mode names and IDs come from the FC: `MSP_BOXNAMES` (116, names
separated by `;`) and `MSP_BOXIDS` (119, one permanentId byte per name), both
paged (page 0 = first 32 active boxes). The tool reads them at page entry, so
names always match the firmware build.

## What the radio sends

Switches are mapped to channels in the EdgeTX model (Mixes). For the
"move the switch" capture the tool reads **the radio's own channel outputs**
with `getValue("ch5")` … `getValue("ch16")`:

- EdgeTX channel value: −1024..+1024 = −100%..+100%
- microseconds: `µs = 1500 + value / 2` (so ±1024 → 988..2012 µs)
- step: `round((µs − 900) / 25)`, clamped to 0..48

## Using the MODES editor (`bf_modes.lua`)

The modes editor is opened from the BF-Tools entry (`SYS` → Tools →
**BF-Tools** → `Modes`); on
128×64 radios the combined probe+motor+map+modes script ran out of Lua memory,
so it lives in its own file (same MSP transport).

Header: `MODES n/20` (how many slots are in use).

List rows: `NN NAME  AUXx a-b` or `NN (empty)`.

- **Dial** = select slot (1..20)
- **ENTER** = edit slot → wizard:
  1. **Mode**: dial to pick the function (list read from the FC), ENTER.
     The last entry in the list is `(clear)` — it empties the slot
     (writes perm 0 / aux 0 / steps 0-0, slot shows as `(empty)`), useful for
     cleaning up junk or unwanted ranges.
  2. **Switch capture**: toggle the switch a few times, then **leave it in
     the ON position** and press ENTER. The tool watches AUX1..AUX12
     (ch5..ch16), picks the channel that moved the most, and computes the
     range:
     - ON position is the high side → `start = mid`, `end = 48`
     - ON position is the low side → `start = 0`, `end = mid`

     where `mid` is the midpoint between the observed min and max
     (converted µs → step). If the channel did not move enough:
     "move the switch more".
  3. **Confirm**: shows `slot N NAME`, `AUXx steps a-b`, and the old slot
     contents. Press **ENTER twice** (`ENT=save (1/2)` → `ENTER again to
     SAVE!` → `(2/2)`): the tool sends `MSP_SET_MODE_RANGE` (35) with
     `{slotIndex(0..19), permanentId, auxChannelIndex, startStep, endStep}`
     and then `MSP_EEPROM_WRITE` (250). After that it re-reads
     `MSP_MODE_RANGES` and shows the updated slot.
- **EXIT** aborts the wizard without writing; EXIT on the list quits the tool.
- Writing needs no motor activity at all; the motor pages are not involved.

## Practical notes

- **2-position switch**: toggle off→on, leave ON, ENTER. Typical result is
  `24-48` (ON high) or `0-24` (ON low).
- **3-position switch**: when configuring a mode for one side position,
  toggle only between that position and the **adjacent** one (not the
  opposite end), otherwise the midpoint lands in the middle and the middle
  position might trigger as well. Example: up=low, mid=middle, down=high;
  for "up" toggle up↔mid (observed −1024..0 → range 0..mid-low step).
- **ARM**: put it on a 2-position switch. Check with page 2: header must show
  `armed:no` when the switch is off and `armed:ARMED!` when you flip it ON
  (throttle low, props off).
- Slot limit: 20. The header shows how many are used.
- If the quad will not arm, the bottom of the list view shows a `dis:...`
  line — Betaflight's arming-disable flags (same reasons Configurator shows):
  `GRACE` (wait ~2 s after power), `THROT` (throttle not low), `NOPREARM`
  (PREARM mode configured but not active), `RXFAIL`/`FAILSAFE` (no link),
  `CALIB` (gyro/acc calibrating), `CLI`, `MSP` (configurator open),
  `MOTPROTO`, `ANGLE`/`ACCCAL` (needs accelerometer calibration), ...
  No line = nothing is blocking arming.
- To move a mode to another slot: edit the new slot with the same mode and
  clear/replace the old one by assigning it something else (or leave it — two
  ranges for the same mode are OR-ed).
- The FC validates writes: EEPROM/reboot is refused while armed, and only
  valid mode IDs are accepted.
- **Names show `?` / footer `names missing`**: the mode names are read from
  the FC via long multi-chunk MSP replies (`MSP_BOXNAMES` + `MSP_BOXIDS`) when
  the tool opens. The tool now waits up to 2.5 s per chunk (10 s cap) and
  retries the name read up to 5 times (`retry names N/5` at the bottom) if a
  reply is lost or slow. A reply whose last chunk carries a single byte is
  also accepted (that frame is 4 bytes long, earlier builds dropped it).
  If the footer still says `names missing - re-enter`, leave the tool (EXIT)
  and open it again; slow links (ELRS telem ratio 1:64 or lower) make the
  read take longer. The slot list (AUX/steps) still works without names.
