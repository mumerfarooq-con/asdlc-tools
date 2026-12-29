<!-- asdlc trap draft v1 | bug PROJ-7 | id T-005 -->
## T-005 | 2026-12-29 | PROJ-7 (caused by PROJ-3)
Trap: a session value cached for a label was also compared by a permission check
How to spot it: a ticket that changes the format or meaning of a cached or session value that a screen shows (badge_level, any *_level or *_tier)
Rule: before reformatting a shared value, list every reader outside the screen that shows it; give the screen its own value instead
Test: tests/test_downloads.py::test_gold_member_keeps_hd_download (lands with PROJ-7's fix)

## Guard test
Path: tests/test_downloads.py
```python
def test_gold_member_keeps_hd_download():
    session = {"badge_level": "gold", "badge_label": "Gold member"}
    assert can_download_hd(session)
```
