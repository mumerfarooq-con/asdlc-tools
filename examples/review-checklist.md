# Project review checklist (sample)

Copy to `docs/review-checklist.md` in your repo. asdlc reviewers read it next to the built-in threat checklist and cite its items as `[P1]`, `[P2]`. An item has no severity floor unless it says `(floor: MAJOR)`.

- P1. Money amounts are integers in minor units; no float arithmetic on prices. (floor: MAJOR)
- P2. Every admin-only view uses the shared admin permission.
- P3. Outbound HTTP calls set a timeout.
