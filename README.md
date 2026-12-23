# Super Prompt

Turn a rough request into a plan an AI agent can execute and verify. Super Prompt asks about decisions that matter, checks the plan for gaps, and waits for you to choose when work begins.

> Super prompt safe: I have years of photos in overlapping folders. Help me organize them without losing an original.

A useful first question is whether two photos with identical contents but different names should stay separate. A useful completion check is whether every original still exists and matches its pre-migration checksum. Super Prompt puts both decisions and checks into the plan.

## Try it

- **Any chat model** — Paste [the standalone prompt](SUPER-PROMPT.md) into a new chat and add your request below it. No installer is needed. Behavior depends on the model.
- **Codex on Windows** — Follow [the setup guide](CODEX.md) for the skill, Python submission hook, PowerShell installer and uninstall instructions.
- **Another agent or IDE** — Give your AI [the adaptation guide](ADAPT.md) and this repository. It can map the workflow to the features your host actually provides.

## Pick a mode

| Start your message with | What the plan covers |
|---|---|
| `Super prompt:` | Decisions, milestones and evidence of completion |
| `Super prompt fast:` | A shorter plan with the essential checks |
| `Super prompt autonomous:` | Routine decisions, checkpoints and recovery within scope |
| `Super prompt safe:` | Preservation, reversible changes and rollback |
| `Super prompt review:` | An audit with evidence and recommendations, without changing the target |
| `Super prompt fix:` | Diagnosis, scoped repairs and regression checks |

Every mode starts with planning. Answer follow-up questions normally. Changing a requirement invalidates the previous plan. Once the latest **SUPER GOAL** is ready, you can ask the agent to implement it or take it to another tool.

## What has been tested

The Codex package has 14 router tests, 20 Windows installation fixtures 12 subprocess checks and 3 checks for portable prompt structure, mode coverage and links. See [test instructions](CODEX.md#test-and-evidence) and [behavioral scenarios](evaluations/cases.md). Native UI controls, persistent goals and other hosts require separate verification. The standalone prompt is a portable adaptation. Model behavior has yet to be evaluated across providers.

## License

[MIT](LICENSE). You can use, modify and redistribute Super Prompt with the included license notice.
