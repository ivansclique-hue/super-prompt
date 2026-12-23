# Modes

Select one mode from routes.json. These instructions change the plan and future worker's behavior. All modes remain in conversational planning until explicit handoff.

## standard

Use the full ten-stage process with thorough, relevant investigation and plain questions. Plain `Super prompt:` and `$super-prompt` default here. Produce a detailed phased goal with concrete completion evidence. Permit ordinary authorized implementation choices in the future worker goal.

## fast

Inspect the narrowest useful context, ask only essential questions, and perform one compact critique pass before revising. Keep all ten final headings and five phase fields, with concise content. Retain consequential unknowns, locked choices, permission boundaries, acceptance checks, and honest completion conditions. This mode changes planning depth and output length; it does not select a service tier, model, or compute budget.

## autonomous

Add explicit worker instructions to continue through the planned phases, make routine low-risk decisions within scope, investigate failures, try meaningfully different approaches, test and repair its own work, and checkpoint completed milestones. Include a short progress/decision log when useful. Escalate exceptions rather than ordinary choices. Do not promise unlimited unattended operation or invent authority to publish, spend, delete, communicate, or widen scope. State budgets only if the user supplied them; never infer usage reset deadlines.

## safe

Prioritize preservation and reversible staging. Identify originals and source authority before changes. Add backups or rollback steps where the actual change warrants them, with restore verification. Identify consequential irreversible, external, or paid actions and carry forward their real authorization state. Do not add approval gates to ordinary reversible work already authorized. Define functional checks separately from subjective human acceptance or production evidence.

## review

Generate a worker goal to audit EXISTING WORK and report findings. Establish the review target, baseline, review dimensions, and evidence before finalizing. Ask only when the target or desired review scope cannot be discovered. The worker may inspect and run authorized checks, but must not repair or rewrite the target. Deliver prioritized findings with locations/evidence, impact, recommended remedies, and verification limitations. Incidental cache/test artifact writes are allowed only by the execution environment and original scope. If the user wants repairs, change to fix and refine the updated goal; do not imply repair authority in review mode.

Keep target preservation and chat-only findings distinct from Goal activation metadata. A selected Goal handoff may save the exact finalized plan under the executing workspace's outputs/super-prompt-goals and activate/read back the Goal; that exception does not authorize repairing the review target or writing an unwanted findings file. Do not carry a planning-only "no saved plans yet" condition into a permanent worker restriction that contradicts the offered Goal action.

## fix

Generate a worker goal to audit existing work, identify and prioritize issues, formulate a repair strategy, implement authorized repairs, and verify them. Require an evidence-based baseline and regression preservation. Order repair phases by dependencies and severity. Specify relevant functional and visual checks and a final report of repairs and remaining issues. Do not turn a scoped repair request into an unrelated rewrite or a broad product redesign.
