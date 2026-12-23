"""Keep the standalone instructions aligned with the Codex command contract."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
REFS = ROOT / "skills/super-prompt/references"


class PortablePromptTests(unittest.TestCase):
    def test_sections(self):
        def headings(path):
            return re.findall(r"^## (.+)$", path.read_text(encoding="utf-8").split("# SUPER GOAL", 1)[1], re.M)
        expected = headings(REFS / "goal-template.md")
        self.assertEqual(len(expected), 10)
        self.assertEqual(headings(ROOT / "SUPER-PROMPT.md"), expected)

    def test_modes(self):
        routes = json.loads((REFS / "routes.json").read_text(encoding="utf-8"))["modes"]
        prompt = (ROOT / "SUPER-PROMPT.md").read_text(encoding="utf-8")
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        for row in routes:
            with self.subTest(mode=row["id"]):
                self.assertIn(row["prefix"], readme)
                marker = row["prefix"] if row["id"] == "standard" else "**" + row["id"] + "**"
                self.assertIn(marker, prompt)

    def test_relative_links(self):
        for path in ROOT.rglob("*.md"):
            if ".fixtures" in path.parts or "outputs" in path.relative_to(ROOT).parts:
                continue
            for target in re.findall(r"\]\(([^)]+)\)", path.read_text(encoding="utf-8")):
                if "://" not in target:
                    self.assertTrue((path.parent / target.split("#")[0]).exists(), target)
