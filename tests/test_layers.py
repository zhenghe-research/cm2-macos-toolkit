"""Tests for layers/build_layer.py and layers/apply_layer.py with synthetic keymaps."""
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
sys.path.insert(0, str(HERE))
import fixtures  # noqa: E402

PY = [sys.executable, "-I", "-B"]
BUILD = REPO / "layers" / "build_layer.py"
APPLY = REPO / "layers" / "apply_layer.py"
LAYER = REPO / "layers" / "claude-code-layer.json"
KEYCODE = re.compile(r"^K[CA]_[A-Z0-9_]+$")


def run(*args, cwd=None):
    return subprocess.run([*PY, *map(str, args)], capture_output=True, text=True, cwd=cwd)


class BuildLayer(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_committed_layer_matches_the_builder(self):
        out = self.dir / "nested" / "layer.json"
        result = run(BUILD, out)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(out.read_bytes(), LAYER.read_bytes(), "rebuild layers/claude-code-layer.json")

    def test_bare_file_name_is_accepted(self):
        result = run(BUILD, "layer.json", cwd=self.dir)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.dir / "layer.json").is_file())

    def test_layer_shape_and_bindings(self):
        doc = json.loads(LAYER.read_text())
        layout = doc["layer"]["layout"]
        self.assertEqual(doc["keyboard"], "creator_micro_v2")
        self.assertEqual([len(r) for r in layout["base"]], [2, 4, 4, 3])
        self.assertEqual([len(r) for r in layout["encoders"]], [3])
        self.assertEqual(len(layout["joystick"]["sectors"]), 8)
        codes = [c["keycode"] for r in layout["base"] + layout["encoders"] for c in r]
        codes += [s["k"] for s in layout["joystick"]["sectors"]]
        for code in codes:
            self.assertRegex(code, KEYCODE)
        bound = {c for c in codes if c.startswith("KA_")}
        self.assertEqual(bound, {f"KA_{a['id']}" for a in doc["actions"]})
        self.assertEqual(doc["actionGroups"][0]["actionIds"], [a["id"] for a in doc["actions"]])
        for action in doc["actions"]:
            held = []
            for step in action["keyInputs"]:
                self.assertRegex(step["keycode"], KEYCODE)
                if step["actionType"] == 1:
                    held.append(step["keycode"])
                elif step["actionType"] == 0:
                    self.assertEqual(held.pop(), step["keycode"])
            self.assertEqual(held, [], action["name"])
        self.assertTrue(LAYER.read_text().isascii())


class ApplyLayer(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.layer = json.loads(LAYER.read_text())

    def tearDown(self):
        self.tmp.cleanup()

    def apply(self, device, name="out.json"):
        device_path = self.dir / f"device-{name}"
        device_path.write_text(json.dumps(device, separators=(",", ":")))
        out = self.dir / name
        result = run(APPLY, LAYER, device_path, out)
        return result, out

    def steps(self, action):
        return [{"kc": i["keycode"], "delay": i["delay"], "act": i["actionType"]} for i in action["keyInputs"]]

    def test_merge_binds_every_control(self):
        device = fixtures.make_device()
        result, out = self.apply(device)
        self.assertEqual(result.returncode, 0, result.stderr)
        merged = json.loads(out.read_text())
        self.assertTrue(out.read_text().isascii())
        profile = merged["profiles"][0]
        layer = profile["layers"][0]
        layout = self.layer["layer"]["layout"]
        by_id = {m["id"]: m for m in merged["macros"]}
        self.assertEqual(len(merged["macros"]), len(self.layer["actions"]))
        names = {f"KA_{a['id']}": a for a in self.layer["actions"]}

        def resolve(code):
            if code.startswith("KA_A"):
                return by_id[int(code[4:])]["name"]
            return code

        def source(code):
            return names[code]["name"] if code.startswith("KA_") else code

        self.assertEqual([[resolve(c) for c in r] for r in layer["layout"]["keymap"]],
                         [[source(c["keycode"]) for c in r] for r in layout["base"]])
        self.assertEqual([[resolve(c) for c in r] for r in layer["layout"]["encoders"]],
                         [[source(c["keycode"]) for c in r] for r in layout["encoders"]])
        self.assertEqual([resolve(s["k"]) for s in layer["layout"]["joystick"]["sectors"]],
                         [source(s["k"]) for s in layout["joystick"]["sectors"]])
        self.assertEqual(profile["macrosUsed"], sorted(by_id))
        self.assertEqual(sorted(merged["macrosGroups"][0]["actionIds"]), sorted(by_id))
        self.assertEqual(layer["lights"], device["profiles"][0]["layers"][0]["lights"], "layer lights are kept")
        self.assertEqual(layer["name"], "Claude Code")
        for action in self.layer["actions"]:
            macro = next(m for m in merged["macros"] if m["name"] == action["name"])
            self.assertEqual(macro["actions"], self.steps(action))

    def test_second_merge_is_a_no_op(self):
        first, out = self.apply(fixtures.make_device())
        self.assertEqual(first.returncode, 0, first.stderr)
        second, out2 = self.apply(json.loads(out.read_text()), name="again.json")
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertIn("added []", second.stdout)
        self.assertEqual(out2.read_bytes(), out.read_bytes())

    def test_same_name_and_steps_reuses_the_newest_macro(self):
        action = self.layer["actions"][0]
        old = {"id": 7, "name": action["name"], "color": "#000000", "icon": "x", "actions": self.steps(action)}
        newest = dict(old, id=40)
        changed = dict(old, id=41, actions=[{"kc": "KC_Z", "delay": 0, "act": 2}])
        result, out = self.apply(fixtures.make_device(macros=[old, newest, changed]))
        self.assertEqual(result.returncode, 0, result.stderr)
        merged = json.loads(out.read_text())
        layer = merged["profiles"][0]["layers"][0]
        bound = {c for r in layer["layout"]["keymap"] + layer["layout"]["encoders"] for c in r}
        bound |= {s["k"] for s in layer["layout"]["joystick"]["sectors"]}
        self.assertIn("KA_A40", bound)
        self.assertNotIn("KA_A7", bound)
        self.assertNotIn("KA_A41", bound, "a macro with other steps is not reused")
        self.assertEqual(len(merged["macros"]), 3 + len(self.layer["actions"]) - 1)

    def refused(self, device, message):
        result, out = self.apply(device)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(message, result.stderr)
        self.assertFalse(out.exists(), "nothing is written when the merge is refused")

    def test_refuses_other_key_rows(self):
        self.refused(fixtures.make_device(rows=(2, 4, 4, 2)), "key rows differ")

    def test_refuses_other_encoder_rows(self):
        self.refused(fixtures.make_device(encoders=(2,)), "encoder rows differ")

    def test_refuses_another_layer_name(self):
        self.refused(fixtures.make_device(name="Other"), "rename the layer through Input")

    def test_refuses_unlisted_bound_macros(self):
        keymap = [["KA_A5", "KC_A"], ["KC_A"] * 4, ["KC_A"] * 4, ["KC_A"] * 3]
        self.refused(fixtures.make_device(keymap=keymap), "macrosUsed lists macros")

    def test_refuses_a_missing_macro_group(self):
        self.refused(fixtures.make_device(group="Something else"), "no macro group named after the layer")

    def test_refuses_more_than_one_layer(self):
        device = fixtures.make_device()
        device["profiles"][0]["layers"].append(json.loads(json.dumps(device["profiles"][0]["layers"][0])))
        result, out = self.apply(device)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(out.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
