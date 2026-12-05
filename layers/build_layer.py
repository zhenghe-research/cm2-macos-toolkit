# Builds the example Claude Code layer for the Creator Micro 2 from the tables below.
# Usage: python3 -I layers/build_layer.py layers/claude-code-layer.json
# The bindings are keyboard shortcuts of the Claude Code terminal interface. Edit the tables to
# fit your own workflow, rebuild, then write the layer with write_keymap.sh (see README.md).
import json, os, sys

out = sys.argv[1]
COLOR = "#D97757"
ICON = "icon-comment-framer"


# Each macro is (name, steps, gap). A step is (keycode, actionType): 1 press and hold,
# 2 tap, 0 release. gap is the delay in ms on every step; some apps miss chords sent with none.
def chord(name, mods, key, gap=0):
    return name, [(m, 1) for m in mods] + [(key, 2)] + [(m, 0) for m in reversed(mods)], gap


def taps(name, keys, gap):
    return name, [(key, 2) for key in keys], gap


A = [
    chord("Cycle permission mode", ["KC_LSFT"], "KC_TAB"),
    chord("Transcript", ["KC_LCTL"], "KC_O"),
    chord("Task list", ["KC_LCTL"], "KC_T"),
    chord("Background tasks", ["KC_LCTL"], "KC_B"),
    taps("Rewind", ["KC_ESC", "KC_ESC"], 50),
    chord("History search", ["KC_LCTL"], "KC_R"),
    chord("Edit in editor", ["KC_LCTL"], "KC_G"),
    chord("New line", ["KC_LCTL"], "KC_J"),
    chord("Stash prompt", ["KC_LCTL"], "KC_S"),
    chord("Redraw screen", ["KC_LCTL"], "KC_L"),
    chord("Delete to line start", ["KC_LCTL"], "KC_U"),
    chord("Paste image", ["KC_LCTL"], "KC_V"),
    chord("Paste deleted text", ["KC_LCTL"], "KC_Y"),
]


def action(i, name, steps, gap):
    inputs = [{"keycode": code, "delay": gap, "actionType": kind} for code, kind in steps]
    return {"id": i, "name": name, "color": COLOR, "icon": ICON, "keyInputs": inputs}


actions = [action(i, *a) for i, a in enumerate(A)]
ka = {a["name"]: f"KA_{a['id']}" for a in actions}


def k(code):
    return {"keycode": code}


# Four rows of keys (2, 4, 4, 3), then the dial (turn left, turn right, press).
base = [
    [k("KC_ESC"), k("KC_BSPC")],
    [k(ka["Cycle permission mode"]), k(ka["Transcript"]), k(ka["Task list"]), k(ka["Background tasks"])],
    [k(ka["Rewind"]), k(ka["History search"]), k(ka["Edit in editor"]), k("KC_TAB")],
    [k(ka["New line"]), k(ka["Stash prompt"]), k("KC_ENT")],
]
encoders = [[k("KC_UP"), k("KC_DOWN"), k(ka["Redraw screen"])]]
# Joystick sectors in device order: down, down-left, left, up-left, up, up-right, right, down-right.
sectors = [
    ("KC_DOWN", 0.1875, 0.3125),
    (ka["Delete to line start"], 0.3125, 0.4375),
    ("KC_LEFT", 0.4375, 0.5625),
    ("KC_SLSH", 0.5625, 0.6875),
    ("KC_UP", 0.6875, 0.8125),
    (ka["Paste image"], 0.8125, 0.9375),
    ("KC_RGHT", 0.9375, 0.0625),
    (ka["Paste deleted text"], 0.0625, 0.1875),
]
zone = {"effect": "solid", "brightness": 0.55, "speed": 0.5, "magic": 1, "color": COLOR}
doc = {
    "keyboard": "creator_micro_v2",
    "language": "us",
    "layer": {
        "id": 0,
        "name": "Claude Code",
        "color": COLOR,
        "os": 0,
        "lights": {"backlight": dict(zone), "underglow": dict(zone)},
        "layout": {
            "base": base,
            "encoders": encoders,
            "joystick": {"type": "RADIAL", "sectors": [{"k": s[0], "a1": s[1], "a2": s[2]} for s in sectors]},
        },
    },
    "actions": actions,
    "actionGroups": [{"id": 0, "name": "Claude Code", "actionIds": [a["id"] for a in actions]}],
    "multiactions": [],
    "multiactionGroups": [],
    "smartActions": [],
    "smartActionGroups": [],
}

# Checks: same shape as the device, every KA resolves, modifiers balanced.
assert [len(r) for r in base] == [2, 4, 4, 3]
assert [len(r) for r in encoders] == [3]
used = {c["keycode"] for r in base for c in r} | {c["keycode"] for c in encoders[0]} | {s[0] for s in sectors}
ids = {f"KA_{a['id']}" for a in actions}
assert {u for u in used if u.startswith("KA_")} == ids, "every action is bound exactly as defined"
assert len(sectors) == 8
for a in actions:
    held = []
    for i in a["keyInputs"]:
        if i["actionType"] == 1:
            held.append(i["keycode"])
        elif i["actionType"] == 0:
            assert held.pop() == i["keycode"]
    assert not held

os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
with open(out, "w") as f:
    json.dump(doc, f, indent=2, ensure_ascii=False)
    f.write("\n")
print("wrote", out, "actions", len(actions), "bound", len(used))
