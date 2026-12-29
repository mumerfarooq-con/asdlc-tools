# Known traps

Fixture for the known-trap draft: one valid unrelated entry, one malformed near miss.

Entry format (an example in a fence, never an entry):

```
## T-050 | 2026-01-01 | PROJ-1 (caused by PROJ-2)
Trap: fenced example
```

<!-- Entries start below this line, newest first. -->

## T-004 near miss
Trap: a heading that does not follow the format

## T-001 | 2026-11-02 | PROJ-1 (caused by unknown)
Trap: invoice lines were rounded one by one, so the total drifted by a cent
How to spot it: a ticket that changes how amounts are summed or rounded (total, subtotal, tax)
Rule: round once, at the total, and keep each line exact
Test: tests/test_totals.py::test_total_rounds_once
