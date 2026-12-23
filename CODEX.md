# Super Prompt v1 for Codex

Turn a rough idea into a precise, phased execution goal through a conversation.

Super Prompt is a Codex skill plus a small local prefix hook. The skill investigates relevant context, asks useful questions, and produces a complete SUPER GOAL. The hook recognizes the command and directs Codex to the skill. It does not implement the project, switch native modes, or change permissions.

## Commands

| Command | Worker goal |
|---|---|
| `Super prompt:` | Thorough standard planning; the default. |
| `Super prompt fast:` | Shorter refinement and output with essential constraints and verification intact. |
| `Super prompt autonomous:` | Persistence, independent routine decisions, checkpoints, and recovery within scope. |
| `Super prompt safe:` | Preservation, reversible work, appropriate rollback, and clear authorization. |
| `Super prompt review:` | Audit existing work and report findings; no repairs. |
| `Super prompt fix:` | Audit, plan repairs, implement authorized repairs, and verify. |

All modes start with planning. Continue answering questions normally; the prefix is not required on each reply. Change a requirement and the plan is revised. Say stop to halt, then explicitly resume when ready.

Use `$super-prompt` for explicit skill invocation when the hook is unavailable. The parser also accepts `/super prompt` and its mode variants as text aliases, but native slash handling may intercept them before the hook. Parser support does not establish live slash-menu support; verify dispatch in the target host. A raw pasted prompt beginning with a valid command activates it; wrap examples in quotes, a code fence, or a blockquote to discuss them instead.

## Final choices

A ready plan has ten labeled parts and specific execution phases. It offers:

1. **Implement plan**: execute the latest finalized plan in this chat without creating a persistent Goal.
2. **Set as goal - Super prompt recommended**: save the full latest plan, create and verify a native persistent Goal pointing to it, then begin execution in this chat.

Neither happens merely because a plan is printed. If native Plan Mode still applies, the chosen action remains pending until you leave that mode through Codex's native UI. The skill cannot override it. An unfinished existing Goal must be resolved before another is activated. No token budget is invented.

The native objective is kept below 3,500 characters and points to the exact full plan under the current workspace's `outputs/super-prompt-goals`. The detail is preserved rather than cut down to fit the Goal field.

## Install on Windows

Prerequisites: a local Codex host with skills and UserPromptSubmit command hooks, PowerShell 7, and Python 3 capable of running the hook. Installation was tested in PowerShell 7.6.5; Windows PowerShell 5.1 is unverified. No MCP server, paid API, or background service is required. Runtime hook code uses only Python's standard library.

From the extracted package folder:

```powershell
& .\scripts\install.ps1 -DryRun
& .\scripts\install.ps1
```

If the shell lacks a usable USERPROFILE or Python discovery, supply actual installation paths:

```powershell
& .\scripts\install.ps1 -UserProfileRoot 'C:\Users\YourName' -CodexHome 'C:\Users\YourName\.codex' -PythonExe 'C:\Path\To\python.exe'
```

The installer uses the documented user-wide skill directory `.agents/skills/super-prompt`, installs the hook under the selected Codex home, and merges one owned UserPromptSubmit entry into hooks.json. It preserves unrelated hook/config entries, backs up changes, refuses unknown collisions, and does not modify trust or approval policy. Reinstalling updates the owned installation without duplicate entries. A legacy skill with the same name must be resolved instead of creating a duplicate.

After installation, open a fresh local Codex session. Review and trust the exact hook definition using `/hooks` or the host's supported hook-review UI. Restart the host if discovery has not refreshed. Changed definitions may require renewed review. Installation is not proof of trust or runtime readiness.

Local command hooks do not run under cloud orchestration, even if tools execute locally. In such a host use explicit skill invocation where available. Automatic skill selection is model-based; deterministic prefix detection does not make model compliance a security boundary.

## Remove

```powershell
& .\scripts\uninstall.ps1
```

Use the same UserProfileRoot/CodexHome arguments if you installed with overrides. Removal affects only the receipt-owned entry and unmodified owned files. User-modified files are retained with a warning. Existing unrelated hooks and trust settings remain intact; backups remain for recovery.

## Examples

These are fictional starting requests; the skill asks for material missing details instead of inventing them.

```text
Super prompt: I run a little bike repair shop and lose track of jobs. I want a simple tracker, maybe something I can use on my phone, but I haven't worked out the details.
Super prompt fast: Plan a small change so my fictional task list can filter completed items.
Super prompt autonomous: Turn my existing fictional puzzle prototype into a playable milestone. Keep its art direction and debug problems until the agreed tests pass.
Super prompt safe: Plan migrating my fictional inventory file while preserving the original and checking that every record survives.
Super prompt review: Audit my fictional booking app and report broken flows and missing checks. Do not repair it.
Super prompt fix: Audit my fictional booking app, plan repairs for the broken booking flow, repair it, and verify existing cancellation behavior.
```

## Test and evidence

Run Python router tests from the package root:

```powershell
python -m unittest discover -s tests -p 'test_*.py' -v
& .\tests\test_installation.ps1
```

Installer tests use disposable roots; they do not install into your real profile. The authoring validator is the external skill-creator quick_validate.py; it requires PyYAML only in the isolated development environment, not in the installed hook runtime.

See `evaluations/cases.md` for manual checks. Run `python tests/hook_smoke.py` to check each prefix from two working directories. These checks do not exercise live host dispatch or persistent Goals.

## Troubleshooting

- **No activation:** verify local orchestration, hook configuration/trust, installed skill path, and the interpreter command. Try explicit `$super-prompt` invocation.
- **Alias intercepted:** use `Super prompt:`; do not assume a custom native `/super` command exists.
- **Missing resources:** repair/reinstall the owned package. A recognized command blocks rather than falling into project implementation.
- **Goal already exists:** choose how to handle it through native controls. The skill cannot silently clear it.
- **Goal tools absent:** use the saved full plan and provided `/goal` instruction. Activation remains pending until verified.
- **Long plan:** the full snapshot is preserved; only the native objective is compact.
- **Plan Mode still active:** leave it through the host UI. Your selected handoff is retained.
