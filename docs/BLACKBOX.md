# BLACKBOX status and erase (`bf_blackbox.lua`)

`bf_blackbox.lua` is opened from the **BF-Tools** Tools entry (`bf_tools.lua`)
→ **WTSHTF** → **Blackbox** (the script lives in `SCRIPTS/TOOLS/WTSHTF/`). It reads Betaflight's blackbox
configuration and onboard dataflash summary over MSP-over-CRSF, and can erase
the onboard flash from the radio.

> Requires **telemetry ON** in Betaflight (`feature TELEMETRY`, Receiver tab →
> Telemetry ON), same as `bf_probe.lua` and `bf_modes.lua`.

## Page 1 — status

Reads three MSP v1 commands once on start and about once a second after that
(`ENTER` forces an immediate refresh):

- `MSP_STATUS_EX` (150) — armed flag (so erase can be blocked while armed).
- `MSP_BLACKBOX_CONFIG` (80) — supported flag, device, rate denominator,
  p-ratio, sample rate, disabled-fields mask.
  - device: `NONE` / `FLASH` / `SD` / `SERIAL` / `VIRTUAL`
  - sample rate index 0..4 → `1/1`, `1/2`, `1/4`, `1/8`, `1/16`
- `MSP_DATAFLASH_SUMMARY` (70) — flags (bit 0 ready, bit 1 supported),
  sector count, total size, used offset (bytes).

Screen lines:

```
BLACKBOX  armed:no
Dev: FLASH  Rate: 1/4
Flash: 16.0 MB
Used: 25% (4.0 MB)
Free: 12.0 MB
State: READY
ENT=refresh  PAGE> erase
```

States: `reading...`, `NO FLASH`, `NOT READY`, `erasing...`,
`FULL - erase!` (used >= total — Betaflight stops logging when full),
`READY`.

## Page 2 — erase flash

`PAGE>` from page 1 opens `ERASE FLASH?`; `PAGE<` or `EXIT` returns.

- Needs the FC to report **disarmed** (`MSP_STATUS_EX` armed bit 0); otherwise
  it shows `ARMED - can't erase` / `BLOCKED: ARMED!`.
- Needs `flashfsIsSupported()` and blackbox device `FLASH`; otherwise
  `No flash found` or `Device is ...`.
- Press **ENTER twice** within 2 s (`press ENTER again` then send). It sends
  `MSP_DATAFLASH_ERASE` (72) as a write frame. The next status refresh shows
  used back at 0 / `READY`.
- Erasing deletes **all** logs on the flash and cannot be undone.

## Page 3 — USB MSC mode (copy logs to a phone)

No Betaflight Configurator app is needed on the phone — only a file manager
with USB OTG storage support:

1. Connect the FC USB-C port to the phone through a USB OTG adapter/cable
   (the phone is the USB host).
2. On the radio: `PAGE>` twice to **USB MSC MODE**, then **ENTER twice**
   (`press ENTER again`). The script sends `MSP_REBOOT` (68) with payload
   `2` (MSC) as a write frame; the FC reboots into USB mass-storage mode.
3. The phone mounts the FC flash as a drive: copy the `.bbl` file(s) to the
   phone. (No app, no firmware/Configurator version matching involved.)
4. Power-cycle the FC to return to normal flight mode.
5. Erase the flash from `bf_blackbox` page 2 (or from the computer) before
   the next flight so blackbox has room again.

The script refuses MSC reboot while armed or when no dataflash is present.
If you have a computer, Betaflight Configurator's Blackbox tab can do the
same (`Activate Mass Storage Device Mode`); the script's page 3 exists so the
radio + phone is enough in the field.

After erasing, set `blackbox_device = SPIFLASH` and a sample rate (e.g.
`1/4` or `1/8`) and `save` in CLI before the next flight (only if you changed
them).

## Tests

`tests/test_bf_blackbox.lua` loads `wtshtf/bf_blackbox.lua` and runs the full
scenario on 128x64 mono, 212x64 mono and 480x272 colour profiles and checks text bounding boxes plus the
font/colour branch, device/rate/size parsing, full state, armed block, erase
confirmation and erase result.
