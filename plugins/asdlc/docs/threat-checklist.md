# Threat checklist

The generic security checklist the asdlc reviewers (`pr-reviewer`, `pr-reviewer-security`, `prd-reviewer`) apply to a change. The block between the markers is embedded word for word in those three agents, because subagents may not be able to read the plugin root. A hygiene test keeps the copies identical, so edit this file and the agents together.

<!-- threat-checklist:start -->
## Threat checklist
Each item is a question, followed by its typical miss. Apply only the items whose trigger appears in the diff.
- **T1. Host and Origin.** Does a local or loopback server reject unknown Host headers (DNS rebinding)? Typical miss: a guard that defaults to off; a WebSocket or state-changing route with no Origin check.
- **T2. Cookies and tokens.** Are HttpOnly, Secure, SameSite and Path exactly as the contract writes them? Typical miss: a constant-time compare (e.g. `compare_digest`) against an empty or unset configured secret, which accepts an empty or missing credential; which credential wins when two are present (a stale cookie shadowing a valid Bearer token); tokens in URLs or logs.
- **T3. CSRF.** Does every state-changing route (POST, PUT, PATCH, DELETE, WebSocket commands) check Origin or a token when auth rides on a cookie? SameSite does not cover another port on the same host.
- **T4. Strings another tool expands.** Is every user- or filesystem-derived string safe where a tool expands it? Shell (`sh -c`, `shell=True`, backticks), tmux formats (`#()`, `#{}`), printf-style formats, template engines, SQL, a leading `-` passed to a CLI. Includes names a user picks from a listing.
- **T5. Unbounded reads and buffers.** Do request bodies, uploads, subprocess or pty output, queues, frames and retries each have a limit, and backpressure where they stream?
- **T6. Paths.** Is containment checked after resolving `..`, symlinks and `~`? Typical miss: absolute names, names starting with `-`, check-then-use.
- **T7. Authz on new surface.** Does every new route, task, command or WebSocket endpoint have the same auth as its neighbours, with no debug or test bypass?
- **T8. Secure defaults.** Do security switches default to the safe value in the real server, not only in tests or the example config? Typical miss: a new key's default; failing open on a missing value.
- **T9. Secrets.** Are credentials kept out of logs, errors, responses, client code and loose-mode files?
**Severity floor:** a confirmed hit (the vulnerable path exists in the code at the head) on T1, T3, T4 or T8, or a contract mismatch, is at least MAJOR; "single user", "loopback", "internal" or "local only" never lowers any checklist hit below MAJOR unless the code enforces it and the finding cites file:line.
<!-- threat-checklist:end -->

## How to use
- Apply only the items whose trigger appears in the diff. Cite the item on each finding, for example `[T3]`. Do not write a per-item table or "N/A" rows.
- A hit the reviewer cannot confirm is a question for the author, not a finding.
- Close the report summary with one line: `Checklist: checked T1, T3, T4; others not touched by this diff.`
- The floor means a solo or task review returns REQUEST_CHANGES (CHANGES_REQUESTED) on a floored MAJOR, and the council chair returns REQUEST_CHANGES for a confirmed floored MAJOR. That is intended.
- In the security depth (`/asdlc:review-pr --security`, or picked automatically), `pr-reviewer-security` runs first, alone; `pr-reviewer` then does its own full review, and only after that re-applies the floor to every lens finding, MINORs included, raising a hit rated below MAJOR only because of a deployment or access assumption.

## Extending it
- Put project-specific items in `docs/review-checklist.md` at the repo root: numbered P1, P2, and so on, cited the same way (`[P2]`). P items have no floor unless the file sets one per item, as `(floor: MAJOR)`. See `examples/review-checklist.md` in the asdlc-tools repo for a generic sample.
- The access rules file is read too: the path in the `ACCESS_RULES_PATH=` line of `.asdlc/jira.conf` when that file exists, else `docs/access-rules.md`. Reviewers read it only when it exists. The value must match `^[A-Za-z0-9._/-]+$`, be relative, have no `..` segment and not start with `-`, or it is ignored.
- A PR cannot rewrite what it is checked against: reviewers with Bash read the project checklist, `.asdlc/jira.conf` and the access rules file at the merge base (`git show '<merge-base>:<path>'`), and note "changed in this PR" when the head differs; the head version never weakens a merge-base item. The task reviewer (no Bash) reads the working tree.
