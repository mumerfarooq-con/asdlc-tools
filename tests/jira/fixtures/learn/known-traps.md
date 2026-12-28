# Known traps

Fixture: one valid unrelated entry, one valid entry about a cached value, one near miss.

Example in a fence (never an entry):

```
## T-009 | 2026-01-01 | PROJ-9 (caused by PROJ-8)
Trap: fenced
```

<!-- Entries start below this line, newest first. -->

## T-003 | 2026-02-10 | PROJ-7 (caused by PROJ-3)
Trap: a session value cached for a label was also compared by a permission check
How to spot it: a ticket that changes the format or meaning of a cached or session value that a screen shows (badge_level, any *_level or *_tier)
Rule: before reformatting a shared value, list every reader outside the screen; give the screen its own value instead
Test: tests/test_downloads.py::test_member_keeps_hd_download (lands with PROJ-7's fix)

## T-004 near miss
Trap: a heading that does not follow the format

## T-001 | 2026-01-05 | PROJ-2 (caused by unknown)
Trap: a total rounded in two places drifted by a cent
How to spot it: a ticket that changes how an invoice total is rounded
Rule: round once, at the end
Test: tests/test_totals.py::test_total_rounds_once
