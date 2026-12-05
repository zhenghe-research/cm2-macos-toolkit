import json, sys

# Merges a layer file into a keymap.json read from the device: keys, the encoder row (the dial:
# turn left, turn right, press), the joystick sectors (the 8-way joystick), the macros they use
# and the layer's macro group. Layer lights and names stay as they are on the device.
layer_path, device_path, out_path = sys.argv[1:4]
source = json.load(open(layer_path))
device = json.load(open(device_path))

assert source["keyboard"] == "creator_micro_v2"
assert len(device["profiles"]) == 1 and len(device["profiles"][0]["layers"]) == 1
profile = device["profiles"][0]
layer = profile["layers"][0]
assert layer["name"] == source["layer"]["name"], "rename the layer through Input, not here"

# Refuse a device layout of another shape, so nothing on the device is dropped silently.
layout = source["layer"]["layout"]
current = layer["layout"]
assert [len(r) for r in current["keymap"]] == [len(r) for r in layout["base"]], "key rows differ"
assert [len(r) for r in current["encoders"]] == [len(r) for r in layout["encoders"]], "encoder rows differ"
assert len(current["joystick"]["sectors"]) == len(layout["joystick"]["sectors"]) == 8
assert all(set(s) == {"k", "a1", "a2"} for s in current["joystick"]["sectors"]), "unknown sector fields"
codes = [c for r in current["keymap"] + current["encoders"] for c in r] + [s["k"] for s in current["joystick"]["sectors"]]
bound = {int(c[4:]) for c in codes if c.startswith("KA_A")}
assert set(profile["macrosUsed"]) == bound, "macrosUsed lists macros this layer does not bind"
groups = [g for g in device["macrosGroups"] if g["name"] == source["actionGroups"][0]["name"]]
assert groups, "no macro group named after the layer"

ids = {}
added = []
for action in source["actions"]:
    steps = [{"kc": i["keycode"], "delay": i["delay"], "act": i["actionType"]} for i in action["keyInputs"]]
    # The device keeps old macros with the same name, so match the steps too and take the newest.
    same = [m["id"] for m in device["macros"] if m["name"] == action["name"] and m["actions"] == steps]
    if same:
        ids[f"KA_{action['id']}"] = max(same)
        continue
    new = max((m["id"] for m in device["macros"]), default=0) + 1
    device["macros"].append({"id": new, "name": action["name"], "color": action["color"], "icon": action["icon"], "actions": steps})
    ids[f"KA_{action['id']}"] = new
    added.append(new)


def code(key):
    return f"KA_A{ids[key]}" if key.startswith("KA_") else key


current["keymap"] = [[code(c["keycode"]) for c in row] for row in layout["base"]]
current["encoders"] = [[code(c["keycode"]) for c in row] for row in layout["encoders"]]
current["joystick"]["sectors"] = [{**s, "k": code(s["k"])} for s in layout["joystick"]["sectors"]]
profile["macrosUsed"] = sorted(ids.values())
groups[-1]["actionIds"] += added

# ASCII output: Input escapes non-ASCII characters the same way before writing keymap.json.
with open(out_path, "w") as f:
    f.write(json.dumps(device, separators=(",", ":")))
print("macros bound", len(ids), "added", added)
