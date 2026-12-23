# Explicit handoff

Read when the user chooses Implement plan, Set as goal - Super prompt recommended, or clearly requests the equivalent after a finalized plan. Do not execute these instructions merely because this file was read.

## Shared gate

1. Resolve the latest finalized SUPER GOAL from this chat. Check that no later requirements made it stale and Readiness is READY. If it is stale, refine and replace it before executing; clarify only when the missing decision materially matters.
2. Confirm a clear user-selected action exists. Printing a goal, "looks good," or acknowledging an answer is not automatically a request to execute it. A direct request such as "implement this finalized plan" is sufficient authorization within that plan's scope.
3. Respect actual native Plan Mode. While a developer/client restriction still forbids mutation, do not save files, create a Goal, install, or execute. Record the already selected pending action in conversation context and explain how the user can leave native Plan Mode. After the actual restriction ends, continue that selected action without asking for authorization again.
4. Keep this chat and its project context. Do not create, message, or fork another chat without explicit user authorization. Do not expand the user's task, authority, or budget.

## Implement plan

Begin ordinary execution of the latest finalized goal in the same chat. Do not call create_goal. Use the plan's checks, phases, reporting, and scope boundaries. A final report is evidence-based; do not claim success from a scaffold or a passing unrelated test.

## Set as goal - Super prompt recommended

This choice explicitly requests BOTH persistent Goal activation AND execution.

1. Use get_goal if available before activation. If any unfinished Goal is present, identify it and ask the user how to handle the conflict. Do not overwrite it, clear it, or mark it complete just to free the slot. If the matching goal is already active due to an uncertain earlier activation, use that verified state rather than creating a duplicate. If get_goal is unavailable, use another supported authoritative state/readback surface; if none is available, leave automatic activation pending and provide the manual /goal fallback instead of guessing state or pretending verification occurred.
2. Save the exact latest finalized goal's Markdown, excluding presentation wrappers and action controls, under the current workspace's `outputs/super-prompt-goals/<UTC timestamp>-<unique suffix>/SUPER_GOAL.md`. Use a collision-resistant directory; never overwrite an earlier snapshot. This write is allowed only after explicit handoff and outside enforced native Plan Mode. Include all ten sections unchanged. Verify the written file against the finalized goal before creating anything.
3. Compose an objective shorter than 3,500 characters. Identify the concrete desired result, the absolute plan path, and the verification finish line. Example: `Read <absolute SUPER_GOAL.md path> and execute the complete finalized plan. Deliver <concrete result> while preserving its locked decisions and authorized scope. Complete only when all required acceptance criteria in that file are verified; report unfinished or blocked work honestly.` Never silently truncate the full plan. The persistent objective points to the preserved full plan; it must not replace it with a weaker task.
4. Call the available native create_goal tool only now. Omit token_budget unless the user explicitly supplied one. Do not change model, permissions, lifecycle settings, or budget limits as part of this action.
5. Read Goal state back using get_goal or the supported authoritative state/readback surface established in step 1. Verify that the resulting objective points to the exact saved plan and the Goal is active. If the creation result is uncertain or interrupted, inspect state before retrying; do not blindly call create_goal again.
6. Begin executing the plan within current permissions and host rules. Follow the native tool's lifecycle/blocked/completion requirements. Mark complete only after evidence proves the full goal. Exhausted budget is not success.

If native activation or state/readback tools are unavailable, preserve the plan snapshot and provide an equivalent concise `/goal` instruction that points to its absolute path. Explain that activation is still pending; do not report an active Goal or start unrelated work. A snapshot without confirmed activation is a saved plan, not an active Goal.

## Compatibility

Native Goal commands document a 4,000-character objective limit, so the compact file-pointer objective stays below that boundary. The exact tool schema can differ by host; use available supported tools, never invented APIs. Skill/hook context does not bypass actual native mode or approval policy.
