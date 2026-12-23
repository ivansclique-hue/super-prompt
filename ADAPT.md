# Adapt Super Prompt to another host

Paste this request into an agent that can read the repository. Replace the bracketed field.

> Adapt Super Prompt for [host and version]. Inspect the host's local conventions and this repository. Identify supported instruction files, event hooks, command handling, tool permissions and persistence. Use SUPER-PROMPT.md as the plain-chat baseline. Preserve the six routes and planning behavior in skills/super-prompt. Build a separate adapter in this checkout and document installation, removal, limitations and test results. Keep credentials and private configuration outside the repository. Do not install globally or publish changes. Report which checks you actually ran.

## Decisions for the adapter

| Host capability | Integration |
|---|---|
| Chat only | Supply the standalone prompt with the objective. Return the full plan for manual handoff. |
| Instruction or skill files | Map the [planning protocol](skills/super-prompt/SKILL.md), [modes](skills/super-prompt/references/modes.md) and [template](skills/super-prompt/references/goal-template.md) into the supported format. Replace host-specific action controls. |
| Submission events | Translate the host event and response formats. Use [routes.json](skills/super-prompt/references/routes.json) as the command map. Keep objective text out of logs and shell commands. |
| Persistent tasks | Follow the [handoff gates](skills/super-prompt/references/handoff.md). Check existing state, preserve the selected revision and verify activation. If readback is unavailable, report the handoff as pending. |

## Acceptance checks

1. Exercise all six modes with the same fictional project. Include mixed case, leading whitespace, quoted examples and invalid combinations.
2. Confirm an ordinary reply continues refinement. Change one requirement and verify that the previous revision cannot be executed.
3. Verify planning leaves the project unchanged. Compare review and fix using a disposable broken fixture.
4. Check that unavailable tools produce honest limitations. Record host version, model, observations and untested features.
5. If an installer exists, verify repeated installation and removal preserve unrelated settings. Use a temporary profile.

See [the evaluation cases](evaluations/cases.md) for additional scenarios. Submit only fictional examples and redacted results.
