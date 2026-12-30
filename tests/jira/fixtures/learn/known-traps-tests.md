# Known traps

Fixture: one "Test:" line of each kind jira-setup.sh check looks up. The test files are written by the test.

<!-- Entries start below this line, newest first. -->

## T-101 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a defined Python test
How to spot it: refund_cap
Rule: keep it
Test: tests/test_refund.py::test_refund_capped

## T-102 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a JS test named by its quoted text
How to spot it: refund_cap
Rule: keep it
Test: web/refund.test.js::caps the refund

## T-103 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a pytest method in a class
How to spot it: refund_cap
Rule: keep it
Test: tests/test_refund.py::TestRefund::test_partial

## T-104 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a file that is not there
How to spot it: refund_cap
Rule: keep it
Test: tests/test_gone.py::test_gone

## T-105 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a name the file does not define
How to spot it: refund_cap
Rule: keep it
Test: tests/test_refund.py::test_absent

## T-106 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a symlinked test file
How to spot it: refund_cap
Rule: keep it
Test: tests/test_link.py::test_refund_capped

## T-107 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a path outside the repo
How to spot it: refund_cap
Rule: keep it
Test: ../x.py::test_t

## T-108 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a path under plans
How to spot it: refund_cap
Rule: keep it
Test: plans/x.py::test_t

## T-109 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: free text
How to spot it: refund_cap
Rule: keep it
Test: the refund test in the billing suite

## T-110 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: the placeholder left in
How to spot it: refund_cap
Rule: keep it
Test: <test name>

## T-111 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a test that lands with the fix, file not there yet
How to spot it: refund_cap
Rule: keep it
Test: tests/test_later.py::test_later (lands with PROJ-9's fix)

## T-112 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a test that lands with the fix, name not there yet
How to spot it: refund_cap
Rule: keep it
Test: tests/test_refund.py::test_soon (lands with PROJ-9's fix)

## T-113 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a test that landed with its fix
How to spot it: refund_cap
Rule: keep it
Test: tests/test_refund.py::test_refund_capped (lands with PROJ-8's fix)

## T-114 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a suffix whose key is not a key is part of the name
How to spot it: refund_cap
Rule: keep it
Test: tests/test_refund.py::test_refund_capped (lands with proj-8's fix)

## T-115 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: a name defined only in a comment
How to spot it: refund_cap
Rule: keep it
Test: tests/test_refund.py::test_commented

## T-116 | 2026-03-01 | PROJ-1 (caused by unknown)
Trap: an empty Test is not looked up
How to spot it: refund_cap
Rule: keep it
Test:
