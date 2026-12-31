# Review: PROJ-1 Add totals

## Summary
The change reads well; two things below.

## Findings

### 1. [MAJOR] Total ignores quantity discounts
`./src/calc/total.txt:4-5` multiplies price by qty before the discount is applied.

### 2. [MINOR] Unused helper
In `src/with space/note.txt:14` the helper is never called.

## Human must read
| File | Why |
| --- | --- |
| `src/naïve/parse.txt:~12` | The input encoding is assumed |
