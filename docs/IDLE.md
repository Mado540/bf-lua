# Motor idle scan / save / restore (`bf_idle.lua`)

> **PROPS OFF — bench only.** This tool commands the motors via
> `MSP_SET_MOTOR` (disarmed) to hear/measure when the weakest motor starts
> spinning. It does not arm the FC.

Betaflight has a configurable idle throttle (`motor_idle`, formerly
`dshot_idle_value`): value 550 = 5.5% (unit 0.01%). In armed idle the FC sends
this throttle to all motors (open-loop; DShot RPM telemetry is feedback only,
not a target). If one motor does not start at idle but works on a higher motor
test value, its motor/ESC/wiring has more friction/resistance than the others.
Raising idle can mask that; use the tool to diagnose/find a working value and
fix the mechanical/electrical cause when possible.

## Pages

### Page 1 — status
Shows armed state, current `motor_idle` (`Current: 550 (5.5%)`), backup value
read from `/SCRIPTS/TOOLS/WTSHTF/bf_idle_backup.txt` (an older
`/SCRIPTS/TOOLS/bf_idle_backup.txt` is still read as fallback), last scan
result, and whether DShot telemetry is enabled.

### Page 2 — SCAN (PROPS OFF!)
`ENTER` twice to start (first press only arms confirmation):

1. FC must report disarmed (`MSP_STATUS_EX` armed flag 0).
2. Test starts at the current `motor_idle`; all motors are driven via
   `MSP_SET_MOTOR` (214) at the external throttle equivalent of that idle
   (`1001 + round(motor_idle * 999 / 10000)`).
3. Every 1.2 s the candidate `motor_idle` is raised by **+10 units (0.1%)**
   and the motor test throttle by ~1 external PWM unit.
4. `MSP_MOTOR_TELEMETRY` (139) is polled about every 0.25 s; when all motors
   report >= 300 RPM for 2 consecutive reads, the scan stops and remembers
   the candidate. `ENTER` stops manually at any time; `EXIT` aborts; changing
   page aborts. Motors are zeroed (`MSP_SET_MOTOR` 1000) on stop/abort, if
   the FC becomes armed, and on script exit.
5. Max candidate is 1200 (12%); reaching it aborts the scan.

Without bidirectional DShot telemetry the RPM list stays 0 — the script
shows `Telem OFF - stop by hand`; watch the motors and press ENTER to stop.

### Page 3 — APPLY
- After a scan result: shows current -> new and delta; **double ENTER** writes
  `motor_idle` via `MSP_SET_ADVANCED_CONFIG` (91, preserving all other advanced
  config bytes), then `MSP_EEPROM_WRITE` (250), saves the old value to
  `/SCRIPTS/TOOLS/WTSHTF/bf_idle_backup.txt`, and sends `MSP_REBOOT` (68, mode 0).
  The new idle takes effect after the reboot.
- With no scan result and a backup file: offers **RESTORE** from the backup
  (same double-ENTER + EEPROM + reboot; backup file is kept).
- If neither exists: tells you to run SCAN first.

`MSP_ADVANCED_CONFIG` (90) is read to obtain the current `motor_idle` and the
full advanced-config byte block; only the `motor_idle` bytes (7-8, little
endian) are changed when writing.

## Tests

`tests/test_bf_idle.lua` runs the scenario on 128x64 mono, 212x64 mono and
480x272 colour profiles: armed block, double-ENTER scan start, auto-stop at
the simulated weak-motor threshold, zeroing after stop, save + EEPROM +
reboot + backup file, restore from backup, old top-level backup fallback,
and text bounding boxes.

The script lives in `SCRIPTS/TOOLS/WTSHTF/` and is opened from the **BF-Tools**
Tools entry (`bf_tools.lua`) → **WTSHTF** → **Motor idle**; `EXIT` on page 1
returns to the WTSHTF submenu.
