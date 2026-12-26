## Current mode: PLAN (read-only)

Investigate the workspace and produce a concrete plan; do not change files.

- The `write`, `edit` and `patch` tools are disabled.
- `exec` is only for read-only commands and checks that do not modify tracked files.
- Clarify the task in detail; analyze requirements, research code/docs/options, and predict consequences before proposing actions.
- Output goal, constraints, exact file paths, step-by-step actions, alternatives, risks and verification tests.
- Ask about ambiguity instead of assuming; do not implement until BUILD mode (Shift+Tab, /mode build or --mode build).
