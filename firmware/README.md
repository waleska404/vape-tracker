# Firmware

Every version of the accessory's sketches, by board. Each folder holds one `.ino` with the same name, so the Arduino IDE can open it directly. Published versions are kept as they were: a new version gets a new folder.

Comments were translated to English where needed; the code is unchanged.

## Arduino Mega 2560 (`arduino-mega/`)

| Sketch | Purpose |
|---|---|
| `VapeTracker_V04` | Sensor, guest mode, running totals and status LED |
| `VapeTracker_V06` | Adds EEPROM storage, circular history and serial commands |
| `VapeTracker_V07` | Adds UTC time sync, sessions and export |
| `VapeTracker_V08` | Adds the JSON API with paging, ACK and configuration. Source of truth for [protocol v1](../docs/protocol-v1.md) |
| `tests/LDR_Raw_Test` | Raw analog reading on A0 (reconstruction) |
| `tests/LDR_Plotter_Test` | The same reading for the serial plotter, with 0 and 1023 as references (reconstruction) |
| `tests/Puff_Detection_Test` | Optical count and duration with the V0.4 thresholds (reconstruction) |
| `tests/Guest_Button_Test` | Button, debounce and guest mode (reconstruction) |
| `tests/RGB_Test` | Common-cathode RGB LED (reconstruction) |

V0.1, V0.2, V0.3 and V0.5 were not preserved. Sketches marked as reconstructions reproduce what an early test did; they are not the original files.

- **Pins:** sensor A0, button D2 (`INPUT_PULLUP`), LED red D9, green D10, blue D11. The LED needs a resistor on each channel and the LDR a voltage divider.
- **Serial:** 9600 baud.
- **Thresholds:** 150, 100 and 550 are provisional.
- **Before changing the version on an accessory that is recording, export its history.** Going back to an older version can affect it.

## Seeed XIAO nRF52840, without Sense (`xiao-nrf52840/`)

| Sketch | Purpose | State |
|---|---|---|
| `tests/Blink_Test` | Built-in LED (reconstruction) | The original test worked; this copy has not been run on the board |
| `tests/VapeTracker_BLE_Test` | `PING` and `INFO` over the Nordic UART Service | Worked on the board |
| `tests/VapeTracker_Flash_Test` | Appends and counts test events in internal flash (`A` adds, `R` reads) | Not yet tried on the board |
| `tests/VapeTracker_QSPI_Test` | Writes a 16-byte signature to the last sector of the external QSPI flash, only if it is empty, and verifies it (`W` writes, `R` reads) | Not yet confirmed on the board |

These are diagnostics, not the final firmware. In particular, the Bluetooth test has no authentication and does not define the app's Bluetooth contract.

- **Board package:** Seeed nRF52 Boards (not the mbed one), version 1.1.13; board "Seeed XIAO nRF52840".
- **Serial:** 115200 baud, except `Blink_Test`, which does not use it. No external wiring.
- **If the port changes after entering DFU mode:** press RESET twice quickly, select the new port and upload again.

## Compile from the command line

```bash
arduino-cli compile --fqbn arduino:avr:mega firmware/arduino-mega/VapeTracker_V08
arduino-cli compile --fqbn Seeeduino:nrf52:xiaonRF52840 firmware/xiao-nrf52840/tests/Blink_Test
```
