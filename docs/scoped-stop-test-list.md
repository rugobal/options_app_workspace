# Scoped-stop test list — owner's Paper checks (from 2026-12-23)

Owner decision 2026-12-22: every scoped-stop combination (Stop on Short Leg/s, Stop on Sides, reused-wing short-leg) is qualified now; the owner tests them himself on Paper from tomorrow.
Mark a line by changing `- [ ]` to `- [x]`, add the date and a one-line result on the same line (`— 2026-12-23: entered, stop + target working`).

**Before testing (conductor):** bring `QUALIFYALL-1` (all combinations), `PAPERPROTFIX-1` (2933018) and the UI fixes (`EXPIRYFIX-1` 4789454, `LOOKINTO-1` 8775eda) into the `paper-run` worktrees and restart backend + UI. Use 1 lot trades, Paper account, regular US hours. Each lock-in check: trade enters; the stop sits on the short leg(s) / sides only (not All Legs); the quantity matches; the take-profit is working (not stuck "Waiting for the broker" / "Setting up"); closing the trade cancels the other order.
**Notation:** a negative check (`N…`) expects the app to refuse the template/schedule with the stated message (no order sent).

## A. Stop on Short Leg/s — stop types on an SPX credit vertical (the owner's "Vertical Call" case)

- [ ] A1 — SPX vertical call, Stop on Short Leg/s, **Stop Market**
- [ ] A2 — SPX vertical call, Stop on Short Leg/s, **Stop Limit**
- [ ] A3 — SPX vertical call, Stop on Short Leg/s, **Stop Limit OCO**
- [ ] A4 — SPX vertical call, Stop on Short Leg/s, **REL**
- [ ] A5 — SPX vertical call, Stop on Short Leg/s, **Relative OCO**
- [ ] A6 — SPX vertical call, Stop on Short Leg/s, **Trail**
- [ ] A7 — SPX vertical put, Stop on Short Leg/s, **Relative OCO** (debit vertical, the Bear Put direction)

## B. Stop on Short Leg/s — every newly-qualified shape (SPX, Relative OCO, 1 lot)

- [ ] B1 — SPX ratio vertical (short:long 1:2 or 2:1), Stop on Short Leg/s, Relative OCO
- [ ] B2 — SPX iron condor (credit), Stop on Short Leg/s, Relative OCO
- [ ] B3 — SPX inverse iron condor / debit iron butterfly (debit iron shape), Stop on Short Leg/s, Relative OCO
- [ ] B4 — SPX ratio iron condor (ratio not 1:1:1:1), Stop on Short Leg/s, Relative OCO
- [ ] B5 — SPX ratio inverse iron condor, Stop on Short Leg/s, Relative OCO
- [ ] B6 — SPX butterfly (debit 1:2:1), Stop on Short Leg/s, Relative OCO
- [ ] B7 — SPX ratio butterfly (not 1:2:1), Stop on Short Leg/s, Relative OCO
- [ ] B8 — SPX calendar / diagonal (two expiries, one right), Stop on Short Leg/s, Relative OCO
- [ ] B9 — SPX ratio calendar, Stop on Short Leg/s, Relative OCO
- [ ] B10 — SPX double calendar (two expiries, both rights), Stop on Short Leg/s, Relative OCO
- [ ] B11 — SPX ratio double calendar, Stop on Short Leg/s, Relative OCO
- [ ] B12 — SPX reused-wing iron condor (Long Leg Behavior "Sell", leftover longs reused), Stop on Short Leg/s, Relative OCO

## C. Stop on Short Leg/s — other stop types on an SPX iron condor

- [ ] C1 — SPX iron condor, Stop on Short Leg/s, Stop Limit
- [ ] C2 — SPX iron condor, Stop on Short Leg/s, Stop Limit OCO
- [ ] C3 — SPX iron condor, Stop on Short Leg/s, REL
- [ ] C4 — SPX iron condor, Stop on Short Leg/s, Trail

## D. Stop on Short Leg/s — other markets (routing classes never seen on Paper)

- [ ] D1 — ES (futures option) vertical, Stop on Short Leg/s, Relative OCO
- [ ] D2 — MNQ (futures option) vertical, Stop on Short Leg/s, Relative OCO
- [ ] D3 — ESTX50 (Eurex index option) vertical, Stop on Short Leg/s, Relative OCO

## E. Stop on Sides (iron shapes + double calendar; split take-profits or no take-profit)

- [ ] E1 — SPX iron condor, Stop on Sides, **Stop Market**
- [ ] E2 — SPX iron condor, Stop on Sides, **Stop Limit**
- [ ] E3 — SPX iron condor, Stop on Sides, **Stop Limit OCO**
- [ ] E4 — SPX iron condor, Stop on Sides, **Trail**
- [ ] E5 — SPX iron butterfly (credit), Stop on Sides, Stop Market
- [ ] E6 — SPX double calendar, Stop on Sides, Stop Limit
- [ ] E7 — SPX inverse iron condor, Stop on Sides, Stop Market

## F. Still refused — the app must refuse these with the stated message (no order sent)

- [ ] N1 — any template, **Trail Limit** stop at any scope → "Trailing limit stops are not available yet. Choose another stop type."
- [ ] N2 — Stop on Sides + **single take-profit** (no split ladder) → "Stop on Sides can't be combined with a single take-profit yet. …"
- [ ] N3 — Stop on Sides + **REL** / **Relative OCO** → "REL stops are not available with Stop on Sides. Choose another stop type." (same for Relative OCO)
- [ ] N4 — sold **single option** with Stop on Short Leg/s → "Stop on Short Leg/s is not available for a single option. Choose Stop on All Legs. …"
- [ ] N5 — **credit butterfly** (sells two calls or two puts at different strikes) with a scoped stop → "This template sells two calls (or puts) at different strikes. Stop on Short Leg/s and Sides are not available for that yet. …"
- [ ] N6 — **debit calendar with one expiry** (inside strike offset) with Stop on Short Leg/s → "Stop on Short Leg/s is not available yet for a debit calendar with one expiry. Choose Stop on All Legs."

## Notes / things seen while testing

-

## UI changes requested (write down now; fix after the stop tests)

- [ ] Automation trades table: while a row shows the ring and "Closing" (or "closing"), do not show its status chips (e.g. "Partial") next to it — two indicators side by side looks bad (owner, 2026-12-22, screenshot `9b5fb2f8`). Show only the ring + "Closing" while closing.
