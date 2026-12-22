---
name: orchestrator-handoff
description: >-
  Hand an orchestrated run from a worn session to a fresh one: stop at the first clean point, write the run's handover, clean up, and give the next session its prompt. Use when the orchestrator reaches a handoff point, or when the user asks to hand off, switch to a new session or start fresh during an orchestrated run.
---

# Orchestrator handoff

A conductor session loses detail at every compaction. A fresh session reading the run's files loses none. The conductor hands over at a **clean point** once corrections are settled and background-route workers have finished. Workers in herdr-core or Herdr tabs keep running. The next session adopts them through their route's script (orchestrator §4).

This runs inside the [orchestrator](../orchestrator/SKILL.md) skill; that skill covers the run files, dispatch, checks, integration and Codex cleanup (cited below as orchestrator §n). Load it first if you are not already conducting.

You cannot close the session. You stop dispatching, prepare everything, tell the user, and wait.

## 1. Recognize the moment

Hand off at the first clean point after any one of:

- every task of a plan or spec is integrated, or merged to the main branch, or a run closes;
- about four hours since the session started;
- the session's second compaction;
- the user asks.

The ledger's `session started` line dates the four hours and its `context compacted` lines count the compactions (orchestrator, "Run files"). On the background route, Claude and DeepSeek workers end with the session. A companion Codex job can outlive it, so collect its result here.

Done when: one trigger holds. Step 2 reaches the clean point.

## 2. Drain

Dispatch nothing new. Let background-route workers finish. Leave running workers in herdr-core and Herdr tabs for the next session. Check and integrate every result already in as orchestrator §6 says. A task their integration unblocks stays planned in the ledger, for the next session.

Done when: every background-route worker has finished, you have checked every result already in, and the accepted work is integrated.

## 3. Write the handover

Write `runs/<run>/handover.md` with only what the ledger and the repos do not already hold, pointing to them for the rest:

- the state in a few lines: what is integrated and where, what is held and why;
- the exact pickup step and the next-session plan required by SI19;
- the branches and worktrees in use;
- for herdr-core or Herdr tabs, the route, the registry `runs/<run>/workers.json` and the IDs still running. On herdr-core include the recorded hc session so the next conductor can reach it. For a Codex tab awaiting its first prompt, identify its MCP check in the ledger or record where the check stopped;
- the counters the run keeps: next decision number, next question number, last message id;
- notes later tasks need that the ledger lacks;
- anything owed to the user.

A fresh conductor reads this before anything else, so keep it short.

Done when: a conductor holding this file and the files it names can take the next step without asking.

## 4. Clean up

Release each finished companion Codex checkout's runtime with the cleanup helper (orchestrator §6, "Release finished Codex runtimes"), and stop any Antigravity scope no running worker owns (orchestrator §6, "Clean up after Antigravity workers"). Leave each running herdr-core or Herdr worker's tab and any runtime or scope it uses in place. Remove the worktrees of integrated tasks, and with a mode B Antigravity worker's worktree its trust entry (the same section). Leave the run open when work remains.

Done when: the ledger records a runtime result for every finished companion Codex checkout, every `antigravity-worker-*` scope listed belongs to a running worker, and no integrated task's worktree, or its Antigravity trust entry, remains.

## 5. Write the next session's prompt

Write `.scratch/orchestrator/next-session-prompt.md`:

- the start command, when the standing instructions name one;
- a short prompt: act as conductor with the orchestrator skill, read `standing-instructions.md`, `workers.md` and the run's `handover.md`, then that run's `ledger.md` and `rules.md`, and continue;
- to adopt tab workers that still run, start the next conductor on the recorded route. New workers take the route the new conductor's own shell selects (orchestrator §4): the recorded route script is only a record of where the last conductor ran (a registry with a recorded herdr-core `session` stays on herdr-core for good). On herdr-core use a terminal in the recorded hc session and run `hc-worker.sh status --run "<run>"`. On Herdr run `herdr-worker.sh status --run "<run>"`. Match every uncollected ledger attempt by ID to the registry and its `live` fields. Record each new background task ID in the ledger.

  - `finished` (mode A) or `reported` (mode B): collect and check the result (orchestrator §6);
  - `running` (mode A), or `working` or `unconfirmed` (mode B): a fresh background `wait`; on its 8, orchestrator §4 herdr-core mode B step 5;
  - `starting` (mode A): its launch never finished; when `live` shows `supervisor_alive` true or an `exit_record`, the worker started, so a fresh `wait`; else `close` it and rerun;
  - For `starting` or `ready` in mode B, run `ready` before the first prompt or after a refused prompt (`delivered: false`). Once `ready` exits 0, send the first `prompt` at turn 0 after any required Codex MCP check, or resend the refused follow-up at a later turn. Use a pass already recorded for this worker. If an earlier hc check might have sent its command without a verified result, close the worker and check a fresh attempt.
  - For `blocked` in mode B, use `ready` if `turn` is 0 or the last prompt was refused (`delivered: false`). Otherwise use `wait` for the open turn. On 5 read the returned `screen` and answer the dialog as §4 directs or leave it to the user. After an answer, repeat the same `ready` or `wait`. When `ready` exits 0, send the first prompt at turn 0 after any outstanding Codex MCP check, or resend the refused follow-up.
  - For `settled` in mode B on herdr-core, read `live.status.state` from the worker's `status` result. If it is `error`, follow §5's stall rule. Otherwise use the handover and the state of the checkout to `prompt` again with what remains. Never run `hc read` directly on a worker. It bypasses the script's ownership check and secret redaction. On Herdr, `prompt` again with what remains.
  - `stopped`, `lost` or `gone`: a stall (orchestrator §5);
  - `closing`: an earlier `close` failed or was cut short; `close` it again, then as `closed`;
  - `closed`, or missing from the registry: the attempt ended before its result was read; read what its log or report holds, else rerun it as the next attempt.

  Use the registry state and live evidence from the route's script to decide. A timestamp or the ledger's last entry alone cannot establish that a worker finished.

It points to the standing instructions; their file keeps the only copy.

Done when: the prompt names every file the next session reads, in reading order, and a fresh session started with it reaches the next step.

## 6. Tell the user

Say, through the channels the standing instructions name, the terminal included:

- that now is a good moment to switch, and which trigger fired;
- what was finished;
- the next-session plan from the handover (SI19);
- the prompt's path and the start command.

Then end the turn and wait. If the user says to continue instead, carry on and check again at the next integration.

Done when: the message is sent on every named channel and your turn has ended.
