"""Synthetic device keymap.json for the tests. It has the fields apply_layer.py reads and no data
from a real device.

Usage: python3 -I tests/fixtures.py OUT [ROWS]   e.g. ROWS=2,4,4,2 for a layout of another shape
"""
import json
import sys


def make_device(name="Claude Code", rows=(2, 4, 4, 3), encoders=(3,), group="Claude Code",
                macros=(), keymap=None, macros_used=()):
    lights = {"effect": "solid", "brightness": 0.3, "speed": 0.5, "magic": 1, "color": "#336699"}
    return {
        "keyboard": "creator_micro_v2",
        "profiles": [{
            "name": "Default",
            "layers": [{
                "name": name,
                "lights": {"backlight": dict(lights), "underglow": dict(lights)},
                "layout": {
                    "keymap": keymap or [["KC_A"] * n for n in rows],
                    "encoders": [["KC_B"] * n for n in encoders],
                    "joystick": {"type": "RADIAL",
                                 "sectors": [{"k": "KC_C", "a1": i / 8, "a2": (i + 1) / 8} for i in range(8)]},
                },
            }],
            "macrosUsed": list(macros_used),
        }],
        "macros": [dict(m) for m in macros],
        "macrosGroups": [{"name": group, "actionIds": []}],
    }


if __name__ == "__main__":
    shape = tuple(int(n) for n in sys.argv[2].split(",")) if len(sys.argv) > 2 else (2, 4, 4, 3)
    with open(sys.argv[1], "w") as f:
        f.write(json.dumps(make_device(rows=shape), separators=(",", ":")))
