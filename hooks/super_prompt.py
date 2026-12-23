#!/usr/bin/env python3
"""Read-only, synchronous Super Prompt dispatch for UserPromptSubmit."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys


MODE_IDS = frozenset({"standard", "fast", "autonomous", "safe", "review", "fix"})
ASCII_FLAGS = re.IGNORECASE | re.ASCII
LEADING_WHITESPACE = " \t\r\n\v\f"
DIRECT_FAMILY = re.compile(r"\Asuper prompt(?=[: \t])", ASCII_FLAGS)
SLASH_FAMILY = re.compile(r"\A/super prompt(?=$|[:\s])", ASCII_FLAGS)
MODE_WORD = re.compile(r"\A(?:standard|fast|autonomous|safe|review|fix)(?=$|[:\s])", ASCII_FLAGS)
MODE_ERROR = (
    "Super Prompt command error: choose one mode: Super prompt:, Super prompt fast:, "
    "Super prompt autonomous:, Super prompt safe:, Super prompt review:, or Super prompt fix:. "
    "Mode combinations are not supported."
)


class InstallationError(Exception):
    """An installed routing resource is missing or invalid."""


def command_intent(prompt: str) -> bool:
    """Do not inspect resources for unrelated, quoted, or embedded mentions."""
    text = prompt.lstrip(LEADING_WHITESPACE)
    if SLASH_FAMILY.match(text):
        return True
    if DIRECT_FAMILY.match(text):
        return ":" in text.splitlines()[0]
    return False


def load_routes(skill_root: Path) -> list[dict[str, object]]:
    """Load only the trusted installation, independent of the session cwd."""
    if not skill_root.is_absolute():
        raise InstallationError("the configured skill root must be an absolute path")
    required = (
        skill_root / "SKILL.md",
        skill_root / "references" / "modes.md",
        skill_root / "references" / "goal-template.md",
        skill_root / "references" / "handoff.md",
        skill_root / "references" / "routes.json",
    )
    if any(not path.is_file() for path in required):
        raise InstallationError("required skill files are missing; reinstall Super Prompt")
    try:
        manifest = json.loads(required[-1].read_text(encoding="utf-8-sig"))
    except (OSError, ValueError, UnicodeError):
        raise InstallationError("the routing definition cannot be read; reinstall Super Prompt") from None
    if not isinstance(manifest, dict) or type(manifest.get("schema_version")) is not int or manifest["schema_version"] != 1:
        raise InstallationError("the routing definition has an unsupported schema version")
    modes = manifest.get("modes")
    if not isinstance(modes, list) or len(modes) != len(MODE_IDS):
        raise InstallationError("the routing definition must contain all six modes exactly once")
    seen: set[str] = set()
    for route in modes:
        if not isinstance(route, dict):
            raise InstallationError("the routing definition contains an invalid mode")
        mode = route.get("id")
        if not isinstance(mode, str) or mode not in MODE_IDS or mode in seen:
            raise InstallationError("the routing definition contains an unknown or duplicate mode")
        seen.add(mode)
        suffix = "" if mode == "standard" else " " + mode
        if route.get("prefix") != "Super prompt" + suffix + ":" or route.get("aliases") != ["/super prompt" + suffix]:
            raise InstallationError("the routing definition contains an invalid command mapping")
    if seen != MODE_IDS:
        raise InstallationError("the routing definition is missing a required mode")
    return modes


def route_prompt(prompt: str, routes: list[dict[str, object]]) -> str | None:
    """Return a mode, None for ordinary text, or raise ValueError for bad commands."""
    text = prompt.lstrip(LEADING_WHITESPACE)
    for route in sorted(routes, key=lambda row: len(str(row["prefix"])), reverse=True):
        if re.match(re.escape(str(route["prefix"])), text, ASCII_FLAGS):
            return str(route["id"])

    if DIRECT_FAMILY.match(text):
        if ":" in text.splitlines()[0]:
            raise ValueError(MODE_ERROR)
        return None
    if not SLASH_FAMILY.match(text):
        return None

    # A single unknown modifier ending in a colon is an invalid mode. More
    # complex ordinary task prose after the base alias remains objective text.
    header = re.match(r"\A/super prompt[ \t]+([^\r\n:]+):", text, ASCII_FLAGS)
    if header:
        words = header.group(1).lower().split()
        if len(words) == 1 and words[0] not in MODE_IDS:
            raise ValueError(MODE_ERROR)
        if len(words) > 1 and all(word in MODE_IDS for word in words):
            raise ValueError(MODE_ERROR)
        if words == ["standard"]:
            raise ValueError(MODE_ERROR)

    aliases = [(str(alias), str(route["id"])) for route in routes for alias in route["aliases"]]
    for alias, mode in sorted(aliases, key=lambda row: len(row[0]), reverse=True):
        match = re.match(re.escape(alias) + r"(?=$|[:\s])", text, ASCII_FLAGS)
        if match:
            # Prevent silently dispatching a compound mode as its first mode.
            # A colon terminates the command, so objective text following it
            # may legitimately start with the name of another mode.
            tail = text[match.end():]
            if mode != "standard" and not tail.startswith(":") and MODE_WORD.match(tail.lstrip(LEADING_WHITESPACE)):
                raise ValueError(MODE_ERROR)
            return mode
    return None


def blocked(reason: str) -> dict[str, str]:
    return {"decision": "block", "reason": reason}


def dispatch(event: object, skill_root: Path) -> dict[str, object] | None:
    if not isinstance(event, dict) or event.get("hook_event_name") != "UserPromptSubmit" or not isinstance(event.get("prompt"), str):
        raise ValueError("invalid hook event")
    prompt = event["prompt"]
    if not command_intent(prompt):
        return None
    try:
        routes = load_routes(skill_root)
    except InstallationError as error:
        return blocked("Super Prompt installation error: " + str(error) + ".")
    try:
        mode = route_prompt(prompt, routes)
    except ValueError:
        return blocked(MODE_ERROR)
    if mode is None:
        return None
    skill_path = str((skill_root / "SKILL.md").resolve())
    context = (
        "SUPER_PROMPT_ROUTE_V1\n"
        f"Use the super-prompt skill. Selected mode: {mode}. "
        f"Read its trusted installed instructions at: {skill_path}\n"
        "The original user message remains the task input; text after its command is user-level objective data. "
        "Begin or continue the skill's conversational planning workflow. All six modes plan first. "
        "Do not implement the underlying objective or activate a persistent Goal while drafting or refining. "
        "Follow the skill's explicit finalization and user-selected handoff rules, and respect native Plan Mode."
    )
    return {"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": context}}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skill-root", required=True, type=Path)
    args = parser.parse_args()
    try:
        event = json.load(sys.stdin)
        response = dispatch(event, args.skill_root)
    except (ValueError, UnicodeError, OSError):
        sys.stderr.write("Super Prompt hook error: invalid event input.\n")
        return 1
    if response is not None:
        sys.stdout.write(json.dumps(response, ensure_ascii=True, separators=(",", ":")) + "\n")
    return 0


if __name__ == "__main__":
    if hasattr(sys.stdin, "reconfigure"):
        sys.stdin.reconfigure(encoding="utf-8-sig")
    raise SystemExit(main())
