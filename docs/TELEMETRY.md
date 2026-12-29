# Turning on Betaflight telemetry (`FEATURE_TELEMETRY`)

All bf-lua scripts talk **MSP over CRSF telemetry** through the radio link.
Betaflight gates that task behind the `TELEMETRY` feature: with it OFF, every
request is ignored and **no script works** (`bf_probe`, `bf_modes`,
`bf_blackbox`, `bf_idle`). So if the Tools page stays empty / `TELE... off`,
turn telemetry on first.

## Option A — Betaflight Configurator (normal way)

Connect the FC over USB, open **Receiver** tab -> **Telemetry** -> ON (or in
the **CLI** tab type `feature TELEMETRY` + `save`), then check the `TELE...`
line on BF-Tools -> Probe reads `on`. Without a computer you can also do the
same CLI lines from a phone app that has a CLI (SpeedyBee, etc.).

## Option B — phone only, Serial USB Terminal + CLI macros

You do not need to understand Betaflight: over USB the FC is a CDC serial
port and the CLI is just text. **Serial USB Terminal** (Kai Morich, Android,
free) supports USB CDC and has six configurable macro buttons **M1-M6**
(long-press a button -> edit). Set the six macros once; they are stored in
the app.

Connection: phone **USB OTG** (or USB-C) adapter / cable to the FC. Android
asks for permission -> allow. The FC is powered from USB; if the port does
not appear or drops, plug in the battery too.

Serial settings in the app:

- baud **115200**, **8-N-1**, flow **None**
- send newline **LF**, charset **UTF-8**
- control lines (DTR/RTS): leave alone (Betaflight VCP does not need them)

Macros:

| Button | Name   | Value              | Newline | Meaning |
|--------|--------|--------------------|---------|---------|
| M1     | CLI    | `#`                | **no**  | enter CLI mode (banner + `# ` prompt) |
| M2     | FEAT   | `feature`          | LF      | list features (look at the TELEMETRY line) |
| M3     | TEL ON | `feature TELEMETRY`| LF      | turn TELEMETRY on (no-op if already on) |
| M4     | SAVE   | `save`             | LF      | write EEPROM and **reboot** the FC |
| M5     | EXIT   | `exit`             | LF      | leave CLI without saving |
| M6     | TEL OFF| `feature -TELEMETRY`| LF     | only for testing OFF -> ON again |

M1 must be **without newline**; `#` + LF together does not always enter CLI.
Wait about a second after M1 for the banner and `# ` prompt.

### Workflow

1. Connect the FC -> tap **M1** -> banner and `# ` prompt appear.
2. Tap **M2** `feature` -> find the line `Telemetry:`.
   - **Enabled** -> tap **M5** `exit`; done (do **not** `save`).
   - **Disabled** -> step 3.
3. Tap **M3** `feature TELEMETRY` (reply confirms it is now enabled), then
   **M4** `save` -> "Saving..." and the FC reboots. The USB port disappears
   for a few seconds; in Android you may need to reconnect / replug the cable.
4. Connect again -> **M1** `#` -> **M2** `feature` -> check `Telemetry:
   Enabled` -> **M5** `exit`.
5. Final check on the radio: `SYS` -> **Tools** -> **BF-Tools** -> **Probe**,
   page 1 shows `TELE... on`; `bf_modes`, `bf_blackbox`, `bf_idle` work too.

### Notes and risks

- `save` always reboots the FC — that is the only interruption. If telemetry
  was already enabled, do not press `save`; just `exit`.
- `feature TELEMETRY` is not a toggle: it sets the feature. Pressing M3 when
  it is already on changes nothing; `feature -TELEMETRY` is the OFF form.
- Garbage or binary MSP bytes after `#` = wrong port, or another app
  (SpeedyBee / Configurator) still holds the port -> close it, reconnect.
- Serial USB Terminal is Android-only. On iPhone/iPad use the Configurator
  or any app with a Betaflight CLI over USB.
- Worth one test on a single quad: `feature -TELEMETRY` + `save`, then run
  M1 -> M2 -> M3 -> M4 -> M1 -> M2 and check `TELE...` goes `on`.
- Macros can also be stored in the app config (export/import); if the
  app's exported config is at hand, add it here so it can be imported
  directly.

