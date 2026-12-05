# Creator Micro 2 vendor protocol notes

What this toolkit relies on, as observed with firmware 0.6.3 and Input 1.1.0. This is not an official API; check it again with `probe` after a firmware update.

## Transport

- Vendor HID interface: usage page `0xFF00`, usage 1, VID `0x303A`, PID `0x8298`. On macOS it is opened through IOKit without exclusive access, so Input can keep it open too.
- Over USB, pick the interface by its usage page. Over Bluetooth every collection is on one device, which macOS treats as a keyboard; opening it then needs Input Monitoring.

## Reports

Every report is 64 bytes:

```text
byte  0       1         2        3 ... 63
      0x06    channel   length   payload, zero padded
              1 debug   <= 61
              2 RPC
```

A message is framed by CRLF before and after and spans as many reports as it needs. Incoming reports on channel 2 are joined and split at line breaks.

## Requests and replies

- A request is one JSON object: `{"method": "...", "params": {...}, "id": N}` with `id` below 1000. The tools here use 900 to 999.
- The device should have one writer at a time; messages from two programs would interleave (inferred, not observed).
- Replies go to every open reader, so match both `method` and `id`. Notifications the device sends on its own use the short keys `m` and `p` and carry no `id`, for example `kb.radial` with the joystick's sector, angle and distance.

Example, as sent by `cm2-lightd` for "running" (colors are RGB integers, here `0x0A84FF`):

```json
{"method":"lights.preview","params":{"backlight":{"effect":"breath","brightness":0.4,"speed":0.5,"magic":1,"color":689407},"underglow":{"effect":"breath","brightness":0.4,"speed":0.5,"magic":1,"color":689407}},"id":901}
```

## Methods

| Method | Use | Persistent |
|---|---|---|
| `sys.version`, `device.status` | firmware version; active layer (`layer_index`), battery and charging state | read only |
| `lights.preview` | backlight and underglow of the whole device, one color; `effect` by name, such as `solid` or `breath` | no |
| `v.oai.thstatus` | color of single keys, only of keys bound to `KV_OAI_AG*` keycodes | no |
| `fs.list`, `fs.readbin` | list files with SHA-1 checksums (`checksum: true`); read a file in pieces (`file`, `offset`, `len`, base64 `data` and `total_size` in the reply) | read only |
| `fs.read`, `fs.write`, `fs.writebin` | read and write device files, `keymap.json` included; `fs.writebin` writes in pieces (`file`, base64 `data`, `append`, `offset`, `completed`) | yes |

- Keys bound to `KV_OAI_AG*` no longer send keystrokes, a key cannot be both a macro and a status key, and Input does not know these keycodes. That is why the status light uses whole-device lighting instead.
- Never call methods such as `sys.bootloader` or `fs.format`.

## Writing keymap.json over Bluetooth

- Input sends 3 KB per request and waits 10 s for each reply. Over Bluetooth that times out: Input stays on "Updating device" and logs `failed to send device config: TIMEOUT`.
- `cm2-fs` sends 480 bytes per `fs.writebin`: about 1.2 s per chunk over Bluetooth, about 27 s for an 11 KB keymap.
- The device replaces the file only when the last chunk, marked `completed`, arrives. A write of a test file that was interrupted halfway left the original intact; this was not tried with `keymap.json` itself.
- `cm2-fs write` checks that the device's current checksum is the one the caller read before, writes only `keymap.json`, and checks that the device reports every chunk as written in full.

## Measurements

| | USB | Bluetooth |
|---|---|---|
| `device.status` round trip | 5–7 ms | about 40 ms |
| One `lights.preview` | not recorded | about 300 ms |
| The five status looks | work with Input open or closed | work with Input open |

- Under launchd the daemon connected over USB and over Bluetooth, and ran over Bluetooth for about two and a half days without a restart.
- After each Bluetooth disconnect it reconnected and resent the state. An `open failed 0x10000003` right after a disconnect is most likely the retry of the vanishing old connection (inferred).
- A layer switch replaces the status color with the layer's own lights; without a resend they show within about a second, and a resend restores the status color at once.
- A manual sleep (short press on the back button) keeps Bluetooth up and commands are answered, but the lights stay off and the commands are lost. After a wake the layer's lights show until the next send.
- On battery over Bluetooth, resending idle every 30 seconds kept the device lit while the Mac's display was on. With no sends it turned its lights off within 10 minutes (observed, not timed), which is why idle is resent for 2 minutes only.
- `send failed 0xE00002E2` starts a few seconds after the Mac's display turns off and `send recovered` follows within a minute after it turns on, in step with the display events in `pmset -g log`.
- Input and the daemon can run together, keys and lights both work. Over Bluetooth Input's log shows occasional `TIMEOUT`s for `host.focused_app` and `device.status`; whether the daemon causes them is not known.
- Input's log, `~/Library/Logs/input/main.log`, records each daemon send as `No resolver found for id: ... lights.preview`, which is handy for checking the send rate.

Not tested: whether the light recovers after an `Esc` interrupt, whether amber clears after a denied permission, the red light under a real API error, the exact standby time, standby on external power, Mac sleep and wake, long runs alongside Input, battery life.
