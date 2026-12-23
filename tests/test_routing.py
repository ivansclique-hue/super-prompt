"""Subprocess checks of the hook's real stdin/stdout and resource contract."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


HOOK = Path(__file__).resolve().parents[1] / "hooks" / "super_prompt.py"
EXPECTED = {
    "standard": ("Super prompt:", "/super prompt"),
    "fast": ("Super prompt fast:", "/super prompt fast"),
    "autonomous": ("Super prompt autonomous:", "/super prompt autonomous"),
    "safe": ("Super prompt safe:", "/super prompt safe"),
    "review": ("Super prompt review:", "/super prompt review"),
    "fix": ("Super prompt fix:", "/super prompt fix"),
}


class HookRoutingTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="super prompt routing ")
        self.addCleanup(self.temp.cleanup)
        self.skill_root = Path(self.temp.name) / "skill path with spaces"
        self.references = self.skill_root / "references"
        self.references.mkdir(parents=True)
        (self.skill_root / "SKILL.md").write_text("---\nname: super-prompt\ndescription: fixture\n---\n", encoding="utf-8")
        (self.references / "modes.md").write_text("Fixture modes.\n", encoding="utf-8")
        (self.references / "goal-template.md").write_text("Fixture template.\n", encoding="utf-8")
        (self.references / "handoff.md").write_text("Fixture handoff.\n", encoding="utf-8")
        self.routes = {
            "schema_version": 1,
            "modes": [{"id": mode, "prefix": prefix, "aliases": [alias]} for mode, (prefix, alias) in EXPECTED.items()],
        }
        self.write_routes()

    def write_routes(self) -> None:
        (self.references / "routes.json").write_text(json.dumps(self.routes), encoding="utf-8")

    def invoke(self, prompt: str, *, root: Path | None = None) -> subprocess.CompletedProcess[str]:
        return self.invoke_raw(json.dumps({"hook_event_name": "UserPromptSubmit", "prompt": prompt}, ensure_ascii=False), root=root)

    def invoke_raw(self, data: str, *, root: Path | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(HOOK), "--skill-root", str(root or self.skill_root)],
            input=data, text=True, encoding="utf-8", capture_output=True, timeout=5,
            cwd=self.temp.name,
        )

    def assert_routed(self, prompt: str, mode: str) -> dict[str, object]:
        process = self.invoke(prompt)
        self.assertEqual(process.returncode, 0, process.stderr)
        self.assertEqual(process.stderr, "")
        response = json.loads(process.stdout)
        self.assertEqual(set(response), {"hookSpecificOutput"})
        detail = response["hookSpecificOutput"]
        self.assertEqual(detail["hookEventName"], "UserPromptSubmit")
        self.assertIn(f"Selected mode: {mode}.", detail["additionalContext"])
        self.assertIn(str((self.skill_root / "SKILL.md").resolve()), detail["additionalContext"])
        self.assertNotIn("updatedInput", process.stdout)
        self.assertNotIn("prompt", detail)
        self.assertLess(len(detail["additionalContext"]), 1500)
        return response

    def assert_ignored(self, prompt: str, *, root: Path | None = None) -> None:
        process = self.invoke(prompt, root=root)
        self.assertEqual((process.returncode, process.stdout, process.stderr), (0, "", ""))

    def assert_blocked(self, prompt: str, expected: str = "command error") -> None:
        process = self.invoke(prompt)
        self.assertEqual(process.returncode, 0, process.stderr)
        self.assertEqual(process.stderr, "")
        response = json.loads(process.stdout)
        self.assertEqual(response["decision"], "block")
        self.assertIn(expected, response["reason"])
        self.assertNotIn("hookSpecificOutput", response)

    def test_all_colon_prefixes(self) -> None:
        for mode, (prefix, _) in EXPECTED.items():
            with self.subTest(mode=mode):
                self.assert_routed(prefix + "Design a fictional task tracker.", mode)

    def test_all_textual_slash_aliases(self) -> None:
        for mode, (_, alias) in EXPECTED.items():
            for delimiter in (":", " ", "\n", "\t"):
                with self.subTest(mode=mode, delimiter=delimiter):
                    self.assert_routed(alias + delimiter + "Design a task tracker.", mode)

    def test_case_leading_whitespace_multiline_and_unicode(self) -> None:
        self.assert_routed(" \t\r\nSuPeR pRoMpT FiX:\nInspect the café 測試 project.\nKeep originals.", "fix")
        self.assert_routed("\n\t/SUPER PROMPT AUTONOMOUS\nInspect the café 測試 project.", "autonomous")

    def test_empty_objectives_dispatch_for_skill_clarification(self) -> None:
        for mode, (prefix, alias) in EXPECTED.items():
            with self.subTest(mode=mode):
                self.assert_routed(prefix, mode)
                self.assert_routed(alias, mode)

    def test_no_objective_or_event_metadata_is_echoed(self) -> None:
        sentinel = "SECRET_OBJECTIVE_SENTINEL_42: $(Write-Output sensitive) `private` café 測試"
        process = self.invoke("Super prompt autonomous:" + sentinel)
        self.assertEqual(process.returncode, 0)
        for token in ("SECRET_OBJECTIVE_SENTINEL_42", "Write-Output", "sensitive", "private", "café", "測試"):
            self.assertNotIn(token, process.stdout + process.stderr)

    def test_ordinary_later_quoted_fenced_and_blockquote_mentions(self) -> None:
        cases = (
            "Build a fictional tracker.",
            "Tell me about Super prompt: syntax.",
            "Please use\nSuper prompt: later.",
            '"Super prompt: build a tracker"',
            "'Super prompt fix: repair the tracker'",
            "`Super prompt: build a tracker`",
            "```text\nSuper prompt: build a tracker\n```",
            "> Super prompt: build a tracker",
            "  > Super prompt fix: repair a tracker",
            "Super prompt is a skill we are discussing.",
            "Super prompt fast",  # A colon is required for the canonical form.
            "/super promptness: build a tracker",
            "ſuper prompt: build a tracker",  # No Unicode case-fold lookalikes.
        )
        for prompt in cases:
            with self.subTest(prompt=prompt):
                self.assert_ignored(prompt)

    def test_unknown_and_compound_modes_are_blocked(self) -> None:
        cases = (
            "Super prompt mystery: build a tracker",
            "Super prompt fastest: build a tracker",
            "Super prompt standard: build a tracker",
            "Super prompt fast safe: build a tracker",
            "Super prompt autonomous review: build a tracker",
            "/super prompt mystery: build a tracker",
            "/super prompt fastest: build a tracker",
            "/super prompt standard: build a tracker",
            "/super prompt fix safe: build a tracker",
            "/super prompt autonomous fast build a tracker",
        )
        for prompt in cases:
            with self.subTest(prompt=prompt):
                self.assert_blocked(prompt)

    def test_alias_longest_match_and_body_boundaries(self) -> None:
        self.assert_routed("/super prompt fix: safe storage cleanup", "fix")
        self.assert_routed("/super prompt fast plan this task", "fast")
        self.assert_routed("/super prompt build a tracker", "standard")
        self.assert_routed("/super prompt fastest route to the station", "standard")
        self.assert_routed("/super prompt fix use CSS: repair the panel", "fix")
        self.assert_routed("Super prompt: first request\nSuper prompt fix: quoted objective continuation", "standard")

    def test_missing_required_resources_block_only_invocations(self) -> None:
        for relative in ("SKILL.md", "references/modes.md", "references/goal-template.md", "references/handoff.md", "references/routes.json"):
            path = self.skill_root / relative
            original = path.read_bytes()
            path.unlink()
            try:
                with self.subTest(resource=relative):
                    self.assert_blocked("Super prompt: build a tracker", "installation error")
                    self.assert_ignored("Build a tracker normally.")
            finally:
                path.write_bytes(original)

    def test_unrelated_prompts_ignore_nonexistent_installation(self) -> None:
        self.assert_ignored("Explain parser syntax.", root=Path(self.temp.name) / "missing installation")

    def test_invalid_manifest_blocks(self) -> None:
        variants = (
            {"schema_version": 2, "modes": self.routes["modes"]},
            {"schema_version": True, "modes": self.routes["modes"]},
            {"schema_version": 1, "modes": self.routes["modes"][:-1]},
            {"schema_version": 1, "modes": self.routes["modes"][:-1] + [self.routes["modes"][0]]},
            {"schema_version": 1, "modes": [{"id": "standard", "prefix": "Super prompt:", "aliases": []}] + self.routes["modes"][1:]},
        )
        for variant in variants:
            with self.subTest(variant=variant):
                (self.references / "routes.json").write_text(json.dumps(variant), encoding="utf-8")
                self.assert_blocked("Super prompt: build a tracker", "installation error")
        (self.references / "routes.json").write_text("{broken JSON", encoding="utf-8")
        self.assert_blocked("Super prompt: build a tracker", "installation error")

    def test_malformed_events_fail_without_prompt_data(self) -> None:
        invalid = (
            "{SECRET_OBJECTIVE_SENTINEL_42",
            "[]",
            "null",
            '{"prompt":"SECRET_OBJECTIVE_SENTINEL_42"}',
            '{"hook_event_name":"Stop","prompt":"SECRET_OBJECTIVE_SENTINEL_42"}',
            '{"hook_event_name":"UserPromptSubmit","prompt":42}',
        )
        for data in invalid:
            with self.subTest(data=data):
                process = self.invoke_raw(data)
                self.assertEqual(process.returncode, 1)
                self.assertEqual(process.stdout, "")
                self.assertEqual(process.stderr, "Super Prompt hook error: invalid event input.\n")

    def test_resources_remain_unchanged(self) -> None:
        before = {str(path.relative_to(self.skill_root)): path.read_bytes() for path in self.skill_root.rglob("*") if path.is_file()}
        self.assert_routed("Super prompt safe: preserve the originals", "safe")
        after = {str(path.relative_to(self.skill_root)): path.read_bytes() for path in self.skill_root.rglob("*") if path.is_file()}
        self.assertEqual(before, after)

    def test_real_package_resources_and_routes(self) -> None:
        source_root = HOOK.parents[1] / "skills" / "super-prompt"
        for mode, (prefix, alias) in EXPECTED.items():
            for command in (prefix, alias + ":"):
                with self.subTest(mode=mode, command=command):
                    process = self.invoke(command + "Plan a fictional project.", root=source_root)
                    self.assertEqual((process.returncode, process.stderr), (0, ""))
                    detail = json.loads(process.stdout)["hookSpecificOutput"]
                    self.assertIn(f"Selected mode: {mode}.", detail["additionalContext"])
                    self.assertIn(str((source_root / "SKILL.md").resolve()), detail["additionalContext"])


if __name__ == "__main__":
    unittest.main()
