# cm2-macos-toolkit

Native macOS tools for the Work Louder Creator Micro 2:

- **`cm2-lightd`** turns the whole device into a status light for Claude Code: blue while a session works, amber when it waits for you, green when it is done, red on an error and dim white when idle. It drives the backlight and underglow of the entire device with `lights.preview`, so **all 13 keys stay free for your own macros**.
- **`cm2-fs` and `write_keymap.sh`** write `keymap.json` to the device **over Bluetooth** in 480-byte chunks and verify it with a SHA-1 checksum and a byte-for-byte read-back. The official Input app sends 3 KB per request and waits 10 s for each reply, which times out over Bluetooth.
- **`probe`** checks the protocol after a firmware update.

Everything is Swift, Bash and standard-library Python, built locally with `swiftc`.

> **Unofficial.** The vendor HID interface used here (usage page `0xFF00`, report ID `0x06`) was explored by the community and is not a documented Work Louder API. It was tested with firmware 0.6.3 and Input 1.1.0 and may change with any firmware update. See [docs/protocol.md](docs/protocol.md).

## Requirements

- macOS with the Xcode Command Line Tools (`swiftc`, `plutil`, `python3`)
- A Creator Micro 2 over USB or Bluetooth
- [Claude Code](https://code.claude.com/docs/en/hooks) for the status light hooks
- Work Louder's Input app, for the first layer import and for the joystick, whose directions Input delivers through its menu

## Status light

| State | Claude Code hook events | Light |
|---|---|---|
| Running | `UserPromptSubmit`, `PostToolUse`, `PostToolUseFailure`, `PostToolBatch` | blue, breathing |
| Waiting for you | `PermissionRequest`; `PreToolUse` for `AskUserQuestion` | amber, breathing |
| Done | `Stop` | green |
| Error | `StopFailure` | red |
| Idle | `SessionEnd`; `Notification` for `idle_prompt` (ends running and waiting only); 5 minutes after done | dim white; resent for 2 minutes, then left alone so the device can go to standby |

With several sessions the most urgent state wins: waiting, then error, then running, then done.

The hook script `cm2-state.sh` writes one small file per session to `~/.local/state/cm2-lights/sessions/`. `cm2-lightd`, a LaunchAgent, reads them every second and sends `lights.preview` when the state to show changes. It sends nothing else: it does not write keys or device files, read replies or register key callbacks.

### Install

```bash
git clone https://github.com/zhenghe-research/cm2-macos-toolkit.git
cd cm2-macos-toolkit
./install.sh
```

`install.sh` builds `~/.local/bin/cm2-lightd`, copies the hook to `~/.claude/hooks/cm2-state.sh` and renders `~/Library/LaunchAgents/local.cm2-lights.plist` with absolute paths, because launchd expands neither `~` nor `$HOME`. It starts nothing and does not touch your Claude Code settings. `--dry-run` shows what it would do; `--home DIR` installs into another directory, for example to try it out.

Then:

1. Merge the hooks into your Claude Code settings (next section).
2. Over Bluetooth, grant Input Monitoring ([below](#input-monitoring-bluetooth)).
3. Start the daemon with `./install.sh --load` and look for `connected` in `~/Library/Logs/cm2-lightd.log`.

### Claude Code hooks

[`examples/claude-code-hooks.json`](examples/claude-code-hooks.json) holds the hook entries. Merge them into `~/.claude/settings.json` with the bundled `jq` filter, which keeps every other setting and hook and skips entries that are already there:

```bash
cp ~/.claude/settings.json ~/.claude/settings.json.bak
tmp=$(mktemp) &&
  jq -s -f examples/merge-hooks.jq ~/.claude/settings.json examples/claude-code-hooks.json >"$tmp" &&
  jq empty "$tmp" && mv "$tmp" ~/.claude/settings.json
```

Without a settings file, create one with `echo '{}' > ~/.claude/settings.json` first. `jq` ships with recent macOS as `/usr/bin/jq`; without it, copy the entries by hand and check the result with `python3 -m json.tool ~/.claude/settings.json`.

Each entry runs `bash "$HOME/.claude/hooks/cm2-state.sh" <state>` with a 2-second timeout. A call takes about 20 ms, about 70 ms when a tool returns around 2 MB of output. Keep the hooks synchronous: asynchronous events can arrive out of order, and a late "running" would overwrite "done". The script only writes the session's state file and a marker for the tool call that is waiting, never touches the device, prints nothing and always exits 0, because a `Stop` hook that exits 2 would make Claude Code keep working.

### Input Monitoring (Bluetooth)

Over Bluetooth the keyboard and the vendor interface are one HID device, which macOS treats as a keyboard, so `cm2-lightd` needs **System Settings → Privacy & Security → Input Monitoring**. Over USB the vendor interface is separate and needs no permission. Without it the log shows `open failed 0xE00002E2` and the light does not change.

```bash
open "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
open -R ~/.local/bin/cm2-lightd
```

Drag the binary from the Finder window into the list.

- The binary is signed ad hoc by the local build, so **every rebuild invalidates the permission**. The switch still looks on but no longer matches the new binary: remove the entry with `−`, then add `~/.local/bin/cm2-lightd` again.
- A program started from a terminal inherits the terminal's permission, so running it there says nothing about the LaunchAgent.

### Tuning

Brightness and colors are at the top of `lights/cm2-lightd.swift`; values run from 0 to 1.

| Variable | Meaning | Default |
|---|---|---|
| `activeBrightness` | brightness of running, waiting, done and error | 0.4 |
| `idleBrightness` | brightness of idle | 0.08 |
| `idleResendFor` | seconds to keep resending idle before the device may go to standby | 120 |
| `looks` | effect, speed and color of each state | see the source |

Rebuild and restart with `./install.sh --load`, then grant Input Monitoring again. While the daemon is not running the device shows the lights of its current layer.

### Behavior and limits

- Without new events, running disappears after 15 minutes and waiting and error after 30, so a crashed session does not stay lit. A single tool call longer than 15 minutes dims the light early. State files are deleted after 24 hours.
- Every state except idle is resent every 30 seconds, so the light comes back within 30 seconds after a layer switch or a wake-up. Idle is resent only during its first 2 minutes, because every send keeps the device out of its own standby.
- `send failed 0xE00002E2` a few seconds after the Mac's display turns off and `send recovered` within a minute after it turns on are expected: macOS blocks the sends while the display is off. The device is reopened automatically after a reconnect and the state is sent at once. Failed opens are retried every 10 seconds and failed sends back off to at most one try a minute. The log is cleared at start when it exceeds 1 MB.
- Amber covers permission prompts and `AskUserQuestion` only. A question asked in the reply text ends the turn, so the light turns green.
- After you approve a permission no event arrives until the tool finishes, so amber stays until then.
- Interrupting with `Esc` sends no `Stop` event; the light recovers through the `idle_prompt` notification or the timeouts above.
- Waiting ends only when the tool call it waits for finishes (matched by tool name and input), when the main session's tool batch ends, or on a new prompt. Parallel tool calls and subagents do not turn amber back to blue.
- Subagent tool calls only keep a running session alive; they never turn a finished main session back to running.
- Only sessions that read `~/.claude/settings.json` are covered.
- A sleeping device shows nothing, and the daemon cannot tell. Use desktop notifications for anything urgent.

### Uninstall

```bash
./uninstall.sh --unload
```

This stops the LaunchAgent and removes the binary, the hook script, the plist, the session states and the log; keymap backups stay. Then remove the hook entries whose command contains `cm2-state.sh` from `~/.claude/settings.json` (back it up first and check the JSON afterwards), remove `cm2-lightd` from Input Monitoring and restart running sessions. The light is never written to the device, so a restart or a layer switch brings back the layer's own lights.

## Writing the keymap over Bluetooth

`layers/write_keymap.sh` merges `layers/claude-code-layer.json` into the device's `keymap.json`, over Bluetooth or USB:

1. It stops `cm2-lightd` and quits Input, because the device takes one writer at a time.
2. It reads `keymap.json` and merges the layer with `apply_layer.py`: keys, the dial, the joystick sectors and the macros they use. The layer's name and lights stay as they are on the device.
3. If anything changed, it backs up the device's keymap to `~/.local/state/cm2-config-backup/`, writes the new one in 480-byte chunks, reads it back and compares the bytes.
4. It starts `cm2-lightd` and Input again if they were running before, also after an error.

The last line must read `written and verified` or `device already matches the layer file`. Over Bluetooth a change takes about a minute, and the joystick does not respond meanwhile. If the read-back fails, the script prints the command that writes the backup back:

```bash
bash layers/write_keymap.sh ~/.local/state/cm2-config-backup/device-keymap-<time>.json
```

- **First time:** the merge needs a device with exactly one layer, named like the layer file (`Claude Code`), and that layer's macro group. Import `layers/claude-code-layer.json` once with Input over USB (the `+` next to the layers, then Import layer) and delete any other layer. Input only accepts files whose `keyboard` is `creator_micro_v2`, and its file picker may grey out a file name it has seen before; copy the file under a new name if that happens.
- The merge refuses, and nothing is written, when the device's layout has another shape, its layer has another name or its macro list does not match the keys.
- Over Bluetooth, opening the device needs Input Monitoring for the app that runs the script, usually your terminal. Each run compiles `cm2-fs` with `swiftc`.
- Change keys in `build_layer.py`, not in Input's interface, or the device and the layer file drift apart. Rename a layer or change its lights with Input over USB.
- When Input starts and finds that the device's checksum changed, it reads the device's keymap into its cache instead of writing its old copy back.

### Example layer

`layers/build_layer.py` builds the example layer from shortcuts of the Claude Code terminal interface, as listed in [interactive mode](https://code.claude.com/docs/en/interactive-mode). Edit its tables to fit your workflow, then rebuild and write:

```bash
python3 -I layers/build_layer.py layers/claude-code-layer.json
bash layers/write_keymap.sh
```

| Control | Sends | In Claude Code |
|---|---|---|
| Row 1 | `Esc`, `Backspace` | interrupt or close a dialog; delete |
| Row 2 | `Shift+Tab`, `Ctrl+O`, `Ctrl+T`, `Ctrl+B` | cycle permission modes; transcript viewer; task checklist; background running tasks |
| Row 3 | `Esc` `Esc`, `Ctrl+R`, `Ctrl+G`, `Tab` | rewind or clear the draft; search history; edit the prompt in your editor; accept a suggestion |
| Row 4 | `Ctrl+J`, `Ctrl+S`, `Enter` | new line; stash or restore the prompt; submit |
| Dial, turn left and right | `Up`, `Down` | history and menu navigation |
| Dial, press | `Ctrl+L` | redraw the screen |
| Joystick, up, down, left and right | arrow keys | |
| Joystick, up-left | `/` | commands and skills |
| Joystick, up-right | `Ctrl+V` | paste an image |
| Joystick, down-left and down-right | `Ctrl+U`, `Ctrl+Y` | delete to the start of the line; paste it back |

The tests check the layer's shape and bindings; try the keys on your device after writing. Keycodes use the names Input writes to `keymap.json`: `KC_*` for keys and `KA_*` for macros. Input macros cannot hold a key down, and the joystick sends on release, using the sector it was in.

## Device reference

| Item | Value |
|---|---|
| Keyboard ID | `creator_micro_v2`; VID `0x303A`, PID `0x8298`, the same over USB and Bluetooth |
| Keys | 13 switches in rows of 2, 4, 4 and 3; the first two of row 4 sit under one wide keycap and can be bound separately |
| Dial | top left, turns and presses; `encoder` in Input and `keymap.json` |
| Joystick | top right, 8 directions, no press; sectors 0 down, 1 down-left, 2 left, 3 up-left, 4 up, 5 up-right, 6 right, 7 down-right |
| Other controls | a touch strip that cycles layers and a back button: short press to sleep, hold 2 s to power off |

If macOS opens the Keyboard Setup Assistant when the device connects, close it. Input's Setup page has Reset settings, which clears every layer and action.

## Probe

```bash
mkdir -p build && swiftc -O -swift-version 5 lights/probe.swift -o build/probe
build/probe status
```

| Mode | What it does | Sends to the device |
|---|---|---|
| `status [seconds]` | reads `sys.version` and `device.status` | yes |
| `show [seconds]` | shows the five status looks in turn | yes |
| `green`, `blue` | shows one solid color | yes |
| `layer [seconds]` | holds amber, polls the active layer and resends on a change | yes |
| `watch [seconds]` | prints joystick sectors and key chords held with Cmd or Ctrl | no |

Stop `cm2-lightd` before a mode that sends. Only `sys.version`, `device.status` and `lights.preview` can be sent. `watch` listens to global key events and prints only chords with Cmd or Ctrl, so plain typing is not recorded; keep it short. `cm2-fs` reads files and writes only `keymap.json`, and only when the device's checksum is the one the caller expects.

## Tests

```bash
bash tests/run_all.sh
```

This builds the three Swift programs into a temporary directory without running them, lints the plist template and the shell scripts, and tests the hook script, the layer builder and merge, the `jq` merge, install and uninstall in temporary home directories, and `write_keymap.sh` against stand-ins for `launchctl`, Input and the device. Nothing touches the device, the real `launchctl` or your home directory. CI runs the same on `macos-latest`, plus a Gitleaks scan.

## Acknowledgements

The Creator Micro 2's vendor interface was explored by the community first. Thanks to these projects:

- [00cyre/claude-code-keypad](https://github.com/00cyre/claude-code-keypad): Claude Code session status on the device's keys
- [00cyre/creator-micro-kit](https://github.com/00cyre/creator-micro-kit): programmatic lighting and input control
- [okko/micro2-agent-keys](https://github.com/okko/micro2-agent-keys): editor chat sessions on color-coded keys
- [schacon/micro-manager](https://github.com/schacon/micro-manager): a Mac bridge for the Creator Micro 2

This toolkit differs in two places: the status light uses whole-device lighting, so no key is given up for status, and keymaps are written over Bluetooth in small verified chunks without the Input app.

## License

MIT, see [LICENSE](LICENSE). Not affiliated with or endorsed by Work Louder.
