"""Checks examples/claude-code-hooks.json and the jq merge in examples/merge-hooks.jq."""
import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
EXAMPLE = REPO / "examples" / "claude-code-hooks.json"
MERGE = REPO / "examples" / "merge-hooks.jq"

# event: (matcher, argument of cm2-state.sh)
EXPECTED = {
    "UserPromptSubmit": (None, "running"),
    "PostToolUse": (None, "running"),
    "PostToolUseFailure": (None, "running"),
    "PostToolBatch": (None, "running"),
    "PermissionRequest": (None, "waiting"),
    "PreToolUse": ("AskUserQuestion", "waiting"),
    "Stop": (None, "done"),
    "StopFailure": (None, "error"),
    "Notification": ("idle_prompt", "clear"),
    "SessionEnd": (None, "end"),
}


class HooksExample(unittest.TestCase):
    def test_every_event_runs_the_hook_with_its_state(self):
        hooks = json.loads(EXAMPLE.read_text())["hooks"]
        self.assertEqual(set(hooks), set(EXPECTED))
        for event, (matcher, state) in EXPECTED.items():
            self.assertEqual(len(hooks[event]), 1, event)
            group = hooks[event][0]
            self.assertEqual(group.get("matcher"), matcher, event)
            self.assertEqual(group["hooks"], [{
                "type": "command",
                "command": f'bash "$HOME/.claude/hooks/cm2-state.sh" {state}',
                "timeout": 2,
            }], event)

    def test_states_are_the_ones_the_hook_script_handles(self):
        script = (REPO / "lights" / "cm2-state.sh").read_text()
        for state in {s for _, s in EXPECTED.values()} - {"running"}:
            self.assertRegex(script, rf"\b{state}\b[^\n]*\)", state)


@unittest.skipUnless(shutil.which("jq"), "jq is not installed")
class MergeHooks(unittest.TestCase):
    def merge(self, settings):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "settings.json"
            path.write_text(json.dumps(settings))
            result = subprocess.run(["jq", "-s", "-f", str(MERGE), str(path), str(EXAMPLE)],
                                    capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_keeps_other_settings_and_hooks(self):
        other = {"matcher": "Bash", "hooks": [{"type": "command", "command": "echo other"}]}
        settings = {"model": "example", "permissions": {"allow": ["Read"]},
                    "hooks": {"PreToolUse": [other], "SessionStart": [{"hooks": [{"type": "command", "command": "true"}]}]}}
        merged = self.merge(settings)
        self.assertEqual(merged["model"], "example")
        self.assertEqual(merged["permissions"], {"allow": ["Read"]})
        self.assertEqual(merged["hooks"]["SessionStart"], settings["hooks"]["SessionStart"])
        self.assertEqual(merged["hooks"]["PreToolUse"][0], other)
        self.assertEqual(len(merged["hooks"]["PreToolUse"]), 2)
        example = json.loads(EXAMPLE.read_text())["hooks"]
        for event in EXPECTED:
            self.assertIn(example[event][0], merged["hooks"][event])

    def test_merging_twice_adds_nothing(self):
        once = self.merge({})
        self.assertEqual(self.merge(once), once)


if __name__ == "__main__":
    unittest.main(verbosity=2)
