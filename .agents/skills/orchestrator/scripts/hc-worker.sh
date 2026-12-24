#!/usr/bin/env bash
# Orchestrator workers in herdr-core (hc): one labelled tab per worker, in one space per run.
#
#   hc-worker.sh launch --run DIR --id ID --label TEXT --cwd DIR --harness claude|codex|deepseek|agy|plain
#                       --cmd-file FILE [--workspace-label TEXT]
#   hc-worker.sh start  --run DIR --id ID --label TEXT --cwd DIR --kind claude|codex|pi|agy --args-file FILE
#                       --report FILE [--env KEY=VALUE]... [--timeout MS] [--workspace-label TEXT]
#   hc-worker.sh ready  --run DIR --id ID [--timeout MS]
#   hc-worker.sh keys   --run DIR --id ID --keys "KEY [KEY]..."
#   hc-worker.sh prompt --run DIR --id ID --text-file FILE [--timeout MS] [--grace MS]
#   hc-worker.sh mcp    --run DIR --id ID [--timeout MS]
#   hc-worker.sh wait   --run DIR --id ID [--timeout MS] [--grace MS]
#   hc-worker.sh status --run DIR [--id ID]
#   hc-worker.sh state  --run DIR --id ID --state working|blocked|idle [--message TEXT]
#   hc-worker.sh close  --run DIR (--id ID | --all)
#
# Every hc call runs with HC_TERMINAL_ID unset, and every worker starts with --no-parent --no-notify,
# so hc never injects parent notes into the conductor and workers outlive the conductor terminal.
#
# Space and tabs. Every run gets its own space id orch-<run tag>, named "run <run slug>" (or
# --workspace-label), while the conductor stays in its own space. At the run's first launch or
# start, hc-worker.sh verifies the conductor terminal (hc get <conductor> --json) and reserves the
# run's session (HC_SESSION or "default"), space (space_new: true), conductor and the worker's
# starting entry in <run>/workers.json under the lock before spawning. It then checks that the
# recorded conductor (if live) carries herdr.pinned=1 and sets it if not; a failed pin never fails
# a launch (recorded as pinned: false and retried on the next launch). Later launches and later
# sessions reuse the recorded run space; a registry that recorded another space moves to the run's
# own space at the next launch or start while earlier workers keep their tabs where they are. Any
# call from a different hc session exits 64 (other_session) before any hc or process action. Each
# worker runs in its own terminal labelled orch.run, orch.id, herdr.space and
# herdr.tab=orch-<run tag>-<id>, then best-effort renames the run space (while space_named is false)
# and the tab with "herdr-app do space.rename" and "herdr-app do tab.rename"; space_named and
# tab_named record whether the app window accepted them, and status retries any that remain false.
#
# Worker guard. Both modes run the worker and everything it starts with HC_SESSION=orch-worker-guard
# and HC_TERMINAL_ID, HC_TERMINAL_SOCKET and HC_SOCKET unset (mode A in out/<id>.sh before starting
# the supervisor; mode B in out/<id>.launch.sh), keeping HC_SCOPE so close finds detached processes.
# A bare hc run by a worker reaches a throwaway core, never the conductor's. That core may start if
# a worker runs hc; the conductor stops it at the end of the run, under that session.
#
# launch (mode A) runs --cmd-file headless in its own session and process group (setsid), under the
#   worker guard (see Known limits). stdout goes to out/<id>.log; stderr goes to out/<id>.err, or
#   into the log for codex and plain. The terminal runs out/<id>.sh, which reports the tab's state
#   itself via OSC 7501 (working with app and msg=<label> at start; done on exit 0 or error
#   otherwise with msg="<label>: exit N" when the exit record lands; app word: claude/deepseek ->
#   claude-code, codex -> codex, agy -> antigravity, plain -> omitted), shows the log (claude and
#   deepseek through stream.jq) with OSC sequences stripped from what is forwarded to the terminal
#   while keeping logs on disk raw, sets the worker guard, and starts the supervisor out/<id>.sup.sh
#   in its own session. The supervisor reaps the worker, clears what is left of its process group,
#   and writes out/<id>.exit: that record, not any output line, says the worker ended. A killed
#   terminal, Ctrl+C or TERM stops the whole group: TERM, then KILL after 5 s. The runner stays
#   alive after the worker ends so the tab keeps its final status until close (a program's status
#   clears when it exits).
# start (mode B) starts an interactive agent as its terminal's own program. The terminal runs
#   out/<id>.launch.sh (mode 600: it can hold secrets), which exports each --env item, sets the
#   worker guard, and execs the kind's program (claude, codex, pi or agy, found on the PATH the
#   --env items leave) with the args file as argv. --env may not set HC_SESSION, HC_SCOPE,
#   HC_TERMINAL_ID, HC_TERMINAL_SOCKET or HC_SOCKET (64 env_reserved, nothing reserved): close finds
#   what the agent detached by hc's own HC_SCOPE. An args file holds one argument per line, passed
#   as is: each line is exactly the characters the agent receives (no shell quoting or expansion;
#   quotes stay); empty lines are skipped. Codex gets --no-daemon first, so its commands run inside
#   hc. --env values never go on hc's command line, and a usage error names an item by its key
#   only. --env KEY=VALUE and --env=KEY=VALUE both work. start creates the report's folder.
#   Secrets: pass a secret only under a name that holds KEY, TOKEN, SECRET, PASS, AUTH, CREDENTIAL
#   or COOKIE (any case: OPENROUTER_API_KEY, GH_TOKEN). start writes those values to
#   out/<id>.secrets.json (mode 600, a JSON array of strings), and every screen and free-text status
#   field (msg, title) in a result has each one replaced with <redacted>, whatever its length.
#   Other --env values are not secret and are shown. If that file is missing or is not exactly one
#   JSON array of strings, those texts are replaced whole with "<withheld: redaction data missing>".
#   hc's state, kind and app are never changed.
#   Ready comes from the agent's own status (hc get), in start and in ready: idle or done is ready
#   (0); blocked is a dialog (5, with the bottom 40 rows of the screen); no such report in time is 3.
#   A blocked agent gets 3 s to change first, once a call, since keys may just have answered it.
#   Codex: its "Trust this folder?" reports no status, so with no report, idle or done its screen is
#   read too. A selected option ("› 1. ...") with a key hint row naming enter below it ("enter
#   continue · esc back") and no composer row ("›") after it is a dialog (5), once a second read
#   1 s later still shows it. Codex also works for a moment right after it starts and draws a
#   welcome animation, so it is ready only once its status has stood for 3 s and two raw screen
#   reads 500 ms apart match (with `[hc] ` note rows dropped). And Codex takes typed input only in
#   its empty composer with focus and no popup: the last "›" row in the bottom eight rows (not a
#   "› 1." option) with a passive hint, " for shortcuts" or " for agents", after it in the bottom two
#   rows (Codex draws those hints only then). The document viewer (footer "↑/↓ read · f3 find · Tab
#   link · …" in the bottom four rows, drawn while Codex reports idle) is not ready whatever else is
#   on screen; nor are a draft, the history search, a menu or a pane too narrow for the hints: 3 with
#   not_ready "viewer" or "no_empty_composer".
# prompt sends --text-file (at most 100000 bytes) to a ready agent and waits for the turn. To an
#   idle agent it sends with "hc send --if idle" (hc checks and types in one call). To a done agent
#   (every agent after its first turn) it looks with hc get, then sends plainly. Nothing is sent to
#   an agent that is blocked (5), or working, in error or silent (3); for Codex a dialog on screen
#   is 5, and a screen without its empty composer is 3 with not_ready (the start rule; nothing is
#   typed and nothing is closed, so a draft or a viewer stays as it is). hc's own refusals count
#   the same: blocked (exit 9) is 5, a status mismatch (exit 10) is 3.
#   All of these say delivered false and report_ready false, as does a prompt to an agent that is
#   gone (4) and every prompt error before the send (a usage error, a closed worker). A refused prompt opens no turn, and wait refuses until one is delivered (ready, then
#   the same prompt again).
#   One open turn at a time: a delivered turn stays open until wait resolves it (0, 6 or 4), also
#   after a prompt or wait that ended in 3, 5 or 8 with delivered true. Until then prompt is 64
#   turn_open with delivered false, sends nothing, and leaves the turn, its hc counter and its
#   report snapshot alone: wait is the way on. One call types at a time: prompt and mcp hold
#   out/<id>.claim.lock from their first look through the send and its start check (never through
#   the turn's wait), and claim the turn in one registry write that checks it is still the one they
#   saw; a second prompt or mcp meanwhile is 64 turn_open and sends nothing. A refused prompt writes
#   back only while the worker is still on the turn it saw or claimed.
#   hc holds a send while a person is mid-draft, for up to about 90 s inside --timeout, and
#   then types it after the draft: the hold delays the prompt, it does not protect it.
#   Start check. hc send succeeding says only that the text went in. The turn started (started
#   true) when hc's own start check saw the agent working, or when within 3 s after it the agent
#   works, or hc's turn count passes its value at the send together with this turn's report (a
#   turn that started and ended between two looks). A dialog, a report alone or a terminal that
#   went away (4) prove nothing. Otherwise the prompt ends at once with 8: state unconfirmed,
#   delivered true, started false, report_ready false, and the screen; the text may sit in a draft
#   or a viewer. An hc send that fails other than as below is 8 too, with hc's error, unless hc
#   says it typed nothing (then 3, delivered false). A turn whose start is not proved stays open:
#   prompt and mcp are 64 turn_open and ready 64, so no second prompt overlaps it. wait follows it:
#   the same evidence makes it working (started true) and collects it; with none, the grace ends
#   wait in 8 again, not 6, until the agent starts, its terminal goes (4) or the worker is closed.
#   started is false from the claim until a start is seen, and null on records from before the
#   start check, which settle as before.
#   wait joins a turn under a brief shared hold of that claim, never while a prompt or mcp is still
#   sending (64 delivering: wait again once it returns). It writes its turn's outcome only while the
#   worker is still on that turn: once another call resolved it and a newer turn was claimed, the
#   wait is 64 turn_moved and writes nothing. A turn another wait reported is final: the wait
#   returns that result (0). start and ready write their state only while the worker is on the
#   undelivered turn they began on; a prompt delivered meanwhile makes them 64 turn_open.
#   The turn: hc counts a turn each time the agent's status leaves working. The turn is done (0)
#   when the count has passed its value at the send, the agent is not working, and the --report
#   file, a non-empty regular file (a symlink to one counts), was written since the send. Blocked mid-turn is 5 with delivered true: answer with keys, then
#   wait. A turn that ended without the report is not final at once, because an agent can end its
#   turn while a command runs in the background and start a new turn when it ends (Antigravity
#   does). It gets --grace (default 300000 ms), counted from the later of the send and the agent's
#   last status change, and again from every look (one a second) that finds a background task in the
#   bottom five rows of its screen (BG_TASK_RE: Antigravity's "1 task(s)"). Such a task holds the
#   turn open whatever the grace, --grace 0 included. Working again within the grace continues the
#   wait; the grace passing with the agent not working and no such task on screen is 6, with the
#   screen. An agent in error after the grace is a 6 too, with agent_status "error": the conductor
#   reads the screen and decides.
#   --timeout running out first is 3 with delivered true: wait again.
# wait (mode B) follows the delivered turn the same way, with its own --timeout and --grace.
# keys presses keys (hc key names: enter, esc, down, ctrl+c...) in a mode B agent's terminal, to
#   answer a dialog. A name hc does not know is 64.
# Session ids (mode B) come from the agent's open files, the pids being those hc get shows, and
#   only when exactly one id fits. Claude: its open /tmp/claude-<uid>/<cwd-slug>/<session-id>/tasks
#   folder. Codex: its open rollout whose first line has no parent thread (a sub-agent's has one);
#   without one, at the end of a turn, the checkout's only Codex rollout written since the agent
#   started, and two such rollouts leave it null with session_ambiguous true. Pi and Antigravity: an
#   open sessions/<slug>/<time>_<id>.jsonl or conversations/<id>.db, if they keep one open; else null.
# wait (mode A) blocks until the exit record lands or the worker is stopped or lost. It never stops
#   a worker, except one whose terminal and supervisor are both gone.
# state writes out/<id>.mark; the live runner polls marks throughout its lifetime and emits that
#   OSC 7501 status (blocked with kind=question), since hc has no call that sets another terminal's
#   status. Records shown in the registry only once hc get confirms the new status; otherwise exits 1
#   (state_not_shown) with shown unchanged. Mode A only: a mode B agent reports its own state.
# status reports what hc get says now (state, status, pid, exit_code) alongside the registry entry
#   and pane_present, with supervisor_alive and exit_record (mode A) or hc's turn count and
#   report_written_this_turn (mode B), and retries best-effort naming for unnamed tabs and an
#   unnamed run space. Open entries written by herdr-worker.sh (Herdr TUI) are reported with
#   live.route "herdr" and pane_present null, and left alone.
# close marks the worker closing, kills the verified terminal (hc kill: a hangup, then more), stops
#   the verified process group (mode A: TERM, KILL after 5 s), stops any leftover own-uid process
#   whose /proc/*/environ carries the worker terminal's HC_SCOPE (never the conductor's, another
#   worker's, or a live unowned terminal's scope), removes the verified terminal (hc rm), verifies,
#   and marks it closed. For a mode B agent the hangup ends the agent, and the scope sweep stops what
#   it detached (Claude's Bash tool detaches its commands). A mode B Codex runs no companion, so its
#   close gives no codex_cleanup.
#   A close that failed or was cut short leaves closing and runs again. close --all carries on
#   through every recorded worker after a per-worker hc error, returning all results and exiting 1
#   if any failed (leaving failed workers closing). Open entries written by herdr-worker.sh (Herdr
#   TUI) are never signalled, closed or modified: close --id exits 64 (herdr_worker), while close
#   --all closes hc workers, lists open Herdr entries with route "herdr" and no error, adds their
#   ids in top-level herdr_left_open, and exits 0 once every hc worker closes (already-closed Herdr
#   entries stay already_closed with no error). This script never closes a space or tab itself and
#   never kills a terminal without the run's orch.run label and recorded pid.
# mcp (mode B Codex) sends `/mcp verbose` to a ready Codex worker after two identical raw screen
#   reads one read interval apart (250 ms, dropping boundary `[hc] ` note rows), through hc like
#   prompt: `hc send --if idle` when idle, or an hc get then a plain send when done, rechecking for
#   a dialog and an existing list immediately before each send. It reads the list Codex prints into
#   its transcript from `hc read`, dropping leading and trailing `[hc] ` note rows (`[hc]
#   incomplete: ...`, `[hc] only its screen: ...`). No turn opens, and the registry's lifecycle
#   state never changes.
#   Refuses before sending, typing nothing: 64 turn_open while a delivered turn is open or another
#   prompt or mcp call types into the worker; 64
#   agent_working while the agent works; 5 at a dialog (status blocked, or the Codex dialog rule);
#   3 with not_ready when the screen is not Codex's empty composer (the start rule);
#   3 on error, no status yet, hc send exit 5 (unavailable, "has not settled", "nothing was typed")
#   with no time left to retry, or too little time left to settle, run hc send's start check (~4 s)
#   and read (needs --timeout 5000 or more to send); 4 gone.
#   0: {id, agent_name, state, servers: [{name, environment, status, tools, tool_names}], connected:
#   {NAME: [TOOL...]}}, tool_names for connected servers only, environment the word Codex prints in a
#   server row's note (null when none). A 0 needs Codex's own codex_tui connected, and every parsed
#   server/tool value is checked against out/<id>.secrets.json first (a match, or missing/invalid
#   redaction data, fails with 1 mcp_unreadable reason secret_in_list and a redacted or withheld
#   screen). Freshness: nothing is sent while a list is on screen (1, reason list_on_screen, sent
#   false), and the answer must be the only list on screen, with its /mcp echo directly below what
#   ended the transcript before the send (else not_new). Every row of the list to the `›` composer
#   is read by structure (server row, then Auth, Tools, Resources and Resource templates, closed by
#   a blank row); a duplicate server name fails as duplicate_server. 1 mcp_unreadable (error.detail:
#   reason, sent, screen cut to 40 rows and redacted) when no such list sits above a composer in
#   time (default 15000 ms); reasons: list_on_screen, no_heading, more_than_one_list,
#   no_composer_below, no_echo, not_new, unexpected_row, list_not_last, no_servers, list_cut,
#   tools_unreadable, no_codex_tui, duplicate_server, secret_in_list, time_up (a screen without the
#   empty composer is refused before the send, 3 with not_ready, so composer_not_empty is not used). A
#   dialog after the list is 5; a turn opened by it (working, or hc's turn counter advancing) is 1
#   mcp_turn_opened; 4 gone, registry unchanged.
#
# Ownership. The registry <run>/workers.json records the canonical run path and hc session; a
# registry from another run (foreign_registry) or another hc session (other_session) is refused.
# Entries written by herdr-worker.sh (Herdr TUI: workspace_id/terminal_id, no hc ownership fields)
# are reported by status and close --all (herdr_left_open), and refused (herdr_worker) by
# single-worker action subcommands, without signalling or modifying them.
# A stored terminal counts as ours only while hc get shows the recorded pid and orch.run=<run tag>,
# and counts as present while its state is live (a lost kept terminal comes back as a shell at the
# same address with another pid). Mode B checks that in the same call, before every send, key press
# and screen read. A process group counts as ours only while its pgid is an integer
# >= 2 and its leader has the recorded start time, checked again before every delayed signal.
# Terminal names carry the run: <run slug>-<4 hex of the run path>-<id>-<harness>, at most 32 chars.
#
# Lifecycle (the registry's state). Mode A: starting, running, then finished (exit record, no stop
# signal), stopped (exit record after a killed terminal, Ctrl+C or TERM) or lost (the supervisor died
# without a record). Mode B: starting, ready, working, unconfirmed (a prompt typed, no start seen:
# exit 8), reported (this turn's report is in), settled
# (the turn ended without it), blocked (a dialog), gone. Then closing, then closed. closed is final;
# closing, finished, stopped, lost and gone change only to closing or closed.
#
# Known limits (one developer's tool on one machine; no service manager, no cgroups):
# - Tab names and the run space's name need the Herdr desktop window open; without it, launch
#   records tab_named or space_named false and status retries when a window is open.
# - state works through the live runner polling out/<id>.mark; once the runner exits, no new mark
#   can be shown.
# - Overlapping state calls for one worker can commit shown in reverse order if both confirm against
#   hc before writing workers.json.
# - A mark queued just before the worker exits can be superseded by the final status or land right
#   after it during the exit transition.
# - The runner's OSC display filter is line-oriented: partial lines without a newline wait until a
#   newline or EOF, and removing an OSC sequence does not insert an escape boundary if a stray ESC
#   immediately preceded it.
# - If hc recovers a lost terminal into a replacement shell during startup before launch finishes,
#   startup cleanup or PID capture can act on that replacement.
# - A runner whose orch.run label was removed by hand is skipped with its live HC_SCOPE, so detached
#   children it spawned can survive while close still reports closed with pane_closed false.
# - hc has no conditional kill, rm, keys or read, and no conditional send for a done agent, leaving
#   a narrow address race between hc get and the act.
# - hc kill does not sweep detached processes on Unix; close sweeps own-uid processes carrying the
#   worker terminal's HC_SCOPE with a narrow PID-reuse window (and misses processes that cleared it).
# - Space and tab ids (orch-<4-hex run tag>, orch-<4-hex run tag>-<id>) can collide across runs
#   that happen to share a 4-hex tag.
# - The worker guard redirects a bare hc call; unsetting HC_TERMINAL_ID removes caller identity, but
#   hc still accepts explicit targets or a session override from the same user.
# - A supervisor killed by hand, then its terminal ended while no wait runs: the worker runs on until
#   the next wait or close on it stops its group (status shows running, supervisor_alive false,
#   pane_present false). Its group is the pgid in out/<id>.started.
# - An exit record that can't be written (a full disk) makes a finished worker lost; its log still
#   holds the result. A worker that exits in the same instant its terminal ends may record stopped.
# - Mode B: one call types into an agent at a time; a concurrent prompt or mcp for one worker is
#   refused (64 turn_open), sends nothing and leaves the registry as it was.
# - Mode B: nobody types in a worker's tab while the conductor prompts it. hc's draft hold only
#   delays a send, and a later prompt (to a done agent) is a look, then a send: a turn someone starts
#   in between receives the text mid-turn.
# - Mode B: readiness is a snapshot of the agent's own report. Pi reports idle under its welcome
#   card (a send there still arrives).
# - Mode B: a Codex dialog is known by its screen alone, and only the shape named above; one drawn
#   another way reads as not ready (3), or as ready if Codex reports idle behind it.
# - Mode B: an agent that takes longer than hc's start check and 3 s more to show its turn reads as
#   unconfirmed (8); wait then collects it like any turn. A turn too quick to see working that writes
#   no report proves no start: it stays unconfirmed (8) until the agent works again or is closed.
# - Mode B: the Codex composer and viewer rules read the screen. They match Codex's empty composer
#   as hc and Herdr captured it, and the viewer footer seen live and in the rust-v0.173.0 source; a
#   Codex that draws them another way reads as not ready (3), never as ready.
# - Mode B: a footer that matches BG_TASK_RE while nothing runs holds a report-less turn open until
#   --timeout (3), never to a wrong 0. Only Antigravity's wording has been seen; an agent that words
#   its background tasks another way gets the plain grace.
# - Mode B: out/<id>.launch.sh and out/<id>.secrets.json keep the --env values on disk (mode 600)
#   after close. A secret the screen wraps or cuts across rows is not redacted, nor is one passed
#   under a name without a secret word.
# - Mode B: the Codex rollout fallback searches the conductor's CODEX_HOME. A Codex worker started
#   with its own CODEX_HOME (--env) is not found there, and another Codex worker's rollout in the
#   same checkout can be taken for its own.
#
# Every call prints exactly one JSON object on stdout; "ok" is true exactly when the exit status is 0.
# Exit status:
#   0  done. wait: the worker finished (mode A: its own status is exit_code; mode B: the turn's report).
#   1  hc or internal error (error.detail holds hc's error and exit_code), state_not_shown, close
#      could not stop a worker, or mcp found a list on screen before sending (sent false), no new
#      complete list after it (mcp_unreadable), or a turn opened (mcp_turn_opened).
#   2  not inside herdr-core (HC_TERMINAL_ID unset, or hc missing: not_in_hc) or a required tool
#      missing: dispatch with background Bash instead.
#   3  timeout, nothing changed; start/ready: not ready within the time, or no time left to confirm
#      what it shows; prompt with delivered false, or mcp: nothing sent, the agent is not ready or
#      too little time is left (the screen in the JSON); prompt or wait with delivered true: the
#      turn is still going.
#   4  gone or stopped: the worker's terminal is gone or no longer runs it, the mode A worker was
#      stopped by a signal, or the worker is closing.
#   5  mode B agent at a dialog: the JSON holds the bottom of the screen.
#   6  mode B agent ended its turn without writing this turn's report, and the grace has passed.
#   7  mode A worker lost: its supervisor died without an exit record; the exit code is unknown.
#   8  prompt typed (or it may have been), but no start seen: after prompt's start check, or at the
#      end of wait's grace. state unconfirmed, delivered true, started false. The turn stays open:
#      wait for it; a second prompt is refused until the agent starts or the worker is closed.
#   64 usage error, unknown or duplicate id, closed worker, a wait after an undelivered prompt, a
#      prompt or mcp while a delivered turn is still open or another call types (turn_open), a
#      start or ready overtaken by a delivered prompt (turn_open), a wait while a prompt or mcp still
#      sends (delivering), a wait whose turn another call resolved and a newer one claimed
#      (turn_moved), mcp while the agent works (agent_working), an --env item hc owns
#      (env_reserved), foreign registry, other_session, or herdr_worker (a single-worker action on
#      an entry written by herdr-worker.sh, left untouched).
set -Eeuo pipefail

CONDUCTOR=${HC_TERMINAL_ID:-}
CONDUCTOR_SCOPE=${HC_SCOPE:-}
SESSION=${HC_SESSION:-default}
if [ -z "$CONDUCTOR" ]; then
  printf '%s\n' '{"ok":false,"error":{"code":"not_in_hc","message":"HC_TERMINAL_ID is not set: dispatch with background Bash instead"}}'
  exit 2
fi
if ! command -v hc > /dev/null; then
  printf '%s\n' '{"ok":false,"error":{"code":"not_in_hc","message":"hc is not on PATH: dispatch with background Bash instead"}}'
  exit 2
fi
for tool in jq flock setsid pgrep sha1sum base64; do
  command -v "$tool" > /dev/null || {
    printf '{"ok":false,"error":{"code":"missing_tool","message":"%s is not on PATH: dispatch with background Bash instead"}}\n' "$tool"
    exit 2
  }
done

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
HC_BIN=$(command -v hc)
HERDR_APP_BIN=$(command -v herdr-app 2> /dev/null || true)
MARK=WORKER_DONE_
GRACE=5   # seconds between TERM and KILL

# ---- output and errors
#
# A call ends in emit (its result) or fail (its error). fail inside a command substitution writes its
# object to FAILF and leaves only that subshell; the main shell then reports that first error, so a
# subshell's error is never lost and never printed twice.

MAINPID=$BASHPID
FAILF="" EMITTED=0 HCALL_EF=""
CLEANUP_AGENT=""  # unique agent_name reserved by this launch: found by hc get on failure
CLEANUP_PANE=""   # terminal address created by this launch, once known
CLEANUP_PGID="" CLEANUP_LSTART="" CLEANUP_SCOPE=""

on_exit() {
  [ "$EMITTED" = 1 ] || printf '%s\n' '{"ok":false,"error":{"code":"internal","message":"exited without a result"}}'
  [ -z "$FAILF" ] || rm -f "$FAILF"
  [ -z "$HCALL_EF" ] || rm -f "$HCALL_EF"   # an hc call cut short by a signal
}
trap on_exit EXIT
FAILF=$(mktemp "${TMPDIR:-/tmp}/hc-worker.XXXXXX" 2> /dev/null) || {
  jq -cn --arg d "${TMPDIR:-/tmp}" '{ok: false, error: {code: "tmp_unwritable", message: ("cannot create a temp file in " + $d)}}' &&
    EMITTED=1
  exit 1
}

error_json() {  # error_json CODE MESSAGE [DETAIL_JSON]
  jq -cn --arg c "$1" --arg m "$2" --argjson d "${3:-null}" \
    '{ok: false, error: ({code: $c, message: $m} + (if $d == null then {} else {detail: $d} end))}' 2> /dev/null ||
    jq -cn --arg c "$1" --arg m "$2" '{ok: false, error: {code: $c, message: $m}}'
}

fail() {  # fail EXIT CODE MESSAGE [DETAIL_JSON]
  trap - ERR
  set +e
  local st=$1 json
  json=$(error_json "$2" "$3" "${4:-null}")
  if [ "$BASHPID" != "$MAINPID" ]; then
    [ -s "$FAILF" ] || printf '%s %s\n' "$st" "$json" > "$FAILF"
    exit "$st"
  fi
  [ ! -s "$FAILF" ] || read -r st json < "$FAILF"
  # A prompt that fails before its send says so: nothing was delivered, whatever the registry holds.
  if [ "${SUB:-}" = prompt ] && [ "${PROMPT_SENT:-0}" = 0 ]; then
    json=$(jq -c '. + {delivered: false, report_ready: false}' <<< "$json" 2> /dev/null) || json=$(error_json internal "error object is not JSON")
  fi
  ! declare -F cleanup_after_failure > /dev/null || cleanup_after_failure "$(jq -r '.error.message' <<< "$json")"
  EMITTED=1
  printf '%s\n' "$json"
  exit "$st"
}

trap 'fail 1 internal "line $LINENO: $BASH_COMMAND exited $?"' ERR
trap 'fail 1 interrupted "stopped by SIGINT"' INT
trap 'fail 1 interrupted "stopped by SIGTERM"' TERM
trap 'fail 1 interrupted "stopped by SIGHUP"' HUP

emit() {  # emit EXIT OBJECT: print the call's result, with ok set from EXIT, and exit
  local st=$1 json
  [ ! -s "$FAILF" ] || fail 1 internal "an earlier step failed"
  json=$(jq -c --argjson ok "$([ "$st" = 0 ] && echo true || echo false)" '{ok: $ok} + del(.ok)' <<< "$2") ||
    fail 1 internal "result object is not JSON"
  CLEANUP_AGENT="" CLEANUP_PANE="" CLEANUP_PGID="" CLEANUP_LSTART="" CLEANUP_SCOPE=""
  EMITTED=1
  printf '%s\n' "$json"
  exit "$st"
}

as_json() {  # parse the whole string as one JSON value, else encode it as a JSON string
  jq -cs 'if length == 1 then .[0] else error("not a single JSON value") end' <<< "$1" 2> /dev/null ||
    jq -cn --arg t "$1" '$t'
}
now() { date -Iseconds; }
now_ms() { date +%s%3N; }
nap() {  # nap MS DEADLINE_MS: sleep MS, but never past the deadline
  local ms=$1 left=$(($2 - $(now_ms)))
  ((ms <= left)) || ms=$((left > 0 ? left : 0))
  sleep "$((ms / 1000)).$(printf '%03d' $((ms % 1000)))"
}

# ---- hc calls (always with HC_TERMINAL_ID unset)

HOUT="" HERR="" HSTATUS=0
hcall() {  # hcall ARGS...: env -u HC_TERMINAL_ID hc ARGS; stdout in HOUT, stderr in HERR, exit status in HSTATUS
  local ef
  ef=$(mktemp "${TMPDIR:-/tmp}/hc-worker.XXXXXX")
  HCALL_EF=$ef
  if HOUT=$(env -u HC_TERMINAL_ID "$HC_BIN" "$@" 2> "$ef"); then
    HERR="" HSTATUS=0
    rm -f "$ef"; HCALL_EF=""
    return 0
  else
    HSTATUS=$?
  fi
  HERR=$(< "$ef")
  rm -f "$ef"; HCALL_EF=""
  [ -n "$HERR" ] || HERR="{\"error\":{\"kind\":\"no_output\",\"message\":\"hc ${1:-} failed (exit $HSTATUS)\"}}"
  return 1
}
herr_kind() { jq -r '.error.kind // empty' <<< "$HERR" 2> /dev/null || true; }
is_not_found() { [ "$HSTATUS" = 3 ] || [ "$(herr_kind)" = not_found ]; }
hc_detail() {  # hc_detail: hc's stderr parsed as one JSON value (or text fallback), enriched with real exit_code
  jq -cn --argjson st "$HSTATUS" --argjson d "$(as_json "$HERR")" \
    'if ($d | type) == "object" then $d + {exit_code: $st} else {exit_code: $st, output: $d} end'
}
hc_fail() { fail 1 hc_error "hc ${1:-} failed (exit $HSTATUS)" "$(hc_detail)"; }
h() { hcall "$@" || hc_fail "$@"; }
hlook() {  # hlook ARGS...: 0 when hc has the terminal, 1 when not_found; any other error fails
  hcall "$@" && return 0
  if is_not_found; then return 1; fi
  hc_fail "$@"
}

# ---- best-effort desktop app naming

rename_tab() {  # rename_tab TAB_ID LABEL: 0 if renamed, 1 if app unavailable or failed
  [ -n "$HERDR_APP_BIN" ] || return 1
  if [[ $2 == -* ]]; then
    "$HERDR_APP_BIN" do tab.rename "$(jq -cn --arg id "$1" --arg name "$2" '{id: $id, name: $name}')" > /dev/null 2>&1
  else
    "$HERDR_APP_BIN" do tab.rename --id "$1" --name "$2" > /dev/null 2>&1
  fi
}
rename_space() {  # rename_space SPACE_ID LABEL: 0 if renamed, 1 if app unavailable or failed
  [ -n "$HERDR_APP_BIN" ] || return 1
  if [[ $2 == -* ]]; then
    "$HERDR_APP_BIN" do space.rename "$(jq -cn --arg id "$1" --arg name "$2" '{id: $id, name: $name}')" > /dev/null 2>&1
  else
    "$HERDR_APP_BIN" do space.rename --id "$1" --name "$2" > /dev/null 2>&1
  fi
}

# ---- arguments

SUB=${1:-}
[ $# -gt 0 ] && shift
RUN="" ID="" LABEL="" CWD="" HARNESS="" CMD_FILE="" KIND="" ARGS_FILE="" REPORT="" TEXT_FILE=""
TIMEOUT="" STATE="" MESSAGE="" WS_LABEL="" KEYS="" PAUSE="" ALL=0
ENVS=()
while [ $# -gt 0 ]; do
  case $1 in
    --all) ALL=1; shift; continue ;;
    --env=*) ENVS+=("${1#--env=}"); shift; continue ;;
    --run|--id|--label|--cwd|--harness|--cmd-file|--kind|--args-file|--report|--text-file|--timeout|--state|--message|--workspace-label|--env|--keys|--grace)
      [ $# -ge 2 ] || fail 64 usage "$1 needs a value" ;;
    *) fail 64 usage "unknown argument: ${1%%=*}" ;;   # never what follows an "=": it can be a secret
  esac
  case $1 in
    --run) RUN=$2 ;;
    --id) ID=$2 ;;
    --label) LABEL=$2 ;;
    --cwd) CWD=$2 ;;
    --harness) HARNESS=$2 ;;
    --cmd-file) CMD_FILE=$2 ;;
    --kind) KIND=$2 ;;
    --args-file) ARGS_FILE=$2 ;;
    --report) REPORT=$2 ;;
    --text-file) TEXT_FILE=$2 ;;
    --timeout) TIMEOUT=$2 ;;
    --state) STATE=$2 ;;
    --message) MESSAGE=$2 ;;
    --workspace-label) WS_LABEL=$2 ;;
    --env) ENVS+=("$2") ;;
    --keys) KEYS=$2 ;;
    --grace) PAUSE=$2 ;;
  esac
  shift 2
done

require() {  # require --flag VALUE ...
  while [ $# -gt 0 ]; do
    [ -n "$2" ] || fail 64 usage "$SUB needs $1"
    shift 2
  done
}
abs() { case $1 in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }

T=0
parse_timeout() {  # parse_timeout DEFAULT_MS: T from --timeout, decimal milliseconds from 100 to 86400000
  local v=${TIMEOUT:-$1}
  [[ $v =~ ^[0-9]{1,9}$ ]] || fail 64 usage "--timeout takes decimal milliseconds"
  T=$((10#$v))
  ((T >= 100 && T <= 86400000)) || fail 64 usage "--timeout must be 100 to 86400000 ms"
}

PAUSE_MS=0
parse_grace() {  # PAUSE_MS from --grace: how long a turn that ended without its report may stay quiet (default 300000)
  local v=${PAUSE:-300000}
  [[ $v =~ ^[0-9]{1,9}$ ]] || fail 64 usage "--grace takes decimal milliseconds"
  PAUSE_MS=$((10#$v))
  ((PAUSE_MS <= 86400000)) || fail 64 usage "--grace must be 0 to 86400000 ms"
}

check_id() {
  [[ $ID =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$ ]] || fail 64 usage "--id takes letters, digits, - and _ (e.g. T41-1)"
}

# ---- run and registry: <run>/workers.json, rewritten whole (temp file, check, rename) under a flock

run_slug() {  # the run folder's name without its date, whole words up to 8 characters
  local base slug="" part parts
  base=$(basename "$RUN" | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}-?//')
  IFS=- read -ra parts <<< "${base:-run}"
  for part in "${parts[@]}"; do
    [ -n "$part" ] || continue
    if [ -z "$slug" ]; then
      slug=${part:0:8}
    elif [ $((${#slug} + 1 + ${#part})) -le 8 ]; then
      slug=$slug-$part
    else
      break
    fi
  done
  printf '%s' "${slug:-run}"
}

check_reg_json() {  # check_reg_json JSON: verify run path and hc session on a registry snapshot
  local owner reg_sess
  owner=$(jq -r 'if type == "object" and (.workers | type) == "array" then (.run // "") else error("not a registry") end' <<< "$1" 2> /dev/null) ||
    fail 1 corrupt_registry "$REG is not a worker registry"
  [ "$owner" = "$RUN" ] ||
    fail 64 foreign_registry "$REG was written for run $owner, not $RUN: a copied registry is refused"
  reg_sess=$(jq -r '.session // empty' <<< "$1" 2> /dev/null || true)
  [ -z "$reg_sess" ] || [ "$reg_sess" = "$SESSION" ] ||
    fail 64 other_session "$REG belongs to hc session $reg_sess, not $SESSION"
}

check_unique_id() {  # check_unique_id REG_JSON: refuse exact or case-insensitive duplicate worker ids
  [ -z "$(jq -r --arg id "$ID" '.workers[] | select((.id | ascii_downcase) == ($id | ascii_downcase)) | .id' <<< "$1")" ] ||
    fail 64 duplicate_id "worker $ID conflicts with an existing worker id in $REG; a retry takes the next attempt number"
}

setup_run() {
  [ -d "$RUN" ] || fail 64 usage "--run is not a directory: $RUN"
  RUN=$(cd "$RUN" && pwd -P)
  REG=$RUN/workers.json LOCK=$RUN/workers.lock OUT=$RUN/out
  SLUG=$(run_slug)
  RUNTAG=$(printf '%s' "$RUN" | sha1sum | cut -c1-4)
  [ -s "$REG" ] || return 0
  check_reg_json "$(< "$REG")"
}

LOCKED=0
lock() {
  [ "$LOCKED" = 1 ] && return 0
  exec 9>> "$LOCK"
  flock -w 60 9 || fail 1 lock_timeout "$LOCK stayed locked for 60 s"
  LOCKED=1
}
unlock() {
  [ "$LOCKED" = 1 ] || return 0
  exec 9>&-
  LOCKED=0
}
reg_read() {
  if [ -s "$REG" ]; then
    cat "$REG"
  else
    jq -cn --arg r "$RUN" '{run: $r, session: null, space: null, space_new: false, space_label: null, space_named: null, conductor: null, pinned: false, workers: []}'
  fi
}
reg_try() {  # reg_try [jq options...] FILTER: rewrite the registry; status 1, file unchanged, on any failure
  local held=$LOCKED tmp=$REG.tmp.$BASHPID st=1
  if [ "$held" = 1 ] || { exec 9>> "$LOCK" && flock -w 60 9 && LOCKED=1; }; then
    if reg_read | jq "$@" > "$tmp" 2> /dev/null &&
      jq -e --arg r "$RUN" 'type == "object" and (.workers | type) == "array" and .run == $r' "$tmp" > /dev/null 2>&1 &&
      mv -f "$tmp" "$REG"; then
      st=0
    fi
    rm -f "$tmp"
    [ "$held" = 1 ] || unlock
  fi
  return "$st"
}
reg_apply() { reg_try "$@" || fail 1 registry_write "could not rewrite $REG; it is unchanged"; }

W=""   # the current worker's registry entry
load_worker() {
  local snap
  snap=$(reg_read)
  check_reg_json "$snap"
  W=$(jq -c --arg id "$ID" '.workers[] | select(.id == $id)' <<< "$snap")
  [ -n "$W" ] || fail 64 unknown_id "no worker $ID in $REG"
}
reload_worker() {
  local snap
  snap=$(reg_read)
  check_reg_json "$snap"
  W=$(jq -c --arg id "$ID" '.workers[] | select(.id == $id)' <<< "$snap")
}
wf() { jq -r --arg k "$1" '.[$k] // empty | if type == "object" or type == "array" then tojson else . end' <<< "$W"; }
update_worker() {  # update_worker PATCH [jq options...]: merge PATCH (evaluated on the entry) into it
  local patch=$1
  shift
  reg_apply --arg id "$ID" "$@" '(.workers[] | select(.id == $id)) |= (. + ('"$patch"'))'
  reload_worker
}
lifecycle() {  # lifecycle PATCH: the filter moving worker $id to state $new with PATCH, if the lifecycle allows
  printf '%s' '(.workers[] | select(.id == $id)) |=
    (if .state == "closed"
        or (($new | IN("closing", "closed") | not)
            and (.state == "closing" or (.state != $new and (.state | IN("finished", "stopped", "lost", "gone")))))
     then .
     else . + ('"$1"') + {state: $new} end)'
}
transition() {  # transition NEW PATCH [jq options...]: move to state NEW and merge PATCH, if the lifecycle allows
  local new=$1 patch=$2
  shift 2
  reg_apply --arg id "$ID" --arg new "$new" "$@" "$(lifecycle "$patch")"
  reload_worker
}
transition_try() {  # transition_try NEW PATCH [jq options...]: as transition, for failure paths: never fails
  local new=$1 patch=$2
  shift 2
  reg_try --arg id "$ID" --arg new "$new" "$@" "$(lifecycle "$patch")" || true
}
public() { jq -c 'del(.token, .report_snapshot, .hc_scope)' <<< "$W"; }
is_herdr_worker() {  # the current registry entry W was written by herdr-worker.sh (Herdr TUI), not hc-worker.sh
  jq -e '(has("workspace_id") or has("terminal_id")) or ((has("terminal_pid") or has("hc_scope") or has("space") or has("launcher")) | not)' <<< "$W" > /dev/null
}
require_hc_worker() {  # refuse a Herdr TUI entry before any hc, process or registry action
  ! is_herdr_worker ||
    fail 64 herdr_worker "worker $ID was started on the Herdr route, not herdr-core: left untouched; its pane in the Herdr TUI, or the owner, settles it"
}

agent_name() {  # agent_name KIND: <run slug>-<run tag>-<id>-<kind>, lower case, at most 32 characters
  local n
  n=$(printf '%s-%s-%s-%s' "$SLUG" "$RUNTAG" "$ID" "$1" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_\n-' '-')
  if [ ${#n} -gt 32 ]; then
    n=$(printf '%s-%s-%s-%s' "$SLUG" "$RUNTAG" "$(printf '%s' "$ID" | sha1sum | cut -c1-8)" "$1" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_\n-' '-')
  fi
  [[ $n =~ ^[a-z] ]] || n=w$n
  printf '%s' "${n:0:32}"
}

app_for_harness() {
  case $1 in
    claude|deepseek) printf claude-code ;;
    codex) printf codex ;;
    agy) printf antigravity ;;
    plain) printf '' ;;
  esac
}

# ---- hc terminal ownership and presence

TERM_ERR=""
TERM_KIND=""
terminal_ours_try() {  # 0: ours (HOUT: hc get), 1: absent/foreign (TERM_KIND set), 2: hc error (TERM_ERR set)
  local pane tpid agent
  TERM_ERR="" TERM_KIND=absent
  pane=$(wf pane_id) tpid=$(wf terminal_pid)
  if [ -n "$pane" ] && [ -n "$tpid" ] && [ "$tpid" != null ]; then
    if ! hcall get --json "$pane"; then
      if is_not_found; then TERM_KIND=absent; return 1; fi
      TERM_KIND=error
      TERM_ERR=$(jq -cn --arg m "hc get failed (exit $HSTATUS)" --argjson d "$(hc_detail)" \
        '{code: "hc_error", message: $m, detail: $d}')
      return 2
    fi
    if jq -e --argjson p "$tpid" --arg r "$RUNTAG" \
      '.pid == $p and .labels["orch.run"] == $r' <<< "$HOUT" > /dev/null; then
      TERM_KIND=ours
      return 0
    fi
    TERM_KIND=foreign
    return 1
  fi
  # A reserved starting/closing entry whose launch died before pane_id was saved: locate by unique agent_name.
  if [ -z "$pane" ] && [[ $(wf state) =~ ^(starting|closing)$ ]]; then
    agent=$(wf agent_name)
    [ -n "$agent" ] || { TERM_KIND=absent; return 1; }
    if ! hcall get --json "$agent"; then
      if is_not_found; then TERM_KIND=absent; return 1; fi
      TERM_KIND=error
      TERM_ERR=$(jq -cn --arg m "hc get failed (exit $HSTATUS)" --argjson d "$(hc_detail)" \
        '{code: "hc_error", message: $m, detail: $d}')
      return 2
    fi
    if jq -e --arg r "$RUNTAG" --arg id "$ID" \
      '.labels["orch.run"] == $r and .labels["orch.id"] == $id' <<< "$HOUT" > /dev/null; then
      TERM_KIND=ours
      return 0
    fi
    TERM_KIND=foreign
    return 1
  fi
  TERM_KIND=absent
  return 1
}

terminal_ours() {  # the terminal exists in hc (live or finished) with our recorded pid and orch.run = RUNTAG (HOUT: hc get)
  local rc=0
  terminal_ours_try || rc=$?
  if [ "$rc" = 2 ]; then hc_fail get; fi
  return "$rc"
}

pane_present() {  # terminal_ours AND state == "live" (HOUT: hc get)
  terminal_ours && jq -e '.state == "live"' <<< "$HOUT" > /dev/null
}

# ---- process groups and HC_SCOPE sweep

valid_pgid() {  # valid_pgid PGID: decimal integer >= 2 (never 0, 1, negative, or malformed)
  [[ ${1:-} =~ ^[0-9]+$ ]] && ((10#$1 >= 2))
}
proc_field() {  # proc_field PID N: field N of /proc/PID/stat after "pid (comm)" (1 = state, 2 = ppid, 20 = start time)
  awk -v n="$2" '{ sub(/^.*\) /, ""); print $n }' "/proc/$1/stat" 2> /dev/null || true
}
proc_scope() {  # proc_scope PID: print the process's exact NUL-delimited HC_SCOPE entry (own uid only)
  local entry
  [ -n "${1:-}" ] && [ "$1" != null ] && [ -O "/proc/$1/environ" ] && [ -r "/proc/$1/environ" ] || return 0
  while IFS= read -r -d '' entry || [ -n "$entry" ]; do
    case $entry in
      HC_SCOPE=*) printf '%s\n' "${entry#HC_SCOPE=}"; return 0 ;;
    esac
  done < "/proc/$1/environ" 2> /dev/null || true
}
group_live() {  # group_live PGID: the group's members that have not exited (zombies left out)
  local p
  valid_pgid "${1:-}" || return 0
  for p in $(pgrep -g "$1" 2> /dev/null || true); do
    [ "$(proc_field "$p" 1)" = Z ] || printf '%s\n' "$p"
  done
}
group_ours() {  # group_ours PGID LEADER_START: the recorded group still has a member
  local st
  valid_pgid "${1:-}" && [ -n "${2:-}" ] || return 1
  st=$(proc_field "$1" 20)
  if [ -n "$st" ] && [ "$st" != "$2" ]; then return 1; fi   # the pid now belongs to another process
  [ -n "$(group_live "$1")" ]
}
STOPPED=""
stop_group() {  # stop_group PGID LEADER_START: STOPPED = not_running, stopped, killed or survived
  local i
  if ! valid_pgid "${1:-}" || ! group_ours "$1" "$2"; then STOPPED=not_running; return 0; fi
  kill -TERM -- "-$1" 2> /dev/null || true
  for ((i = 0; i < GRACE * 10; i++)); do
    if ! group_ours "$1" "$2"; then STOPPED=stopped; return 0; fi
    sleep 0.1
  done
  if ! group_ours "$1" "$2"; then STOPPED=stopped; return 0; fi   # checked again just before the delayed KILL
  kill -KILL -- "-$1" 2> /dev/null || true
  for ((i = 0; i < 30; i++)); do
    if ! group_ours "$1" "$2"; then STOPPED=killed; return 0; fi
    sleep 0.1
  done
  STOPPED=survived
}

our_ancestors() {  # PIDs from $$ up to PID 1, never signalled by scope cleanup
  local p=$$ pp
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do
    printf '%s\n' "$p"
    pp=$(proc_field "$p" 2)
    [ -n "$pp" ] && [ "$pp" != "$p" ] || break
    p=$pp
  done
}

scope_excluded() {  # scope_excluded SCOPE: 0 if SCOPE must not be swept (conductor, another worker, live terminal, or lookup error)
  local scope=$1 caddr cpid cs other target pane agent ppid ps
  [ -n "$scope" ] && [ "$scope" != null ] || return 0
  [ -z "$CONDUCTOR_SCOPE" ] || [ "$scope" != "$CONDUCTOR_SCOPE" ] || return 0
  # Conductor terminal (current session's and the registry's recorded one). Fail closed on lookup errors.
  for caddr in "$CONDUCTOR" "$([ -n "${REG:-}" ] && [ -s "$REG" ] && reg_read | jq -r '.conductor // empty' || true)"; do
    [ -n "$caddr" ] || continue
    if hcall get --json "$caddr"; then
      if [ "$(jq -r '.state // empty' <<< "$HOUT")" = live ]; then
        cpid=$(jq -r '.pid // empty' <<< "$HOUT")
        cs=$(proc_scope "$cpid")
        [ -z "$cs" ] || [ "$scope" != "$cs" ] || return 0
      fi
    elif ! is_not_found; then
      return 0
    fi
  done
  # Any other worker's recorded scope in this run.
  if [ -n "${REG:-}" ] && [ -s "$REG" ]; then
    while IFS= read -r other; do
      [ -z "$other" ] || [ "$scope" != "$other" ] || return 0
    done < <(reg_read | jq -r --arg id "${ID:-}" '.workers[] | select(.id != $id and .hc_scope != null and .hc_scope != "") | .hc_scope')
  fi
  # If a terminal at pane_id or agent_name is still live (or cannot be verified), never sweep its scope.
  pane=$([ -n "$W" ] && wf pane_id || true)
  agent=$([ -n "$W" ] && wf agent_name || true)
  for target in "$pane" "$agent"; do
    [ -n "$target" ] || continue
    if hcall get --json "$target"; then
      if [ "$(jq -r '.state // empty' <<< "$HOUT")" = live ]; then
        ppid=$(jq -r '.pid // empty' <<< "$HOUT")
        ps=$(proc_scope "$ppid")
        [ -z "$ps" ] || [ "$scope" != "$ps" ] || return 0
      fi
    elif ! is_not_found; then
      return 0
    fi
  done
  return 1
}

scope_live() {  # scope_live SCOPE: non-zombie own-uid PIDs whose /proc/PID/environ carries HC_SCOPE=SCOPE
  local scope=$1 files=() f p st skip
  [ -n "$scope" ] && [ "$scope" != null ] || return 0
  for f in /proc/[0-9]*/environ; do
    [ -O "$f" ] && [ -r "$f" ] && files+=("$f")
  done
  [ ${#files[@]} -gt 0 ] || return 0
  skip=$'\n'$(our_ancestors)$'\n'"$BASHPID"$'\n'"$MAINPID"$'\n'
  while IFS= read -r f; do
    p=${f#/proc/}
    p=${p%/environ}
    case $skip in *$'\n'"$p"$'\n'*) continue ;; esac
    [ -O "/proc/$p/environ" ] || continue
    st=$(proc_field "$p" 1)
    [ -n "$st" ] && [ "$st" != Z ] || continue
    printf '%s\n' "$p"
  done < <(printf '%s\0' "${files[@]}" | xargs -0 -r grep -lzFx -- "HC_SCOPE=$scope" 2> /dev/null || true)
}

SCOPE_STOPPED=""
stop_scope() {  # stop_scope SCOPE: SCOPE_STOPPED = not_running, stopped, killed or survived
  local scope=$1 pids p i
  if scope_excluded "$scope"; then SCOPE_STOPPED=not_running; return 0; fi
  pids=$(scope_live "$scope")
  if [ -z "$pids" ]; then SCOPE_STOPPED=not_running; return 0; fi
  for p in $pids; do
    [ -O "/proc/$p/environ" ] && grep -zqFx -- "HC_SCOPE=$scope" "/proc/$p/environ" 2> /dev/null &&
      kill -TERM "$p" 2> /dev/null || true
  done
  for ((i = 0; i < GRACE * 10; i++)); do
    if [ -z "$(scope_live "$scope")" ]; then SCOPE_STOPPED=stopped; return 0; fi
    sleep 0.1
  done
  pids=$(scope_live "$scope")
  if [ -z "$pids" ]; then SCOPE_STOPPED=stopped; return 0; fi
  for p in $pids; do
    [ -O "/proc/$p/environ" ] && grep -zqFx -- "HC_SCOPE=$scope" "/proc/$p/environ" 2> /dev/null &&
      kill -KILL "$p" 2> /dev/null || true
  done
  for ((i = 0; i < 30; i++)); do
    if [ -z "$(scope_live "$scope")" ]; then SCOPE_STOPPED=killed; return 0; fi
    sleep 0.1
  done
  SCOPE_STOPPED=survived
}

cleanup_after_failure() {  # a failed launch leaves no terminal behind; lookup/kill errors stay closing
  [ -n "$CLEANUP_AGENT" ] || [ -n "$CLEANUP_PANE" ] || return 0
  local pane="" term_state=lookup_error kill_ok=0 closed=0 cpid i
  STOPPED="" SCOPE_STOPPED=""
  # Find the terminal by its unique agent_name (requiring both orch.run and orch.id), falling back
  # to CLEANUP_PANE only on authoritative not_found. Any non-not_found lookup error stays lookup_error.
  if [ -n "$CLEANUP_AGENT" ]; then
    if hcall get --json "$CLEANUP_AGENT"; then
      if jq -e --arg r "$RUNTAG" --arg id "${ID:-}" \
        '.labels["orch.run"] == $r and .labels["orch.id"] == $id' <<< "$HOUT" > /dev/null 2>&1; then
        pane=$(jq -r '.address // empty' <<< "$HOUT" 2> /dev/null || true)
        term_state=ours
      else
        term_state=foreign
      fi
    elif is_not_found; then
      if [ -n "$CLEANUP_PANE" ]; then
        if hcall get --json "$CLEANUP_PANE"; then
          if jq -e --arg r "$RUNTAG" --arg id "${ID:-}" \
            '.labels["orch.run"] == $r and .labels["orch.id"] == $id' <<< "$HOUT" > /dev/null 2>&1; then
            pane=$(jq -r '.address // empty' <<< "$HOUT" 2> /dev/null || true)
            term_state=ours
          else
            term_state=foreign
          fi
        elif is_not_found; then
          term_state=absent
        else
          term_state=lookup_error
        fi
      else
        term_state=absent
      fi
    else
      term_state=lookup_error
    fi
  elif [ -n "$CLEANUP_PANE" ]; then
    if hcall get --json "$CLEANUP_PANE"; then
      if jq -e --arg r "$RUNTAG" --arg id "${ID:-}" \
        '.labels["orch.run"] == $r and .labels["orch.id"] == $id' <<< "$HOUT" > /dev/null 2>&1; then
        pane=$(jq -r '.address // empty' <<< "$HOUT" 2> /dev/null || true)
        term_state=ours
      else
        term_state=foreign
      fi
    elif is_not_found; then
      term_state=absent
    else
      term_state=lookup_error
    fi
  fi

  if [ "$term_state" = ours ] && [ -n "$pane" ]; then
    if [ -z "$CLEANUP_SCOPE" ]; then
      cpid=$(jq -r '.pid // empty' <<< "$HOUT" 2> /dev/null || true)
      [ -z "$cpid" ] || CLEANUP_SCOPE=$(proc_scope "$cpid")
    fi
    if [ "$(jq -r '.state // empty' <<< "$HOUT" 2> /dev/null || true)" != live ]; then
      kill_ok=1
    elif hcall kill --json "$pane" || is_not_found || [ "$HSTATUS" = 11 ] || [ "$(herr_kind)" = finished ]; then
      for ((i = 0; i < 20; i++)); do
        if hcall get --json "$pane"; then
          if [ "$(jq -r '.state // empty' <<< "$HOUT" 2> /dev/null || true)" != live ]; then
            kill_ok=1
            break
          fi
        elif is_not_found; then
          kill_ok=1
          break
        else
          break
        fi
        sleep 0.1
      done
    fi
  fi

  if [ -z "$CLEANUP_PGID" ] && [ -n "${OUT:-}" ] && [ -n "${ID:-}" ] && [ -n "$W" ] && read_started; then
    CLEANUP_PGID=$(jq -r '.pgid // empty' <<< "$STARTED" 2> /dev/null || true)
    CLEANUP_LSTART=$(jq -r '.leader_start // empty' <<< "$STARTED" 2> /dev/null || true)
    [ -n "$CLEANUP_SCOPE" ] || CLEANUP_SCOPE=$(jq -r '.hc_scope // empty' <<< "$STARTED" 2> /dev/null || true)
  fi
  [ -z "$CLEANUP_PGID" ] || stop_group "$CLEANUP_PGID" "$CLEANUP_LSTART"

  # Sweep HC_SCOPE only when hc confirmed the terminal is ours (and stopped) or authoritatively absent.
  if { [ "$term_state" = ours ] && [ "$kill_ok" = 1 ]; } || [ "$term_state" = absent ]; then
    [ -z "$CLEANUP_SCOPE" ] || stop_scope "$CLEANUP_SCOPE"
  fi

  if [ "$term_state" = ours ] && [ "$kill_ok" = 1 ] && [ -n "$pane" ]; then
    if hcall rm --json "$pane" || is_not_found; then
      closed=1
    fi
  elif [ "$term_state" = absent ]; then
    # Authoritative not_found: reserved starting entry whose terminal is gone closes cleanly.
    closed=1
  fi
  [ -n "${REG:-}" ] && [ -n "$ID" ] || return 0
  # closed only when the terminal is verified gone and the worker stopped; else closing for retry.
  if [ "$closed" = 1 ] && [ "$STOPPED" != survived ] && [ "$SCOPE_STOPPED" != survived ]; then
    transition_try closed '{closed_at: $t, error: $m}' --arg t "$(now)" --arg m "$1"
  else
    transition_try closing '{error: $m}' --arg m "$1"
  fi
}

# ---- mode A

write_runner() {  # the terminal's runner out/<id>.sh and the worker's supervisor out/<id>.sup.sh
  local view="" carry="" v app
  case $HARNESS in claude|deepseek) view=$SCRIPT_DIR/stream.jq ;; esac
  app=$(app_for_harness "$HARNESS")
  if [ "$HARNESS" = codex ]; then
    # The companion keeps its jobs under CLAUDE_PLUGIN_DATA, tagged with the Claude session; hc runs
    # terminals from the login environment, so carry the conductor's values explicitly.
    for v in CLAUDE_PLUGIN_DATA CODEX_COMPANION_SESSION_ID; do
      [ -z "${!v:-}" ] || carry+="export $v=$(printf '%q' "${!v}")"$'\n'
    done
  fi
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Supervisor of worker %s of run %s, started by its runner %s.\n' "$ID" "$RUN" "$RUNNER"
    printf 'token=%q cwd=%q cmd=%q log=%q errf=%q pidf=%q startf=%q exitf=%q grace=%d\n' \
      "$TOKEN" "$CWD" "$CMD_FILE" "$LOG" "$ERRF" "$PIDF" "$STARTF" "$EXITF" "$GRACE"
    cat << 'BODY'
# herdr-core kills a terminal's own process group on hc kill, so the worker's parent lives here, in
# a session of its own. It runs the worker in a further session and process group, reaps it, stops
# what is left of its group, and only then writes the exit record: that record, not any line of
# output, says the worker ended. A stop (SIGHUP or SIGTERM here, SIGUSR1 for a Ctrl+C in the
# terminal, or the runner gone) stops the whole group: TERM, then KILL after $grace s. Started in the
# background of a script, this shell ignores SIGINT and cannot trap it, hence SIGUSR1.
set -u
view_pid=$1 view_start=$2
w="" lstart="" sig="" killer="" kstart="" watcher="" wstart="" reaped=""
pfield() { awk -v n="$2" '{ sub(/^.*\) /, ""); print $n }' "/proc/$1/stat" 2> /dev/null; }
self_start=$(pfield $$ 20)
group_left() {  # a member of the worker's group that has not exited
  local p
  for p in $(pgrep -g "$w" -s "$w" 2> /dev/null); do
    [ "$(pfield "$p" 1)" = Z ] || return 0
  done
  return 1
}
ours() {  # the worker's group is still the one started: its leader, if alive, has the recorded start time
  local st
  [[ ${w:-} =~ ^[0-9]+$ ]] && [ "$w" -ge 2 ] || return 1
  st=$(pfield "$w" 20)
  [ -z "$st" ] || [ "$st" = "$lstart" ] || return 1
  group_left
}
kill_own() {  # kill_own PID START: signal one of this shell's helpers only while it is still that process
  [ -n "$1" ] && [ "$(pfield "$1" 20)" = "$2" ] && kill "$1" 2> /dev/null
}
stop() {
  [ -z "$reaped" ] || return 0
  [ -n "$sig" ] || sig=$1
  [ -n "$w" ] && [ -n "$lstart" ] || return 0   # not started yet: the start below sees sig and stops it
  ours && kill -TERM -- "-$w" 2> /dev/null
  if [ -z "$killer" ]; then
    (trap - USR1 TERM HUP; sleep "$grace"; ours && kill -KILL -- "-$w" 2> /dev/null) &
    killer=$!
    kstart=$(pfield "$killer" 20)
  fi
}
trap 'stop HUP' HUP
trap 'stop INT' USR1
trap 'stop TERM' TERM
cd "$cwd" || exit 1
if [ -n "$errf" ]; then
  setsid -w bash "$cmd" < /dev/null >> "$log" 2> "$errf" &
else
  setsid -w bash "$cmd" < /dev/null >> "$log" 2>&1 &
fi
w=$!
lstart=$(pfield "$w" 20)
printf '%s %s\n' "$w" "$lstart" > "$pidf"
sc=""
case ${HC_SCOPE:-} in *[!A-Za-z0-9_.:-]*|'') ;; *) sc=$HC_SCOPE ;; esac
printf '{"token":"%s","supervisor_pid":%s,"supervisor_start":"%s","pgid":%s,"leader_start":"%s","hc_scope":"%s"}\n' \
  "$token" "$$" "$(pfield $$ 20)" "$w" "$lstart" "$sc" > "$startf.tmp" && mv -f "$startf.tmp" "$startf"
[ -z "$sig" ] || stop "$sig"
# The runner gone (terminal killed, runner exited) stops the worker.
(
  trap - USR1 TERM HUP
  while [ "$(pfield "$view_pid" 20)" = "$view_start" ] && [ "$(pfield "$view_pid" 1)" != Z ]; do sleep 1; done
  [ "$(pfield $$ 20)" = "$self_start" ] && kill -HUP $$
) &
watcher=$!
wstart=$(pfield "$watcher" 20)
# Reap the leader. wait -p names the pid that ended; a trapped signal interrupts wait and leaves the
# variable unset, so wait again until the leader itself is reaped.
while :; do
  p=""
  wait -n -p p "$w"
  s=$?
  [ "${p:-}" = "$w" ] && break
  if [ "$s" = 127 ]; then s=""; break; fi   # no longer this shell's child: its status is unknown
done
reaped=1
kill_own "$watcher" "$wstart"
# What the worker left in its group is stopped too: a finished worker leaves nothing running.
stray=false
if ours; then
  stray=true
  kill -TERM -- "-$w" 2> /dev/null
  i=0; while ours && [ $i -lt $((grace * 10)) ]; do sleep 0.1; i=$((i + 1)); done
  ours && kill -KILL -- "-$w" 2> /dev/null
  i=0; while ours && [ $i -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
fi
cleared=true
ours && cleared=false
kill_own "$killer" "$kstart"
st=null sj=null
[ -z "$s" ] || st=$s
[ -z "$sig" ] || sj="\"$sig\""
printf '{"token":"%s","status":%s,"signal":%s,"pgid":%s,"leader_start":"%s","stray":%s,"group_cleared":%s,"ended_at":"%s"}\n' \
  "$token" "$st" "$sj" "$w" "$lstart" "$stray" "$cleared" "$(date -Iseconds)" > "$exitf.tmp" && mv -f "$exitf.tmp" "$exitf"
BODY
  } > "$SUPF"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Terminal runner of worker %s of run %s, written by hc-worker.sh launch.\n' "$ID" "$RUN"
    printf 'token=%q id=%q cwd=%q sup=%q suplog=%q\n' "$TOKEN" "$ID" "$CWD" "$SUPF" "$SUPLOG"
    printf 'log=%q view=%q pidf=%q startf=%q exitf=%q markf=%q\n' "$LOG" "$view" "$PIDF" "$STARTF" "$EXITF" "$MARKF"
    printf 'app=%q label=%q mark=%q\n' "$app" "$LABEL" "$MARK"
    printf '%s' "$carry"
    cat << 'BODY'
# Reports the tab's state via OSC 7501, starts the supervisor in a session of its own, shows the
# worker's log, and once the supervisor has written the exit record reports done or error and prints
# the marker line (which only wakes a waiting conductor). Stays alive showing the log and watching
# out/<id>.mark for state updates until close kills the terminal.
set -u
s="" ss="" w="" t="" h="" last_mark=""
pstart() { awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$1/stat" 2> /dev/null; }
fwd() { [ -n "$s" ] && [ "$(pstart "$s")" = "$ss" ] && kill -"$1" "$s" 2> /dev/null; }   # the supervisor only
emit_status_b64() {
  local st=$1 mb=${2:-} seq="state=$1"
  [ "$st" != blocked ] || seq+=":kind=question"
  [ -z "$app" ] || seq+=":app=$app"
  [ -z "$mb" ] || seq+=":msg=$mb"
  printf '\033]7501;%s\033\\' "$seq"
}
emit_status() {
  local mb=""
  [ -z "${2:-}" ] || mb=$(printf '%s' "$2" | base64 | tr -d '\n')
  emit_status_b64 "$1" "$mb"
}
check_mark() {
  [ -e "$markf" ] || return 0
  local mn="" ms="" mb=""
  { IFS= read -r mn && IFS= read -r ms && { IFS= read -r mb || true; }; } < "$markf" 2> /dev/null || return 0
  [ -n "$mn" ] && [ "$mn" != "$last_mark" ] || return 0
  case $ms in working|blocked|idle) ;; *) return 0 ;; esac
  last_mark=$mn
  emit_status_b64 "$ms" "$mb"
}
strip_osc() {  # strip OSC sequences (ESC ] ... BEL or ESC ] ... ESC \) from forwarded log output
  awk '{
    line = $0
    while (1) {
      if (in_osc) {
        if (match(line, /(\007|\033\\)/)) {
          line = substr(line, RSTART + RLENGTH)
          in_osc = 0
        } else {
          line = ""
          break
        }
      } else {
        i = index(line, "\033]")
        if (i == 0) break
        printf "%s", substr(line, 1, i - 1)
        line = substr(line, i + 2)
        in_osc = 1
      }
    }
    if (!in_osc) printf "%s\n", line
    fflush()
  }'
}
wait_child() {  # wait_child PID: wait for child PID while polling out/<id>.mark every 0.5 s
  local target=$1 p r
  [ -n "$target" ] || return 0
  while :; do
    check_mark
    if [ -z "$h" ] || ! kill -0 "$h" 2> /dev/null; then
      sleep 0.5 & h=$!
    fi
    p=""
    wait -n -p p "$target" "$h" 2> /dev/null
    r=$?
    [ "${p:-}" = "$target" ] && break
    if [ "${p:-}" = "$h" ]; then
      h=""
      continue
    fi
    [ "$r" != 127 ] || kill -0 "$target" 2> /dev/null || break
  done
  if [ -n "$h" ]; then
    kill "$h" 2> /dev/null || true
    wait "$h" 2> /dev/null || true
    h=""
  fi
}
trap 'fwd HUP; [ -z "$h" ] || kill "$h" 2> /dev/null; exit 0' HUP
trap 'fwd USR1' INT
trap 'fwd TERM' TERM
cd "$cwd" || exit 1
: > "$log"
emit_status working "$label"
# The guard: a bare hc run by the worker reaches a throwaway core, never the conductor's.
# HC_SCOPE stays: close finds detached processes by it.
export HC_SESSION=orch-worker-guard
unset HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SOCKET
setsid bash "$sup" "$$" "$(pstart $$)" < /dev/null > "$suplog" 2>&1 &
s=$!
ss=$(pstart "$s")
i=0
while [ ! -s "$pidf" ] && [ $i -lt 100 ]; do check_mark; sleep 0.1; i=$((i + 1)); done
[ ! -s "$pidf" ] || read -r w _ < "$pidf"
# The terminal shows the log with OSC stripped; logs on disk stay raw. The exit record decides outcome.
if [ -n "$w" ]; then
  if [ -n "$view" ]; then
    tail -s 0.1 -n +1 -f --pid="$w" "$log" | jq -rR --unbuffered -f "$view" | strip_osc &
  else
    tail -s 0.1 -n +1 -f --pid="$w" "$log" | strip_osc &
  fi
  t=$!
fi
# Poll out/<id>.mark throughout both supervisor wait and log-viewer drain.
wait_child "$s"
wait_child "$t"
check_mark
code=lost stopped=""
if [ -s "$exitf" ] && grep -q "\"token\":\"$token\"" "$exitf"; then
  code=$(sed -n 's/.*"status":\([0-9]*\).*/\1/p' "$exitf")
  code=${code:-unknown}
  stopped=$(sed -n 's/.*"signal":"\([A-Z]*\)".*/\1/p' "$exitf")
fi
if [ -z "$stopped" ] && [ "$code" = 0 ]; then
  emit_status done "$label: exit 0"
elif [ -n "$stopped" ]; then
  emit_status error "$label: stopped by $stopped"
elif [ "$code" = lost ]; then
  emit_status error "$label: lost"
else
  emit_status error "$label: exit $code"
fi
printf '\n%s%s %s exit=%s\n' "$mark" "$id" "$token" "$code"
# A program's status clears when it exits, so stay alive showing the log and watching out/<id>.mark
# until close kills the terminal. Ctrl+C exits too.
trap '[ -z "$h" ] || kill "$h" 2> /dev/null; exit 0' INT TERM HUP
while :; do
  check_mark
  sleep 0.5 & h=$!
  wait "$h" 2> /dev/null
  h=""
done
BODY
  } > "$RUNNER"
}

STARTED=""
read_started() {  # STARTED: the supervisor's start record, when it carries this worker's token
  local f=$OUT/$ID.started tok
  STARTED=""
  [ -s "$f" ] || return 1
  tok=$(wf token)
  STARTED=$(jq -c --arg t "$tok" 'select(type == "object" and .token == $t)' "$f" 2> /dev/null) || STARTED=""
  [ -n "$STARTED" ]
}
EXIT_REC=""
read_exit_record() {  # EXIT_REC: the supervisor's exit record, when valid for this worker
  local f=$OUT/$ID.exit tok
  EXIT_REC=""
  [ -s "$f" ] || return 1
  tok=$(wf token)
  EXIT_REC=$(jq -c --arg t "$tok" \
    'select(type == "object" and .token == $t and ((.status | type) == "number" or .status == null))' "$f" 2> /dev/null) ||
    EXIT_REC=""
  [ -n "$EXIT_REC" ]
}
supervisor_alive() {  # the supervisor of the start record still runs
  local rp rs
  [ -n "$STARTED" ] || return 1
  rp=$(jq -r .supervisor_pid <<< "$STARTED") rs=$(jq -r .supervisor_start <<< "$STARTED")
  [ "$(proc_field "$rp" 20)" = "$rs" ] && [ "$(proc_field "$rp" 1)" != Z ]
}
group_of_worker() {  # PG and LS: the worker's process group, from the registry or the start record
  PG=$(wf pgid) LS=$(wf leader_start)
  if [ -z "$PG" ] && read_started; then
    PG=$(jq -r .pgid <<< "$STARTED") LS=$(jq -r .leader_start <<< "$STARTED")
  fi
}

record_outcome() {  # record what EXIT_REC says, unless the lifecycle has moved on (closed)
  local st sig i
  st=$(jq -r '.status // empty' <<< "$EXIT_REC") sig=$(jq -r '.signal // empty' <<< "$EXIT_REC")
  if [ -n "$st" ] && [ -z "$sig" ]; then
    transition finished '{exit_code: $r.status, stop_signal: null, ended_at: $r.ended_at, finished_at: $r.ended_at,
                          stray_stopped: $r.stray, group_cleared: $r.group_cleared}' --argjson r "$EXIT_REC"
  elif [ -n "$sig" ]; then
    transition stopped '{exit_code: $r.status, stop_signal: $r.signal, ended_at: $r.ended_at,
                         stray_stopped: $r.stray, group_cleared: $r.group_cleared}' --argjson r "$EXIT_REC"
  else
    transition lost '{exit_code: null, stop_signal: null, ended_at: $r.ended_at, group_cleared: $r.group_cleared}' \
      --argjson r "$EXIT_REC"
  fi
  # Give the live runner a brief moment to emit its final done/error OSC 7501 status if it is still
  # catching up with the supervisor's exit record.
  local want=error
  if [ "$(wf state)" = finished ] && [ "$(jq -r '.exit_code' <<< "$W")" = 0 ]; then want=done; fi
  for ((i = 0; i < 15; i++)); do
    pane_present || break
    [ "$(jq -r '.status.state // empty' <<< "$HOUT")" = "$want" ] && break
    sleep 0.1
  done
}

emit_outcome() {  # the worker's recorded outcome as wait's result
  local ex gone=false
  pane_present || gone=true
  case $(wf state) in
    finished) ex=0 ;;
    lost) ex=7 ;;
    *) ex=4 ;;   # stopped, or closing or closed while this wait ran
  esac
  emit "$ex" "$(jq -c --argjson g "$gone" \
    '{id, state, exit_code, stop_signal, timed_out: false, pane_gone: $g, out_log}
     + (if .killed_worker == null then {} else {killed_worker} end)' <<< "$W")"
}

wait_a() {
  local deadline left slice slice_s needle marker_seen=0 reason
  parse_timeout 7000000
  deadline=$(($(now_ms) + T))
  needle="${MARK}${ID} $(wf token)"
  while :; do
    reload_worker
    case $(wf state) in finished|stopped|lost|closing|closed) emit_outcome ;; esac
    if read_exit_record; then record_outcome; emit_outcome; fi
    read_started || true
    local present=0 target=""
    if pane_present; then
      present=1
      target=$(jq -r '.address // empty' <<< "$HOUT")
    fi
    if [ "$(wf state)" != starting ]; then
      if [ -n "$STARTED" ] && ! supervisor_alive; then
        # The supervisor is gone. Its record may have landed a moment ago.
        if read_exit_record; then record_outcome; emit_outcome; fi
        group_of_worker
        if group_ours "$PG" "$LS"; then
          if [ "$present" = 0 ]; then
            # No terminal and no runner: nothing supervises the worker any more, so it stops here.
            stop_group "$PG" "$LS"
            transition lost '{exit_code: null, ended_at: $t, killed_worker: $k}' --arg t "$(now)" --arg k "$STOPPED"
            emit_outcome
          fi
          # The terminal is there but the supervisor is not: the worker runs on unreaped; look again.
        else
          transition lost '{exit_code: null, ended_at: $t}' --arg t "$(now)"
          emit_outcome
        fi
      elif [ -z "$STARTED" ] && [ "$present" = 0 ]; then
        # The terminal went before the supervisor ever started.
        transition lost '{exit_code: null, ended_at: $t}' --arg t "$(now)"
        emit_outcome
      fi
    fi
    left=$((deadline - $(now_ms)))
    if [ "$left" -le 0 ]; then
      emit 3 "$(jq -c '{id, state, exit_code: null, timed_out: true, pane_gone: false, out_log}' <<< "$W")"
    fi
    slice=$((left < 3000 ? left : 3000))
    if [ "$present" = 1 ] && [ -n "$target" ] && [ -n "$STARTED" ] && [ "$marker_seen" = 0 ] && [ "$slice" -ge 100 ]; then
      # Recheck the exit record immediately before subscribing so a completion during the checks
      # above is never missed; the 3 s slice bounds any completion in the remaining gap.
      if read_exit_record; then record_outcome; emit_outcome; fi
      slice_s=$(printf '%d.%03d' $((slice / 1000)) $((slice % 1000)))
      # The marker only wakes this loop; the exit record decides. A marker without a record switches
      # to polling every 2 s. A blocked/error status also ends hc wait --output at once, so nap
      # briefly if no exit record is present yet.
      if hcall wait --json "$target" --output "$needle" --timeout "$slice_s"; then
        reason=$(jq -r '.reason // empty' <<< "$HOUT")
        case $reason in
          output) read_exit_record || marker_seen=1 ;;
          status) read_exit_record || nap 1000 "$deadline" ;;
          timeout|exit|*) ;;
        esac
      else
        case $(herr_kind) in
          not_found|finished) ;;
          *) [ "$HSTATUS" = 3 ] || [ "$HSTATUS" = 11 ] || hc_fail wait ;;
        esac
      fi
    else
      nap "$([ "$marker_seen" = 1 ] && echo 2000 || echo 1000)" "$deadline"
    fi
  done
}

ensure_conductor_pinned() {  # ensure recorded conductor (if live) has herdr.pinned=1; never fails launch
  local cond
  cond=$(reg_read | jq -r '.conductor // empty')
  [ -n "$cond" ] || return 0
  if ! hcall get --json "$cond"; then
    is_not_found || reg_try '.pinned = false' || true
    return 0
  fi
  if [ "$(jq -r '.state // empty' <<< "$HOUT")" != live ]; then
    return 0
  fi
  if [ "$(jq -r '.labels["herdr.pinned"] // empty' <<< "$HOUT")" = 1 ]; then
    reg_try '.pinned = true' || true
    return 0
  fi
  if hcall label --json "$cond" herdr.pinned=1; then
    reg_try '.pinned = true' || true
  else
    reg_try '.pinned = false' || true
  fi
}

# ---- reserving and spawning a worker's terminal (both modes)

SPACE="" SPACE_NEW=false SPACE_LABEL="" SPACE_NAMED=null INIT_RUN=0 SPACE_UPDATE=0 AGENT="" TAB="" PANE=""
reserve_begin() {  # takes the lock, checks the registry and the id, and settles the run's own space (SPACE...)
  local reg_snap own_space cur_space cur_space_new cur_cond cur_sess
  lock
  reg_snap=$(reg_read)
  check_reg_json "$reg_snap"
  check_unique_id "$reg_snap"
  own_space="orch-$RUNTAG"
  cur_space=$(jq -r '.space // empty' <<< "$reg_snap")
  cur_space_new=$(jq -r '.space_new // false' <<< "$reg_snap")
  cur_cond=$(jq -r '.conductor // empty' <<< "$reg_snap")
  cur_sess=$(jq -r '.session // empty' <<< "$reg_snap")
  INIT_RUN=0 SPACE_UPDATE=0
  if [ -z "$cur_cond" ] || [ -z "$cur_sess" ]; then
    INIT_RUN=1
    h get --json "$CONDUCTOR"
  fi
  if [ "$cur_space" = "$own_space" ] && [ "$cur_space_new" = true ]; then
    SPACE=$cur_space
    SPACE_NEW=true
    SPACE_LABEL=$(jq -r '.space_label // empty' <<< "$reg_snap")
    SPACE_NAMED=$(jq -r 'if .space_named == true then "true" elif .space_named == false then "false" else "null" end' <<< "$reg_snap")
  else
    SPACE=$own_space
    SPACE_NEW=true
    SPACE_LABEL=${WS_LABEL:-run $SLUG}
    SPACE_NAMED=false
    SPACE_UPDATE=1
  fi
}
reserve_commit() {  # reserve_commit ENTRY: the starting entry (and run session/conductor/space as needed), before spawning or pinning
  if [ "$INIT_RUN" = 1 ] || [ "$SPACE_UPDATE" = 1 ]; then
    reg_apply --argjson e "$1" --argjson init "$INIT_RUN" --argjson upd "$SPACE_UPDATE" \
      --arg sess "$SESSION" --arg cond "$CONDUCTOR" \
      --arg sp "$SPACE" --argjson sn "$SPACE_NEW" --arg sl "$SPACE_LABEL" --argjson snamed "$SPACE_NAMED" \
      '(if $init == 1 then
          (if (.session // "") == "" then .session = $sess else . end)
          | (if (.conductor // "") == "" then .conductor = $cond | .pinned = false else . end)
        else . end)
       | (if $upd == 1 then
            .space = $sp | .space_new = $sn
            | .space_label = (if $sl == "" then null else $sl end) | .space_named = $snamed
          else . end)
       | .workers += [$e]'
  else
    reg_apply --argjson e "$1" '.workers += [$e]'
  fi
  load_worker
  CLEANUP_AGENT=$AGENT
  # Ensure the recorded conductor (if still live) carries herdr.pinned=1; a failed pin never fails a launch.
  ensure_conductor_pinned
}
spawn_terminal() {  # spawn_terminal SCRIPT: the worker's terminal runs "bash SCRIPT"; records PANE, its pid and scope; unlocks
  local tpid="" hscope="" tab_named=false i
  h run --bg --json --no-parent --no-notify \
    --name "$AGENT" \
    --cwd "$CWD" \
    --label "orch.run=$RUNTAG" \
    --label "orch.id=$ID" \
    --label "herdr.space=$SPACE" \
    --label "herdr.tab=$TAB" \
    -- bash "$1"
  PANE=$(jq -r '.address // empty' <<< "$HOUT")
  [ -n "$PANE" ] || fail 1 hc_error "hc run returned no terminal address" "$(as_json "$HOUT")"
  CLEANUP_PANE=$PANE

  for ((i = 0; i < 20; i++)); do
    h get --json "$PANE"
    tpid=$(jq -r '.pid // empty' <<< "$HOUT")
    [[ $tpid =~ ^[0-9]+$ ]] && break
    sleep 0.1
  done
  [[ $tpid =~ ^[0-9]+$ ]] || fail 1 hc_error "hc get $PANE returned no pid" "$(as_json "$HOUT")"
  hscope=$(proc_scope "$tpid")
  CLEANUP_SCOPE=$hscope

  if [ "$SPACE_NEW" = true ] && [ "$SPACE_NAMED" = false ] && [ -n "$SPACE_LABEL" ]; then
    if rename_space "$SPACE" "$SPACE_LABEL"; then
      reg_apply '.space_named = true'
    fi
  fi
  if rename_tab "$TAB" "$LABEL"; then tab_named=true; fi

  update_worker '{pane_id: $pane, terminal_pid: $tpid, tab_named: $tn,
    hc_scope: (if $sc == "" then null else $sc end)}' \
    --arg pane "$PANE" --argjson tpid "$tpid" --argjson tn "$tab_named" --arg sc "$hscope"
  unlock
}

cmd_launch() {
  require --run "$RUN" --id "$ID" --label "$LABEL" --cwd "$CWD" --harness "$HARNESS" --cmd-file "$CMD_FILE"
  setup_run
  check_id
  case $HARNESS in claude|codex|deepseek|agy|plain) ;; *) fail 64 usage "--harness must be claude, codex, deepseek, agy or plain" ;; esac
  [ -d "$CWD" ] || fail 64 usage "--cwd is not a directory: $CWD"
  [ -f "$CMD_FILE" ] || fail 64 usage "--cmd-file not found: $CMD_FILE"
  CWD=$(cd "$CWD" && pwd -P)
  CMD_FILE=$(abs "$CMD_FILE")
  mkdir -p "$OUT"
  LOG=$OUT/$ID.log ERRF=$OUT/$ID.err RUNNER=$OUT/$ID.sh SUPF=$OUT/$ID.sup.sh SUPLOG=$OUT/$ID.sup.log
  PIDF=$OUT/$ID.pid STARTF=$OUT/$ID.started EXITF=$OUT/$ID.exit MARKF=$OUT/$ID.mark
  case $HARNESS in codex|plain) ERRF="" ;; esac
  AGENT=$(agent_name "$HARNESS")
  TOKEN=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  TAB="orch-$RUNTAG-$ID"

  local pane i entry

  reserve_begin
  rm -f "$PIDF" "$STARTF" "$EXITF" "$MARKF"
  write_runner

  entry=$(jq -cn --arg id "$ID" --arg label "$LABEL" --arg h "$HARNESS" --arg agent "$AGENT" --arg cwd "$CWD" \
    --arg cmd "$CMD_FILE" --arg runner "$RUNNER" --arg log "$LOG" --arg err "$ERRF" --arg tok "$TOKEN" \
    --arg sp "$SPACE" --arg tab "$TAB" --arg t "$(now)" \
    '{id: $id, label: $label, harness: $h, mode: "A", agent_name: $agent, checkout: $cwd, cmd_file: $cmd,
      runner: $runner, out_log: $log, out_err: (if $err == "" then null else $err end), token: $tok,
      space: $sp, tab_id: $tab, tab_named: false, pane_id: null, terminal_pid: null,
      hc_scope: null, pgid: null, leader_start: null, state: "starting", exit_code: null,
      stop_signal: null, started_at: $t, ended_at: null, finished_at: null, shown: null}')

  reserve_commit "$entry"
  spawn_terminal "$RUNNER"
  pane=$PANE

  for ((i = 0; i < 60; i++)); do
    if read_started; then break; fi
    sleep 0.25
  done
  if [ -z "$STARTED" ]; then
    local tstate=gone texit=null
    if terminal_ours_try; then
      tstate=$(jq -r '.state // "unknown"' <<< "$HOUT")
      texit=$(jq -r 'if .exit_code == null then "null" else (.exit_code | tostring) end' <<< "$HOUT")
    fi
    fail 1 runner_not_started "the worker did not start within 15 s (see $SUPLOG)" \
      "$(jq -cn --arg id "$ID" --arg pane "$pane" --arg agent "$AGENT" --arg slog "$SUPLOG" --arg olog "$LOG" \
        --arg ts "$tstate" --argjson te "$texit" \
        '{id: $id, pane_id: $pane, agent_name: $agent, supervisor_log: $slog, out_log: $olog, terminal_state: $ts, terminal_exit_code: $te}')"
  fi
  CLEANUP_PGID=$(jq -r .pgid <<< "$STARTED") CLEANUP_LSTART=$(jq -r .leader_start <<< "$STARTED")
  if [ -z "$CLEANUP_SCOPE" ]; then
    CLEANUP_SCOPE=$(jq -r '.hc_scope // empty' <<< "$STARTED")
  fi
  update_worker '{pgid: $s.pgid, leader_start: $s.leader_start}
    + (if (.hc_scope == null or .hc_scope == "") and ($s.hc_scope // "") != "" then {hc_scope: $s.hc_scope} else {} end)' \
    --argjson s "$STARTED"
  transition running '{}'

  # Confirm the runner's startup OSC 7501 report reached hc.
  local reported=false
  for ((i = 0; i < 20; i++)); do
    if hlook get --json "$pane" && jq -e '.reported == true' <<< "$HOUT" > /dev/null; then
      reported=true
      break
    fi
    sleep 0.1
  done
  emit 0 "$(public | jq -c --argjson r "$reported" '. + {reported: $r}')"
}

# ---- mode B: interactive agents

# The agent's own status, read with hc get in the same call that acts on it. A terminal counts as
# the agent's only while hc shows it live with the recorded pid and the run's label (pane_present).
AGENT_STATUS="" B_TURN=0 B_STATUS_MS=0 B_ADDR="" B_PIDS=""
term_b() {  # the worker's terminal is ours and live; sets AGENT_STATUS (unknown: no report yet), B_TURN, B_STATUS_MS, B_ADDR, B_PIDS
  AGENT_STATUS=gone B_TURN=0 B_STATUS_MS=0 B_ADDR="" B_PIDS=""
  pane_present || return 1
  AGENT_STATUS=$(jq -r '.status.state // "unknown"' <<< "$HOUT")
  B_TURN=$(jq -r '.turn // 0 | floor' <<< "$HOUT")
  B_STATUS_MS=$(jq -r '.status_ms // 0 | floor' <<< "$HOUT")
  B_ADDR=$(jq -r '.address // empty' <<< "$HOUT")
  B_PIDS=$(jq -r '[.foreground.pid, .pid] | map(select(type == "number")) | unique | map(tostring) | join(" ")' <<< "$HOUT")
  [ -n "$B_ADDR" ]
}
screen_text() {  # the screen of the worker's terminal, read only while hc shows it as ours (live or finished); else ""
  local addr
  terminal_ours_try || return 0
  addr=$(jq -r '.address // empty' <<< "$HOUT")
  [ -n "$addr" ] || return 0
  if hcall read "$addr"; then printf '%s\n' "$HOUT"; fi
}
cut_screen() {  # cut_screen TEXT: the last 40 rows down to the last row with text (ignoring trailing "[hc] " notes)
  awk '{ sub(/[[:space:]]+$/, ""); row[NR] = $0; if ($0 != "" && $0 !~ /^\[hc\] /) last = NR }
    END { for (i = (last > 40 ? last - 39 : 1); i <= last; i++) print row[i] }' <<< "$1"
}
strip_hc_notes() {  # strip_hc_notes TEXT: drop leading and trailing blank and "[hc] " note rows
  awk '{ sub(/[[:space:]]+$/, ""); row[NR] = $0; if ($0 != "" && $0 !~ /^\[hc\] /) { if (!first) first = NR; last = NR } }
    END { if (first) for (i = first; i <= last; i++) print row[i] }' <<< "$1"
}
screen_tail() {  # the screen's last 40 rows down to its last row with text: what a result carries and the screen rules read
  cut_screen "$(screen_text)"
}

report_sig() {  # the report file's identity now: inode, size, modification time (or "absent")
  local f
  f=$(wf report)
  # A report is a regular file, also through a symlink: the signature is the file's own, not the link's.
  if [ -f "$f" ]; then stat -L -c '%i:%s:%.9Y' "$f" 2> /dev/null || printf absent; else printf absent; fi
}
report_fresh() {  # the report is a non-empty regular file written during the current turn
  local f
  f=$(wf report)
  [ "$(wf turn)" -gt 0 ] && [ -f "$f" ] && [ -s "$f" ] && [ "$(report_sig)" != "$(wf report_snapshot)" ]
}

# Secrets never leave in a result. An --env item is secret when its name holds KEY, TOKEN, SECRET,
# PASS, AUTH, CREDENTIAL or COOKIE (any case); start writes those values, as data, to
# out/<id>.secrets.json. Every screen and free-text status field of a result has each one replaced
# with <redacted>. jq reads the file itself, per worker and per call. Without a valid file (a JSON
# array of strings) the whole text is withheld.
SECRET_NAME_RE='KEY|TOKEN|SECRET|PASS|AUTH|CREDENTIAL|COOKIE'
SEC_ARGS=()
sec_args() {  # SEC_ARGS: jq options giving $sec, the current worker's secrets file slurped, or [null] without a valid one
  local f
  f=$(wf secrets)
  if [ -n "$f" ] && [ -f "$f" ] && jq -se 'length == 1 and (.[0] | type == "array" and all(.[]; type == "string"))' "$f" > /dev/null 2>&1; then
    SEC_ARGS=(--slurpfile sec "$f")
  else
    SEC_ARGS=(--argjson sec '[null]')
  fi
}
RED_JQ='def red: if ($sec | length) != 1 or ($sec[0] | type != "array" or (all(.[]; type == "string") | not)) then "<withheld: redaction data missing>"
  else reduce ($sec[0] | map(select(length > 0)) | unique | sort_by(-length))[] as $v (.; split($v) | join("<redacted>")) end;'
B_REASON=""   # why a Codex screen is not ready for input (viewer, no_empty_composer); shown as not_ready
b_json() {  # b_json [SCREEN] [false]: a mode B worker's state as a result; false: this prompt never reached the send
  sec_args
  jq -c --arg st "${AGENT_STATUS:-unknown}" --arg sc "${1:-}" --arg d "${2:-}" --arg nr "$B_REASON" "${SEC_ARGS[@]}" \
    "$RED_JQ"'
    {id, agent_name, agent_status: $st, state, turn, delivered: (if $d == "false" then false else .delivered end),
      started: (if $d == "false" then false else .started end), report_turn, report,
      report_ready: ($d != "false" and .turn > 0 and .report_turn == .turn and .delivered != false), session_id}
     + (if .session_ambiguous then {session_ambiguous: true} else {} end)
     + (if $nr == "" then {} else {not_ready: $nr} end)
     + (if $sc == "" then {} else {screen: ($sc | red)} end)' <<< "$W"
}
emit_b() { emit "$1" "$(b_json "${2:-}" "${3:-}")"; }   # emit_b EXIT [SCREEN] [false]
gone_b() { transition gone '{}'; AGENT_STATUS=gone; emit_b 4 "$(screen_tail)" "${1:-}"; }   # gone_b [false]
READY_TURN=0   # the undelivered turn start or ready saw at entry: their state writes apply only while the worker is on it
r_commit() {  # r_commit NEW: start's or ready's state write, only while no prompt has delivered a turn since it began
  reg_apply --arg id "$ID" --arg new "$1" --argjson tn "$READY_TURN" \
    '(.workers[] | select(.id == $id and .turn == $tn and .delivered != true
        and (.state | IN("gone", "closing", "closed") | not))) |= (. + {state: $new})'
  reload_worker
  [ "$(wf turn)" = "$READY_TURN" ] && [ "$(delivered)" != true ] ||
    fail 64 turn_open "a prompt delivered turn $(wf turn) while this check ran: follow it with wait"
  # Only a lost worker is 4: another start or ready may have written its own state since.
  [[ ! $(wf state) =~ ^(gone|closing|closed)$ ]] || { AGENT_STATUS=gone; emit_b 4; }
}
blocked_b() {  # blocked_b [SCREEN]: start or ready at a dialog; the result's screen is SCREEN or a fresh read
  r_commit blocked; AGENT_STATUS=blocked; emit_b 5 "${1:-$(screen_tail)}"
}

# Codex's "Trust this folder?" reports no status at all, and its hooks review may not either, so for
# Codex the bottom of the screen is read too. A dialog there is a selected option ("› 1. ...") in
# the last twelve rows with, below it, a key hint row naming enter ("enter continue · esc back")
# and no composer row (a "›" row that is not an option). A finished turn whose transcript holds a
# numbered line and the word Enter has its composer below them, so it is not a dialog.
codex_dialog() {  # codex_dialog TEXT: Codex's screen ends in a dialog
  local -a rows
  local n i sel=-1 hint=0
  mapfile -t rows < <(sed -e 's/[[:space:]]*$//' -e '/^$/d' <<< "$1")
  n=${#rows[@]}
  [ "$n" -gt 0 ] || return 1
  for ((i = n - 1; i >= 0 && i >= n - 12; i--)); do
    if [[ ${rows[i]} =~ ^\ *›\ *[0-9]+\.\  ]]; then sel=$i; break; fi
  done
  [ "$sel" -ge 0 ] || return 1
  for ((i = sel + 1; i < n; i++)); do
    if [[ ${rows[i]} =~ ^\ *› ]]; then return 1; fi
    if [[ ${rows[i],,} =~ (^|[^a-z])enter([^a-z]|$) ]]; then hint=1; fi
  done
  [ "$hint" = 1 ]
}

# Codex takes typed input only in its empty composer, with focus and no popup. Its footer's passive
# hints, " for shortcuts" and " for agents", are Codex's own sign of exactly that: it draws them only
# then (codex-rs/tui/src/bottom_pane/chat_composer/passive_hints.rs; herdr-worker.sh's codex_screen
# reads the same rule). A draft, the history search, a slash or file menu, a dialog, the document
# viewer and a pane too narrow for the hints all lack them, so nothing is typed there.
codex_composer() {  # codex_composer TEXT: the bottom of a Codex screen is its empty composer with focus and no popup
  local -a rows
  local n i comp=-1 last2
  mapfile -t rows < <(sed -e 's/[[:space:]]*$//' -e '/^$/d' <<< "$1")
  n=${#rows[@]}
  [ "$n" -gt 0 ] || return 1
  last2=$((n > 2 ? n - 2 : 0))
  # The composer is the last row that starts with "›", within the last eight rows (not a "› 1." option).
  for ((i = n - 1; i >= 0 && i >= n - 8; i--)); do
    if [[ ${rows[i]} == '›'* ]]; then comp=$i; break; fi
  done
  [ "$comp" -ge 0 ] || return 1
  ! [[ ${rows[comp]} =~ ^›\ *[0-9]+\.\  ]] || return 1
  # A passive hint follows it, in the last two rows.
  for ((i = (comp + 1 > last2 ? comp + 1 : last2); i < n; i++)); do
    if [[ ${rows[i]} == *' for shortcuts'* || ${rows[i]} == *' for agents'* ]]; then return 0; fi
  done
  return 1
}
# Codex 0.173.0's document viewer (codex-rs/tui/src/app/sidebar_document_tests.rs) draws its own
# footer in place of the composer's hints: "↑/↓ read · f3 find · Tab link · … Esc close". Seen with
# Codex reporting idle and its composer drawn but not focused, so a prompt typed there starts no turn.
codex_viewer() {  # codex_viewer TEXT: the bottom rows show the document viewer's footer
  local rows
  rows=$(sed -e 's/[[:space:]]*$//' -e '/^$/d' <<< "$1" | tail -n 4)
  grep -q -F -- 'f3 find' <<< "$rows" && grep -q -E -- '↑/↓ read|Tab link|Esc close' <<< "$rows"
}
codex_input_ready() {  # codex_input_ready TEXT: 0 at Codex's empty composer; else 1 with B_REASON viewer or no_empty_composer
  # The viewer goes first: its footer beside a hint still means the composer has no focus.
  if codex_viewer "$1"; then B_REASON=viewer; return 1; fi
  codex_composer "$1" && return 0
  B_REASON=no_empty_composer
  return 1
}

# A background task the agent still runs shows in the bottom rows of its screen: Antigravity's footer
# reads "1 task(s) · /tasks". The other wordings are a guess for agents that word it differently.
BG_TASK_RE='(^|[^0-9A-Za-z])[1-9][0-9]* (task\(s\)|(background|running) (task|shell|command|agent)s?|(task|shell|command|agent)s? (still )?running)'
bg_task_shown() {  # bg_task_shown TEXT: the bottom five rows of the screen show a background task
  local rows
  rows=$(sed -e 's/[[:space:]]*$//' -e '/^$/d' <<< "$1" | tail -n 5)
  grep -q -E -i -- "$BG_TASK_RE" <<< "$rows"
}

# Session ids come from the agent's own open files (the pids hc get shows), and only when exactly
# one id fits. Claude: its /tmp/claude-<uid>/<cwd-slug>/<session-id>/tasks folder. Codex: its open
# rollout whose session_meta has no parent thread (a sub-agent's rollout has one). Pi and Antigravity:
# an open session file or conversation database, if they hold one open.
UUID_RE='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
open_files() {  # open_files PID...: what the processes' open file descriptors point at (own uid only)
  local p
  for p in "$@"; do
    [[ $p =~ ^[0-9]+$ ]] && [ -O "/proc/$p" ] || continue
    command find "/proc/$p/fd" -maxdepth 1 -type l -printf '%l\n' 2> /dev/null || true
  done
}
session_from_files() {  # the agent's session id from its open files: exactly one, or nothing
  local files ids="" f pids
  read -ra pids <<< "$B_PIDS"
  [ ${#pids[@]} -gt 0 ] || return 0
  files=$(open_files "${pids[@]}" | sort -u)
  [ -n "$files" ] || return 0
  case $(wf harness) in
    claude) ids=$(sed -n -E "s#^.*/claude-$(id -u)/[^/]+/($UUID_RE)/tasks\$#\\1#p" <<< "$files" | sort -u) ;;
    codex)
      ids=$(sed -n -E "\\#/sessions/.*/rollout-[^/]*-$UUID_RE\\.jsonl\$#p" <<< "$files" |
        while IFS= read -r f; do
          head -n 1 "$f" 2> /dev/null | jq -r 'select(.type == "session_meta" and .payload.parent_thread_id == null
            and (.payload.source | type) == "string") | .payload.id // empty' 2> /dev/null || true
        done | sed '/^$/d' | sort -u) ;;
    pi) ids=$(sed -n -E "s#^.*/sessions/[^/]+/[^/]*_($UUID_RE)\\.jsonl\$#\\1#p" <<< "$files" | sort -u) ;;
    agy) ids=$(sed -n -E "s#^.*/conversations/($UUID_RE)\\.db(-wal|-shm)?\$#\\1#p" <<< "$files" | sort -u) ;;
  esac
  case $ids in ''|*$'\n'*) ;; *) printf '%s' "$ids" ;; esac
}
codex_rollout_session() {  # the checkout's Codex rollout ids written since the agent started: one id, "many" or nothing
  local dir since ids
  dir=${CODEX_HOME:-$HOME/.codex}/sessions
  since=$(wf started_ms)
  [ -d "$dir" ] && [ -n "$since" ] || return 0
  # Written since the start, to the millisecond: a resumed session appends to its old file.
  # No step may exit non-zero (pipefail and the ERR trap): none found is an empty answer, not an error.
  ids=$({ command find "$dir" -name 'rollout-*.jsonl' -printf '%T@ %p\n' 2> /dev/null || true; } |
    awk -v s="$since" '$1 * 1000 >= s { sub(/^[^ ]+ /, ""); print }' |
    while IFS= read -r f; do
      head -n 1 "$f" 2> /dev/null | jq -r --arg c "$(wf checkout)" \
        'select(.type == "session_meta" and .payload.cwd == $c and .payload.originator == "codex-tui"
                and .payload.parent_thread_id == null and (.payload.source | type) == "string") | .payload.id' 2> /dev/null || true
    done | sed '/^$/d' | sort -u)
  case $ids in
    '') ;;
    *$'\n'*) printf many ;;
    *) printf '%s' "$ids" ;;
  esac
}
session_fill() {  # session_fill [rollout]: record the agent's session id once it is known as this agent's
  # The open files decide. Without them, a Codex agent whose turn has ended (rollout) takes the id of
  # the checkout's one rollout written since its start; two such rollouts (two Codex agents in one
  # checkout) leave it unset and mark it session_ambiguous. A lookup never fails the call.
  local found
  found=$(session_from_files 2> /dev/null) || found=""
  if [ -z "$found" ] && [ "${1:-}" = rollout ] && [ "$(wf harness)" = codex ] &&
    [ -z "$(wf session_id)" ] && [ "$(wf session_ambiguous)" != true ]; then
    found=$(codex_rollout_session)
    if [ "$found" = many ]; then
      found=""
      update_worker '{session_ambiguous: true}'
    fi
  fi
  if [ -n "$found" ] && [ "$found" != "$(wf session_id)" ]; then
    update_worker '{session_id: $s} + (if .session_ambiguous then {session_ambiguous: false} else {} end)' --arg s "$found"
  fi
}

# A call has one deadline, set when it starts. A confirmation must fit in what is left, with READ_MS
# for the read that ends it; in_time checks the deadline again just before each final answer.
READ_MS=250
in_time() { [ "$(now_ms)" -le "$1" ]; }   # in_time DEADLINE_MS
BLOCKED_SEEN=0
unblock_grace() {  # unblock_grace DEADLINE_MS: 0 waited (look again), 1 already used in this call, 2 no room for it
  # Right after keys answer a dialog the agent can still report blocked: allow 3 s for a change, once.
  local i
  [ "$BLOCKED_SEEN" = 0 ] || return 1
  [ "$(($1 - $(now_ms)))" -ge "$((3000 + READ_MS))" ] || return 2
  BLOCKED_SEEN=1
  for ((i = 0; i < 12; i++)); do
    sleep 0.25
    term_b || return 0
    [ "$AGENT_STATUS" = blocked ] || return 0
  done
  return 0
}
wait_working() {  # wait_working DEADLINE_MS: hc wait while the agent works, at most 30 s and never past the deadline
  local left slice t0
  t0=$(now_ms)
  left=$(($1 - t0))
  slice=$((left < 30000 ? left : 30000))
  [ "$slice" -ge 100 ] || return 0
  if ! hcall wait --json "$B_ADDR" --timeout "$(printf '%d.%03d' $((slice / 1000)) $((slice % 1000)))"; then
    case $(herr_kind) in
      not_found|finished) ;;
      *) [ "$HSTATUS" = 3 ] || [ "$HSTATUS" = 11 ] || hc_fail wait ;;
    esac
  fi
  # hc wait returns at once for anything but working; a quick return is never a reason to spin.
  [ "$(($(now_ms) - t0))" -ge 250 ] || nap 250 "$1"
}

START_MS=3000   # after hc send's own start check (~5 s), how long a prompt still looks for its turn to start
start_seen() {  # start_seen HC_TURN DEADLINE_MS: 0 once the agent shows a turn after the send, 1 if not within START_MS
  # A start is a working look, or hc's turn count past its value at the send together with this
  # turn's report (a turn that started and ended between two looks). A dialog, a report alone or a
  # terminal that went away prove nothing; a gone agent is 4.
  local until=$(($(now_ms) + START_MS))
  [ "$until" -le "$2" ] || until=$2
  while :; do
    term_b || gone_b
    if [ "$AGENT_STATUS" = working ] || { [ "$B_TURN" -gt "$1" ] && report_fresh; }; then return 0; fi
    [ "$(now_ms)" -lt "$until" ] || return 1
    nap 250 "$until"
  done
}

not_ready_b() {  # not_ready_b [SCREEN]: start or ready ends with 3 (not ready in time, or no room left to confirm it)
  [ "$READY_TURN" != 0 ] || r_commit starting
  emit_b 3 "${1:-$(screen_tail)}"
}

startup_settle() {  # startup_settle DEADLINE_MS: ready (0), at a dialog (5), gone (4) or not ready in time (3)
  local dialog=0 was_dialog have_still=0 was_still still_prev="" raw="" norm="" text="" read_ok g need left
  READY_TURN=$(wf turn)
  while :; do
    # Every pass starts unconfirmed: only a Codex dialog or still screen read on the pass right after one confirms it.
    was_dialog=$dialog dialog=0 was_still=$have_still have_still=0 text="" read_ok=0 B_REASON=""
    term_b || gone_b
    [ -n "$(wf session_id)" ] || session_fill
    if [ "$(wf harness)" = codex ] && [[ $AGENT_STATUS =~ ^(unknown|idle|done)$ ]]; then
      if hcall read "$B_ADDR"; then
        read_ok=1
        raw=$HOUT
        norm=$(strip_hc_notes "$raw")
        text=$(cut_screen "$raw")
        if codex_dialog "$norm"; then
          # A dialog counts once a read a full second later still shows it: right after keys answer
          # one, the first read can still show it.
          if [ "$was_dialog" = 1 ]; then in_time "$1" || not_ready_b "$text"; blocked_b "$text"; fi
          [ "$(($1 - $(now_ms)))" -ge "$((1000 + READ_MS))" ] || not_ready_b "$text"
          dialog=1
          nap 1000 "$1"
          continue
        fi
      elif is_not_found || [ "$HSTATUS" = 11 ] || [ "$(herr_kind)" = finished ]; then
        gone_b
      fi
    fi
    case $AGENT_STATUS in
      blocked)
        g=0; unblock_grace "$1" || g=$?
        case $g in 0) continue ;; 2) not_ready_b ;; *) in_time "$1" || not_ready_b; blocked_b ;; esac ;;
      idle|done)
        if [ "$(wf harness)" != codex ]; then in_time "$1" || not_ready_b; r_commit ready; emit_b 0; fi
        # Codex works for a moment right after it starts and draws a welcome animation: ready only
        # once its status has stood for 3 s and two raw reads 500 ms apart match (with [hc] notes dropped).
        need=$((3000 - ($(now_ms) - B_STATUS_MS)))
        if [ "$need" -gt 0 ]; then
          [ "$(($1 - $(now_ms)))" -ge "$((need + 500 + READ_MS))" ] || not_ready_b "$text"
          nap "$need" "$1"
          continue
        fi
        if [ "$read_ok" = 1 ]; then
          # Only Codex's empty composer, with focus and no popup, is ready for a prompt.
          if ! codex_input_ready "$norm"; then
            [ "$(($1 - $(now_ms)))" -ge "$((500 + READ_MS))" ] || not_ready_b "$text"
            nap 500 "$1"
            continue
          fi
          if [ "$was_still" = 1 ] && [ "$norm" = "$still_prev" ]; then
            in_time "$1" || not_ready_b "$text"
            r_commit ready
            emit_b 0
          fi
          [ "$(($1 - $(now_ms)))" -ge "$((500 + READ_MS))" ] || not_ready_b "$text"
          have_still=1
          still_prev=$norm
          nap 500 "$1"
          continue
        fi ;;
    esac
    left=$(($1 - $(now_ms)))
    [ "$left" -ge 100 ] || not_ready_b "$text"
    # hc wait returns at once unless the agent reports working, so only then; else look again shortly.
    if [ "$AGENT_STATUS" = working ]; then wait_working "$1"; else nap 500 "$1"; fi
  done
}

TURN_SEEN=0   # the turn this call claimed (prompt) or follows (wait): its lifecycle writes apply only while the worker is on it
b_commit() {  # b_commit NEW PATCH [jq options...]: move the worker to NEW with PATCH, only while it is still on turn TURN_SEEN
  # A call overtaken by another (its turn resolved and a newer one claimed) writes nothing and is 64
  # turn_moved. A turn another call reported is final for it: its recorded result (0) is the answer.
  # gone, closing and closed stay.
  local new=$1 patch=$2
  shift 2
  reg_apply --arg id "$ID" --arg new "$new" --argjson tn "$TURN_SEEN" "$@" \
    '(.workers[] | select(.id == $id and .turn == $tn and (.state | IN("reported", "gone", "closing", "closed") | not)))
       |= (. + ('"$patch"') + {state: $new})'
  reload_worker
  [ "$(wf turn)" = "$TURN_SEEN" ] ||
    fail 64 turn_moved "turn $TURN_SEEN was resolved by another call and the worker is on turn $(wf turn): run status"
  case $(wf state) in
    "$new") ;;
    reported) emit_b 0 ;;               # another wait collected this turn first
    *) AGENT_STATUS=gone; emit_b 4 ;;   # gone, closing or closed
  esac
}

settle_b() {  # settle_b DEADLINE_MS: after a delivered prompt, until the turn ends with its report, a dialog, or time is up
  # hc's turn counter goes up each time the status leaves working; hc_turn is its value when the
  # prompt went in. The turn has ended once the counter is above it and the agent is not working.
  # A turn that ended without its report is not final yet: an agent can end its turn while a
  # background command runs and start a new one when it ends. It gets PAUSE_MS, counted from the
  # later of the prompt and its last status change, and again from every look that finds a
  # background task on screen, to work again or write the report.
  # Every lifecycle write is bound to the turn this call follows (b_commit).
  local base anchor text g
  base=$(wf hc_turn) anchor=$(wf prompted_ms) TURN_SEEN=$(wf turn)
  [[ $base =~ ^[0-9]+$ ]] || base=0
  [[ $anchor =~ ^[0-9]+$ ]] || anchor=0
  while :; do
    term_b || gone_b
    [ -n "$(wf session_id)" ] || session_fill
    # A prompt whose start is not proved (started false) starts with a working look, or with hc's
    # turn count past its value at the send together with this turn's report (a turn too quick to
    # see). A dialog or a report alone proves nothing.
    if [ "$(jq -r .started <<< "$W")" = false ] &&
      { [ "$AGENT_STATUS" = working ] || { [ "$B_TURN" -gt "$base" ] && report_fresh; }; }; then
      b_commit working '{started: true}'
    fi
    case $AGENT_STATUS in
      blocked)
        g=0; unblock_grace "$1" || g=$?
        case $g in 0) continue ;; 2) emit_b 3 ;; *) in_time "$1" || emit_b 3; b_commit blocked '{}'; emit_b 5 "$(screen_tail)" ;; esac ;;
      working)
        [ "$(($1 - $(now_ms)))" -ge 100 ] || emit_b 3
        wait_working "$1"
        continue ;;
    esac
    # idle, done, error, or no report at all
    if [ "$B_TURN" -gt "$base" ] && report_fresh; then
      in_time "$1" || emit_b 3
      session_fill rollout
      b_commit reported '{report_turn: .turn}'
      emit_b 0
    fi
    [ "$B_STATUS_MS" -le "$anchor" ] || anchor=$B_STATUS_MS
    text=$(screen_tail)
    # A background task on screen holds the turn open whatever the grace, --grace 0 included.
    if bg_task_shown "$text"; then
      anchor=$(now_ms)
    elif [ "$(($(now_ms) - anchor))" -ge "$PAUSE_MS" ]; then
      in_time "$1" || emit_b 3
      session_fill rollout
      # A prompt never seen to start stays open (8): its text may still sit in the agent's input.
      if [ "$(jq -r .started <<< "$W")" = false ]; then b_commit unconfirmed '{}'; emit_b 8 "$text"; fi
      b_commit settled '{}'
      emit_b 6 "$text"
    fi
    [ "$(($1 - $(now_ms)))" -ge 100 ] || emit_b 3
    nap 1000 "$1"
  done
}

NATIVE=()
read_args() {  # one argument per line, passed as is; empty lines are skipped, a trailing CR dropped
  local line
  NATIVE=()
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    [ -z "$line" ] || NATIVE+=("$line")
  done < "$ARGS_FILE"
}
write_launcher() {  # out/<id>.launch.sh: the agent's environment and argv, so neither goes on hc's command line
  local e k prog=$KIND
  rm -f "$LAUNCHER" "$SECRETS"
  (
    umask 077
    {
      printf '#!/usr/bin/env bash\n'
      printf '# Launcher of mode B worker %s, written by hc-worker.sh start. It can hold secrets (--env).\n' "$ID"
      for e in "${ENVS[@]}"; do printf 'export %s=%q\n' "${e%%=*}" "${e#*=}"; done
      # The guard: a bare hc run by the worker reaches a throwaway core, never the conductor's.
      printf 'export HC_SESSION=orch-worker-guard\n'
      # The agent must not act as its own terminal towards hc; HC_SCOPE stays, close finds leftovers by it.
      printf 'unset HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SOCKET\n'
      # The program is found on the PATH set above. Codex runs its commands outside hc without --no-daemon.
      printf 'exec %q' "$prog"
      [ "$KIND" != codex ] || printf ' --no-daemon'
      for e in "${NATIVE[@]}"; do printf ' %q' "$e"; done
      printf '\n'
    } > "$LAUNCHER"
    # The secret values as data, for the redaction: a JSON array of strings. They go to jq on its
    # input, never on a command line.
    for e in "${ENVS[@]}"; do
      k=${e%%=*}
      [[ ${k^^} =~ $SECRET_NAME_RE ]] && [ -n "${e#*=}" ] || continue
      printf '%s' "${e#*=}" | base64 -w0
      echo
    done | jq -Rnc '[inputs | select(length > 0) | @base64d]' > "$SECRETS.tmp" && mv -f "$SECRETS.tmp" "$SECRETS"
  )
  jq -e 'type == "array"' "$SECRETS" > /dev/null 2>&1 || fail 1 internal "could not write $SECRETS"
}

cmd_start() {
  require --run "$RUN" --id "$ID" --label "$LABEL" --cwd "$CWD" --kind "$KIND" --args-file "$ARGS_FILE" --report "$REPORT"
  setup_run
  check_id
  case $KIND in
    claude|pi|agy) parse_timeout 60000 ;;
    codex) parse_timeout 120000 ;;   # Codex starts its MCP servers first
    *) fail 64 usage "--kind must be claude, codex, pi or agy" ;;
  esac
  [ -d "$CWD" ] || fail 64 usage "--cwd is not a directory: $CWD"
  [ -f "$ARGS_FILE" ] || fail 64 usage "--args-file not found: $ARGS_FILE"
  local e n=0
  for e in "${ENVS[@]}"; do
    n=$((n + 1))
    # Only the key is ever echoed: the value can be a secret, and so can an item with no "=".
    [[ $e == *=* ]] || fail 64 usage "--env takes KEY=VALUE (--env item $n has no =)"
    [[ $e =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || fail 64 usage "--env takes KEY=VALUE (--env item $n: bad key ${e%%=*})"
    case ${e%%=*} in
      # hc's own: the scope is how close finds what the agent detached, and the rest say which core
      # and terminal (HC_SESSION is the guard's).
      HC_SCOPE|HC_TERMINAL_ID|HC_TERMINAL_SOCKET|HC_SOCKET|HC_SESSION) fail 64 env_reserved "--env may not set ${e%%=*}: hc sets it" ;;
    esac
  done
  CWD=$(cd "$CWD" && pwd -P)
  REPORT=$(abs "$REPORT")
  mkdir -p "$(dirname "$REPORT")" || fail 64 usage "cannot create the report's folder: $(dirname "$REPORT")"
  read_args
  mkdir -p "$OUT"
  LAUNCHER=$OUT/$ID.launch.sh SECRETS=$OUT/$ID.secrets.json
  AGENT=$(agent_name "$KIND")
  TAB="orch-$RUNTAG-$ID"
  local entry

  reserve_begin
  write_launcher
  entry=$(jq -cn --arg id "$ID" --arg label "$LABEL" --arg k "$KIND" --arg agent "$AGENT" --arg cwd "$CWD" \
    --arg report "$REPORT" --arg launcher "$LAUNCHER" --arg secrets "$SECRETS" --arg sp "$SPACE" --arg tab "$TAB" \
    --arg t "$(now)" --argjson ms "$(now_ms)" \
    '{id: $id, label: $label, harness: $k, mode: "B", agent_name: $agent, checkout: $cwd, report: $report,
      launcher: $launcher, secrets: $secrets, session_id: null, space: $sp, tab_id: $tab, tab_named: false, pane_id: null,
      terminal_pid: null, hc_scope: null, state: "starting", turn: 0, hc_turn: null, delivered: null,
      report_turn: null, report_snapshot: null, prompted_at: null, prompted_ms: null, started_at: $t, started_ms: $ms}')
  reserve_commit "$entry"
  spawn_terminal "$LAUNCHER"
  # The agent is recorded with its terminal, pid and scope. From here an error or a signal in this
  # call must not end it: close does that.
  CLEANUP_AGENT="" CLEANUP_PANE="" CLEANUP_PGID="" CLEANUP_LSTART="" CLEANUP_SCOPE=""
  startup_settle "$(($(now_ms) + T))"
}

mode_b_worker() {  # the current worker is an open mode B worker
  [ "$(wf mode)" = B ] || fail 64 usage "$SUB is for mode B workers; $ID is mode A"
  [ "$(wf state)" != closed ] || fail 64 closed "worker $ID is closed"
  case $(wf state) in gone|closing) AGENT_STATUS=gone; emit_b 4 "" "$([ "$SUB" != prompt ] || echo false)" ;; esac
}
delivered() { jq -r .delivered <<< "$W"; }   # true, false (the last prompt was refused) or null (none yet)

cmd_ready() {
  require --run "$RUN" --id "$ID"
  setup_run
  parse_timeout 60000
  local deadline=$(($(now_ms) + T))
  load_worker
  require_hc_worker
  mode_b_worker
  [ "$(delivered)" != true ] ||
    fail 64 usage "ready is for an agent with no delivered prompt (the first, or one refused at a dialog); after a delivered prompt use wait"
  startup_settle "$deadline"
}

cmd_keys() {
  require --run "$RUN" --id "$ID" --keys "$KEYS"
  setup_run
  load_worker
  require_hc_worker
  mode_b_worker
  local keys k
  read -ra keys <<< "$KEYS"
  [ ${#keys[@]} -gt 0 ] || fail 64 usage "--keys needs at least one key name"
  for k in "${keys[@]}"; do [[ $k != -* ]] || fail 64 usage "--keys takes key names (enter, esc, down), not options: $k"; done
  term_b || gone_b
  if ! hcall keys --json "$B_ADDR" "${keys[@]}"; then
    case $(herr_kind) in
      invalid_params) fail 64 usage "hc refused the keys: $(jq -r '.error.message // "unknown key"' <<< "$HERR" 2> /dev/null || true)" ;;
      not_found|finished) gone_b ;;
      *) [ "$HSTATUS" != 3 ] && [ "$HSTATUS" != 11 ] || gone_b; hc_fail keys ;;
    esac
  fi
  emit 0 "$(jq -c --arg k "$KEYS" '{id, agent_name, state, keys: $k}' <<< "$W")"
}

# One call types into a mode B worker at a time: prompt and mcp hold out/<id>.claim.lock (fd 6) from
# their first look to the end of the send and its start check, never through a turn's long wait.
claim_input() {
  exec 6>> "$OUT/$ID.claim.lock"
  # Up to 1 s, past a wait's brief shared hold; another prompt or mcp holds it for seconds.
  flock -w 1 6 || fail 64 turn_open "another call holds worker $ID's input claim (a prompt or mcp sending): wait for it, then run status"
  # Read again under the claim: every check from here sees what the last claim left.
  reload_worker
  mode_b_worker
}
turn_open_b() {  # a delivered turn is still open: nothing is sent
  emit 64 "$(b_json "" false | jq -c --arg m "turn $(wf turn) is still open: wait for it (at a dialog: answer it, then wait)" \
    '{error: {code: "turn_open", message: $m}} + .')"
}
REVERT='{"delivered":false}'   # what a refused prompt writes back; once it claimed a turn, the whole record from before
revert_b() {  # revert_b [STATE]: write REVERT (and STATE) back, only while the worker is on turn TURN_SEEN
  reg_apply --arg id "$ID" --arg new "${1:-}" --argjson b "$REVERT" --argjson tn "$TURN_SEEN" \
    '(.workers[] | select(.id == $id and .turn == $tn and (.state | IN("gone", "closing", "closed") | not))) |=
       (. + $b + (if $new == "" then {} else {state: $new} end))'
  reload_worker
}
refuse_b() {  # refuse_b EXIT [STATE] [SCREEN]: nothing was sent and no turn opened
  revert_b "${2:-}"
  emit_b "$1" "${3:-}" false
}

cmd_prompt() {
  require --run "$RUN" --id "$ID" --text-file "$TEXT_FILE"
  setup_run
  parse_timeout 7000000
  parse_grace
  local deadline=$(($(now_ms) + T)) text="" cond=() ht hs
  load_worker
  require_hc_worker
  mode_b_worker
  [ -f "$TEXT_FILE" ] || fail 64 usage "--text-file not found: $TEXT_FILE"
  [ -s "$TEXT_FILE" ] || fail 64 usage "--text-file is empty: $TEXT_FILE"
  [ "$(stat -c %s "$TEXT_FILE")" -le 100000 ] ||
    fail 64 usage "--text-file is over 100000 bytes: put the text in a file and name it in the prompt"
  claim_input
  term_b || gone_b false
  # One open turn at a time. A delivered turn stays open until wait resolves it (its report, 6, or
  # gone), also after a prompt or wait that timed out or stopped at a dialog. A second prompt then
  # would take over its report snapshot, so it is refused and sends nothing; the turn, its hc
  # counter and its snapshot stay as they are.
  if [ "$(delivered)" = true ] && [[ $(wf state) =~ ^(working|blocked|unconfirmed)$ ]]; then turn_open_b; fi
  # A prompt that is refused opens no turn: the record goes back to before it, with delivered
  # false, so no wait can take an earlier turn's report for this prompt's.
  TURN_SEEN=$(wf turn)
  BEFORE=$(jq -c '{turn, hc_turn, report_snapshot, prompted_at, prompted_ms, started, state, delivered: false}' <<< "$W")
  if [ "$(wf harness)" = codex ] && [[ $AGENT_STATUS =~ ^(unknown|idle|done)$ ]]; then
    # A Codex dialog can report no status, or idle: the screen says so. Nothing is sent.
    text=$(screen_tail)
    if codex_dialog "$text"; then AGENT_STATUS=blocked; refuse_b 5 blocked "$text"; fi
    # Only Codex's empty composer takes a prompt: a draft, a menu or the document viewer (Codex
    # reports idle under it) would swallow the text. Nothing is typed, and nothing is closed for it.
    if [[ $AGENT_STATUS =~ ^(idle|done)$ ]] && ! codex_input_ready "$text"; then refuse_b 3 "" "$text"; fi
  fi
  case $AGENT_STATUS in
    blocked) refuse_b 5 blocked "$(screen_tail)" ;;
    idle) cond=(--if idle) ;;   # checked and sent in one hc call
    done) ;;                    # hc send --if takes no "done": this look, then a plain send
    *) refuse_b 3 "" "$(screen_tail)" ;;   # working, error, or no report yet
  esac
  # Delivery needs time left: with less than 200 ms nothing is sent (3, delivered false).
  [ "$((deadline - $(now_ms)))" -ge 200 ] || refuse_b 3
  # The turn starts before the prompt goes out, so a report written by this turn always counts. The
  # claim is one write that checks the turn is still the one seen and not open.
  reg_apply --arg id "$ID" --argjson tn "$TURN_SEEN" --argjson ht "$B_TURN" --arg s "$(report_sig)" --arg t "$(now)" \
    --argjson ms "$(now_ms)" \
    '(.workers[] | select(.id == $id and .turn == $tn and (.state | IN("gone", "closing", "closed") | not)
        and ((.delivered == true and (.state | IN("working", "blocked", "unconfirmed"))) | not))) |=
       (. + {state: "working", turn: (.turn + 1), hc_turn: $ht, delivered: true, started: false, report_snapshot: $s,
             prompted_at: $t, prompted_ms: $ms})'
  reload_worker
  [ "$(wf turn)" = "$((TURN_SEEN + 1))" ] || turn_open_b
  TURN_SEEN=$(wf turn) REVERT=$BEFORE
  # hc holds a send while a person is mid-draft (up to about 90 s), then types it after the draft.
  # The call is never cut short: a send stopped half-way may still arrive.
  PROMPT_SENT=1
  if hcall send --json "${cond[@]}" -- "$B_ADDR" "$(< "$TEXT_FILE")"; then
    # hc's answer is transport: the text went in. hc's own start check (started: the agent went
    # working within a few seconds) or the turn seen here says the agent took it.
    ht=$(jq -r '.turn // empty' <<< "$HOUT" 2> /dev/null || true)
    hs=$(jq -r 'if .started == true then "yes" else "no" end' <<< "$HOUT" 2> /dev/null || echo no)
    [[ $ht =~ ^[0-9]+$ ]] || ht=$B_TURN
    update_worker '{hc_turn: $ht, prompted_ms: $ms}' --argjson ht "$ht" --argjson ms "$(now_ms)"
    if [ "$hs" = yes ] || start_seen "$ht" "$deadline"; then
      update_worker '{started: true}'
    else
      # Typed, but no start seen: the text may sit in a draft or a viewer. The turn stays open, so no
      # second prompt overlaps it; wait still collects a late start.
      b_commit unconfirmed '{}'
      emit_b 8 "$(screen_tail)"
    fi
  else
    case $(herr_kind):$HSTATUS in
      blocked:*|*:9) AGENT_STATUS=blocked; refuse_b 5 blocked "$(screen_tail)" ;;
      status_mismatch:*|*:10) term_b || true; refuse_b 3 "" "$(screen_tail)" ;;
      not_found:*|finished:*|*:3|*:11) revert_b gone; AGENT_STATUS=gone; emit_b 4 "" false ;;
      *)
        # hc says when it typed nothing (an output that has not settled, say): then nothing was sent.
        if hc_nothing_typed; then term_b || true; refuse_b 3 "" "$(screen_tail)"; fi
        # Otherwise it may still have been typed: the turn stays open, unconfirmed, with hc's error.
        b_commit unconfirmed '{}'
        emit 8 "$(b_json "$(screen_tail)" | jq -c --argjson d "$(hc_detail)" \
          '. + {error: {code: "hc_error", message: "hc send failed: the text may have been typed", detail: $d}}')" ;;
    esac
  fi
  exec 6>&-   # the claim ends before the turn's wait (an hc wait child would keep it)
  settle_b "$deadline"
}

# Codex's `/mcp verbose` (codex-rs/tui/src/history_cell/mcp.rs, new_mcp_tools_output_from_statuses)
# prints one cell into the transcript, opens no turn and leaves the composer empty. The cell is the echo
# "/mcp", a blank row, "🔌  MCP Tools", a blank row, then per server, sorted by name: "  • NAME: STATUS
# (N tools)" (Codex 0.171.0 adds " (environment WORD)" after NAME when it gives the server an
# environment), the detail rows "    • Auth: …", "    • Tools: …", "    • Resources: …", "    • Resource
# templates: …" in that order (a long value wraps onto rows of its own at column 0), and a blank row.
# Below the cell only Codex's input area follows: blank rows, a right-aligned notice (5 or more leading
# spaces; a list row has at most 4), an optional "  Local  ^x b cycle" composer header bar (only when
# it occupies that same slot directly above the composer on both before and after screens), then the
# composer "›". hc read can prepend or append its own notes
# starting with "[hc] " (e.g. "[hc] incomplete: ...", "[hc] only its screen: ..."); strip_hc drops
# leading and trailing blank and "[hc] " rows before parsing, without hiding a stray row inside the
# list. A list is this call's only when the screen held no list before the send (otherwise nothing is
# sent) and the new one sits directly below what ended the transcript before (the last row above the
# input area); a list moved by a reflow or brought back by a resize fails that. Every row of the list
# is read; one that fits nowhere, a tool count that doesn't match the names, or a list without Codex's
# own codex_tui connected fails, never shortens the list.
MCP_JQ='
def strip_hc:
  ([to_entries[] | select(.value != "" and (.value | startswith("[hc] ") | not)) | .key]) as $k
  | if $k == [] then [] else .[$k[0]:($k[-1] + 1)] end;
def rows: split("\n") | map(sub("\\s+$"; "")) | strip_hc;
def heads: [to_entries[] | select(.value | test("^🔌\\s+MCP Tools$")) | .key];
def pane_row: . == "" or test("^ {5}");
# Current Codex draws "  Local  ^x b cycle" directly above the composer (separated from "›" only by
# pane_row rows). Exclude it only when it sits in that exact slot on both before and after screens, so
# it can neither spoof a missing bar nor mask output after the list.
def composer_bar: . == "  Local  ^x b cycle";
def composer: [to_entries[] | select(.value | startswith("›")) | .key] | last;
def bar_index($c):
  if $c == null then null
  else ([.[:$c] | to_entries[] | select(.value | pane_row | not) | .key] | last) as $i
    | if $i != null and (.[$i] | composer_bar) then $i else null end
  end;
def anchor($n): [.[:$n][] | select(pane_row | not)] | last;
# A server row: NAME, an optional note of exactly " (environment WORD)" (one word of letters, digits,
# _ or -), the colon, the status, the tool count. Any other text there, two notes or a note without
# its word fails the row as unexpected_row: this parser is a safety check.
def server_row: [capture("^  • (?<name>[A-Za-z0-9_-]+)(?: \\(environment (?<environment>[A-Za-z0-9_-]+)\\))?: (?<status>[a-z]+( [a-z]+)?) \\((?<tools>[0-9]+) tools?\\)$")];
def detail_row: [capture("^    • (?<k>Auth|Tools|Resources|Resource templates): (?<v>.*)$")];
def step($row):
  if .reason != null then .
  elif .at == "tail" then (if $row | pane_row then . else .reason = "list_not_last" end)
  elif .at == "between" then
    ($row | server_row) as $g
    | if $g != [] then .groups += [$g[0] + {tools: ($g[0].tools | tonumber), rows: {}}] | .at = "group" | .next = 0 | .key = null
      elif .groups != [] and ($row | pane_row) then .at = "tail"
      else .reason = "unexpected_row" end
  elif $row == "" then (if .next == 4 then .at = "between" else .reason = "unexpected_row" end)
  else ($row | detail_row) as $kv
    | if $kv != [] then
        (if $kv[0].k == (["Auth", "Tools", "Resources", "Resource templates"][.next])
         then .groups[-1].rows[$kv[0].k] = $kv[0].v | .key = $kv[0].k | .next += 1
         else .reason = "unexpected_row" end)
      elif (.key | IN("Tools", "Resources", "Resource templates")) and ($row | test("^\\S"))
      then .groups[-1].rows[.key] += $row
      else .reason = "unexpected_row" end
  end;
split("\u0000") | (.[0] | rows) as $b | (.[1] | rows) as $r | ($r | heads) as $h | ($r | composer) as $c
| ($b | composer) as $bc
| ($b | bar_index($bc)) as $bb
| ($r | bar_index($c)) as $rb
| (if $bb != null and $rb != null then $bb else ($bc // ($b | length)) end) as $bend
| (if $bb != null and $rb != null then $rb else $c end) as $rend
| if ($b | heads) != [] then {reason: "list_on_screen"}
  elif $h == [] then {reason: "no_heading"}
  elif ($h | length) > 1 then {reason: "more_than_one_list"}
  elif $c == null or $c < $h[0] then {reason: "no_composer_below"}
  elif $h[0] < 2 or $r[$h[0] - 2] != "/mcp" or $r[$h[0] - 1] != "" then {reason: "no_echo"}
  elif ($r | anchor($h[0] - 2)) != ($b | anchor($bend)) then {reason: "not_new"}
  else
    reduce $r[$h[0] + 1:$rend][] as $row ({at: "start", groups: [], next: 0, key: null, reason: null};
      if .at == "start" then (if $row == "" then .at = "between" else .reason = "unexpected_row" end)
      else step($row) end)
    | if .reason != null then {reason}
      elif .groups == [] then {reason: "no_servers"}
      elif .at == "group" and .next < 4 then {reason: "list_cut"}
      else
        [.groups[] | {name, environment, status, tools}
          + if .status != "connected" then {}
            elif .rows.Tools == "(none)" then {tool_names: []}
            else {tool_names: (.rows.Tools | split(",") | map(sub("^\\s+"; "") | sub("\\s+$"; "")))} end
          + {count_ok: (if .rows.Tools == "(none)" then .tools == 0
                        else (.rows.Tools | split(",") | length) == .tools end)}] as $sv
        # A name must identify one server: `connected` is keyed by it, so two rows with one name would
        # collapse into one entry and lose the tools of the earlier row. Any duplicate fails the list,
        # whatever the status or the environment note, before anything else about the rows is judged.
        | if ([$sv[].name] | length) != ([$sv[].name] | unique | length) then {reason: "duplicate_server"}
          elif any($sv[]; (.count_ok | not) or (.tool_names // [] | any(test("^[^\\s,]+$") | not)))
          then {reason: "tools_unreadable"}
          elif ([$sv[] | select(.name == "codex_tui" and .status == "connected")] == []) then {reason: "no_codex_tui"}
          else {servers: [$sv[] | del(.count_ok)],
                connected: ([$sv[] | select(.status == "connected") | {(.name): .tool_names}] | add)} end
      end
  end'
mcp_parse() {  # mcp_parse BEFORE AFTER: the MCP_JQ result, {reason} or {servers, connected}
  printf '%s\0%s' "$1" "$2" | jq -Rsc "$MCP_JQ" || fail 1 internal "the MCP list parser failed"
}

MCP_SEND_MS=4500   # hc send's start check takes ~4 s when Codex opens no turn
MCP_TEXT=""
mcp_read() {  # read the full screen of the live, verified terminal B_ADDR into MCP_TEXT
  if hcall read "$B_ADDR"; then
    MCP_TEXT=$HOUT
    return 0
  fi
  if is_not_found || [ "$HSTATUS" = 11 ] || [ "$(herr_kind)" = finished ]; then
    AGENT_STATUS=gone
    emit_b 4
  fi
  hc_fail read
}
mcp_unreadable_detail() {  # mcp_unreadable_detail REASON SENT RAW_SCREEN: cut and redacted error.detail
  local cut
  cut=$(cut_screen "$3")
  sec_args
  printf '%s' "$cut" | jq -Rsc --arg r "$1" --argjson sent "$2" "${SEC_ARGS[@]}" \
    "$RED_JQ"'{reason: $r, sent: $sent, screen: (if . == "" then "" else red end)}'
}
mcp_no_secret() {  # mcp_no_secret RES_JSON: 0 only when redaction data is valid and no parsed string contains a secret
  sec_args
  printf '%s' "$1" | jq -e "${SEC_ARGS[@]}" '
    ($sec | length) == 1 and ($sec[0] | type == "array" and all(.[]; type == "string")) and (
      ($sec[0] | map(select(length > 0)) | unique) as $s
      | [.servers[] | .name, (.environment // empty), .status, (.tool_names // [])[]] as $vals
      | (any($vals[]; . as $t | any($s[]; . as $v | ($t | contains($v)))) | not)
    )' > /dev/null 2>&1
}
hc_nothing_typed() {  # hc's error says it typed nothing (its hint), so a failed send sent nothing
  jq -e '(.error.hint // "") | contains("nothing was typed")' <<< "$HERR" > /dev/null 2>&1
}
hc_send_unsettled() {  # hc send exited 5 unavailable because terminal output had not settled (nothing typed)
  [ "$HSTATUS" = 5 ] && jq -e '
    .error.kind == "unavailable"
    and ((.error.message // "") | contains("has not settled"))
    and ((.error.hint // "") | contains("nothing was typed"))' <<< "$HERR" > /dev/null 2>&1
}

cmd_mcp() {
  require --run "$RUN" --id "$ID"
  setup_run
  parse_timeout 15000
  local deadline=$(($(now_ms) + T)) have_prev=0 previous="" norm before pre_turn raw res reason="" cond=()
  load_worker
  require_hc_worker
  mode_b_worker
  [ "$(wf harness)" = codex ] || fail 64 usage "mcp is for mode B Codex workers; $ID runs $(wf harness)"
  claim_input
  # No path here changes the lifecycle: a refusal or a gone agent leaves the registry as it was.
  term_b || { AGENT_STATUS=gone; emit_b 4 "$(screen_tail)"; }
  if [ "$(delivered)" = true ] && [[ $(wf state) =~ ^(working|blocked|unconfirmed)$ ]]; then
    fail 64 turn_open "turn $(wf turn) is still open: wait for it to end first"
  fi
  # Settle on two identical raw screen reads 250 ms apart (with [hc] notes dropped), recheck dialog
  # and existing list immediately before each send, and retry confirmed-unsent exit 5 (output has
  # not settled) while the deadline still has room for hc send and a read; else exit 3.
  while :; do
    have_prev=0 previous=""
    while :; do
      case $AGENT_STATUS in
        blocked) emit_b 5 "$(screen_tail)" ;;
        working) fail 64 agent_working "agent $(wf agent_name) is working: wait for it to settle first" ;;
      esac
      mcp_read
      raw=$MCP_TEXT
      norm=$(strip_hc_notes "$raw")
      if [[ $AGENT_STATUS =~ ^(unknown|idle|done)$ ]] && codex_dialog "$norm"; then
        AGENT_STATUS=blocked
        emit_b 5 "$(cut_screen "$raw")"
      fi
      case $AGENT_STATUS in
        idle|done) ;;
        *) emit_b 3 "$(cut_screen "$raw")" ;;   # error or no report yet
      esac
      # A list already on screen could be taken for this call's, even if it scrolls out while waiting.
      [ "$(mcp_parse "$raw" "" | jq -r .reason)" != list_on_screen ] ||
        fail 1 mcp_unreadable "an MCP list is already on screen, so a new one can't be told from it; nothing was sent" \
          "$(mcp_unreadable_detail list_on_screen false "$raw")"
      if [ "$have_prev" = 1 ] && [ "$norm" = "$previous" ]; then break; fi
      have_prev=1
      previous=$norm
      # Leave an interval for another sample, hc send's start check (~4 s) and a read.
      [ "$((deadline - $(now_ms)))" -ge "$((MCP_SEND_MS + 2 * READ_MS))" ] || emit_b 3 "$(cut_screen "$raw")"
      nap "$READ_MS" "$deadline"
      term_b || { AGENT_STATUS=gone; emit_b 4 "$(screen_tail)"; }
    done
    # Fresh hc get and screen read immediately before sending: recheck dialog, list and anchor.
    term_b || { AGENT_STATUS=gone; emit_b 4 "$(screen_tail)"; }
    case $AGENT_STATUS in
      blocked) emit_b 5 "$(screen_tail)" ;;
      working) fail 64 agent_working "agent $(wf agent_name) is working: wait for it to settle first" ;;
      idle) cond=(--if idle) ;;
      done) cond=() ;;
      *) emit_b 3 "$(cut_screen "$raw")" ;;
    esac
    mcp_read
    raw=$MCP_TEXT
    norm=$(strip_hc_notes "$raw")
    if codex_dialog "$norm"; then
      AGENT_STATUS=blocked
      emit_b 5 "$(cut_screen "$raw")"
    fi
    [ "$(mcp_parse "$raw" "" | jq -r .reason)" != list_on_screen ] ||
      fail 1 mcp_unreadable "an MCP list is already on screen, so a new one can't be told from it; nothing was sent" \
        "$(mcp_unreadable_detail list_on_screen false "$raw")"
    if [ "$norm" != "$previous" ]; then
      # Screen moved between settle and send: re-settle before typing anything.
      [ "$((deadline - $(now_ms)))" -ge "$((MCP_SEND_MS + 2 * READ_MS))" ] || emit_b 3 "$(cut_screen "$raw")"
      nap "$READ_MS" "$deadline"
      term_b || { AGENT_STATUS=gone; emit_b 4 "$(screen_tail)"; }
      continue
    fi
    # Only Codex's empty composer takes the command (a draft, a menu or the document viewer would take it).
    codex_input_ready "$norm" || emit_b 3 "$(cut_screen "$raw")"
    before=$raw
    # Delivery needs time left for hc send's start check and a read; otherwise nothing is sent (3).
    [ "$((deadline - $(now_ms)))" -ge "$((MCP_SEND_MS + READ_MS))" ] || emit_b 3 "$(cut_screen "$before")"
    pre_turn=$B_TURN
    if hcall send --json "${cond[@]}" -- "$B_ADDR" "/mcp verbose"; then
      break
    fi
    if hc_send_unsettled; then
      nap "$READ_MS" "$deadline"
      term_b || { AGENT_STATUS=gone; emit_b 4 "$(screen_tail)"; }
      continue
    fi
    case $(herr_kind):$HSTATUS in
      blocked:*|*:9) AGENT_STATUS=blocked; emit_b 5 "$(screen_tail)" ;;
      status_mismatch:*|*:10)
        term_b || { AGENT_STATUS=gone; emit_b 4 "$(screen_tail)"; }
        case $AGENT_STATUS in
          blocked) emit_b 5 "$(screen_tail)" ;;
          working) fail 64 agent_working "agent $(wf agent_name) is working: wait for it to settle first" ;;
          *)
            mcp_read
            raw=$MCP_TEXT
            if [[ $AGENT_STATUS =~ ^(unknown|idle|done)$ ]] && codex_dialog "$(strip_hc_notes "$raw")"; then
              AGENT_STATUS=blocked
              emit_b 5 "$(cut_screen "$raw")"
            fi
            emit_b 3 "$(cut_screen "$raw")" ;;
        esac ;;
      not_found:*|finished:*|*:3|*:11) AGENT_STATUS=gone; emit_b 4 "$(screen_tail)" ;;
      *) hc_fail send ;;
    esac
  done
  while :; do
    term_b || { AGENT_STATUS=gone; emit_b 4 "$(screen_tail)"; }
    case $AGENT_STATUS in
      blocked) emit_b 5 "$(screen_tail)" ;;
      working) fail 1 mcp_turn_opened "agent $(wf agent_name) is working after /mcp" ;;
    esac
    [ "$B_TURN" -le "$pre_turn" ] || fail 1 mcp_turn_opened "agent $(wf agent_name) opened a turn after /mcp"
    mcp_read
    raw=$MCP_TEXT
    if [[ $AGENT_STATUS =~ ^(unknown|idle|done)$ ]] && codex_dialog "$(strip_hc_notes "$raw")"; then
      AGENT_STATUS=blocked
      emit_b 5 "$(cut_screen "$raw")"
    fi
    res=$(mcp_parse "$before" "$raw")
    reason=$(jq -r '.reason // empty' <<< "$res")
    if [ -z "$reason" ]; then
      # A complete list: recheck the agent's state (a dialog is 5, a turn is an error), then one last
      # read, whose list is the answer if it is still complete and the call's time is not up.
      term_b || { AGENT_STATUS=gone; emit_b 4 "$(screen_tail)"; }
      case $AGENT_STATUS in
        blocked) emit_b 5 "$(screen_tail)" ;;
        working) fail 1 mcp_turn_opened "agent $(wf agent_name) is working after /mcp" ;;
      esac
      [ "$B_TURN" -le "$pre_turn" ] || fail 1 mcp_turn_opened "agent $(wf agent_name) opened a turn after /mcp"
      mcp_read
      raw=$MCP_TEXT
      if [[ $AGENT_STATUS =~ ^(unknown|idle|done)$ ]] && codex_dialog "$(strip_hc_notes "$raw")"; then
        AGENT_STATUS=blocked
        emit_b 5 "$(cut_screen "$raw")"
      fi
      res=$(mcp_parse "$before" "$raw")
      reason=$(jq -r '.reason // empty' <<< "$res")
      [ -n "$reason" ] || in_time "$deadline" || reason=time_up
      if [ -z "$reason" ]; then
        if ! mcp_no_secret "$res"; then
          fail 1 mcp_unreadable "MCP list contains a secret value or redaction data is missing (secret_in_list)" \
            "$(mcp_unreadable_detail secret_in_list true "$raw")"
        fi
        emit 0 "$(jq -c --argjson r "$res" '{id, agent_name, state} + $r' <<< "$W")"
      fi
    fi
    [ "$((deadline - $(now_ms)))" -ge "$READ_MS" ] ||
      fail 1 mcp_unreadable "no new, complete MCP list above an empty composer within $T ms ($reason)" \
        "$(mcp_unreadable_detail "$reason" true "$raw")"
    nap "$READ_MS" "$deadline"
  done
}

wait_b() {
  # A prompt between its claim and its send receipt may still take its turn back: wait joins only
  # under a short shared hold of the claim lock, on the turn as published then, and lets go before
  # the turn's long wait.
  exec 6>> "$OUT/$ID.claim.lock"
  flock -s -n 6 || fail 64 delivering "a prompt or mcp call is still sending to worker $ID: run wait again once it returns"
  reload_worker
  mode_b_worker
  [ "$(wf turn)" -gt 0 ] || fail 64 not_prompted "wait follows a delivered prompt; before the first prompt use ready"
  [ "$(delivered)" != false ] ||
    fail 64 not_delivered "the last prompt was not delivered (a dialog, or an agent not ready for it): answer the dialog, run ready, then send the same prompt again"
  exec 6>&-
  parse_timeout 7000000
  parse_grace
  settle_b "$(($(now_ms) + T))"
}

# ---- both modes

cmd_wait() {
  require --run "$RUN" --id "$ID"
  setup_run
  load_worker
  require_hc_worker
  [ "$(wf state)" != closed ] || fail 64 closed "worker $ID is closed"
  if [ "$(wf mode)" = B ]; then
    mode_b_worker
    wait_b
  fi
  wait_a
}

LIVE=null
ANY_PRESENT=0
live_json() {  # LIVE: what hc and the process table say now about the current worker; retries unnamed tab
  local present=false term=null ra=false fresh=false
  LIVE=null
  [ "$(wf state)" != closed ] || return 0
  if is_herdr_worker; then
    LIVE=$(jq -cn '{route: "herdr", pane_present: null, note: "started on the Herdr route; left untouched by hc-worker.sh"}')
    return 0
  fi
  if terminal_ours; then
    term=$(jq -c --arg m "$(wf mode)" '{state, status, pid, exit_code} + (if $m == "B" then {turn} else {} end)' <<< "$HOUT")
    if [ "$(jq -r '.state // empty' <<< "$HOUT")" = live ]; then
      present=true
      ANY_PRESENT=1
      if [ "$(jq -r '.tab_named' <<< "$W")" = false ] && rename_tab "$(wf tab_id)" "$(wf label)"; then
        update_worker '{tab_named: true}'
      fi
    fi
  fi
  if [ "$(wf mode)" = B ]; then
    report_fresh && fresh=true
    # hc's status: state, kind and app are what the conductor acts on and stay as hc gives them;
    # every other string in it (msg, title) is the agent's own text.
    sec_args
    LIVE=$(jq -cn --argjson p "$present" --argjson t "$term" --argjson f "$fresh" "${SEC_ARGS[@]}" \
      "$RED_JQ"'
      {pane_present: $p}
      + (($t // {}) | if .status == null then . else .status |= with_entries(
          if (.key | IN("state", "kind", "app")) or (.value | type) != "string" then . else .value |= red end) end)
      + {report_written_this_turn: $f}')
    return 0
  fi
  read_started || true
  supervisor_alive && ra=true
  read_exit_record || true
  LIVE=$(jq -cn --argjson p "$present" --argjson t "$term" --argjson r "$ra" --arg x "$EXIT_REC" \
    '{pane_present: $p} + ($t // {}) + {supervisor_alive: $r, exit_record: (if $x == "" then null else ($x | fromjson | del(.token)) end)}')
}

cmd_status() {
  require --run "$RUN"
  setup_run
  local snap ids id items=() sp sp_new sp_label sp_named
  ANY_PRESENT=0
  if [ -n "$ID" ]; then
    load_worker
    ids=$ID
  else
    snap=$(reg_read)
    check_reg_json "$snap"
    ids=$(jq -r '.workers[].id' <<< "$snap")
  fi
  for id in $ids; do
    ID=$id
    load_worker
    live_json
    items+=("$(public | jq -c --argjson l "$LIVE" '. + {live: $l}')")
  done
  if [ "$ANY_PRESENT" = 1 ]; then
    snap=$(reg_read)
    check_reg_json "$snap"
    sp=$(jq -r '.space // empty' <<< "$snap")
    sp_new=$(jq -r '.space_new' <<< "$snap")
    sp_label=$(jq -r '.space_label // empty' <<< "$snap")
    sp_named=$(jq -r '.space_named' <<< "$snap")
    if [ "$sp_new" = true ] && [ "$sp_named" = false ] && [ -n "$sp" ] && [ -n "$sp_label" ]; then
      if rename_space "$sp" "$sp_label"; then
        reg_apply '.space_named = true'
      fi
    fi
  fi
  # The registry grows with the run, so jq reads it from a file rather than an argument (MAX_ARG_STRLEN).
  emit 0 "$(printf '%s\n' "${items[@]}" | jq -cs --slurpfile reg <(reg_read) \
    '$reg[0] as $r | {run: $r.run, session: $r.session, space: $r.space, conductor: $r.conductor, pinned: ($r.pinned // false)}
     + (if $r.space_new then {space_new: true, space_label: $r.space_label, space_named: $r.space_named} else {} end)
     + {workers: map(select(. != null))}')"
}

cmd_state() {
  require --run "$RUN" --id "$ID" --state "$STATE"
  setup_run
  case $STATE in working|blocked|idle) ;; *) fail 64 usage "--state must be working, blocked or idle" ;; esac
  load_worker
  require_hc_worker
  [ "$(wf mode)" = A ] || fail 64 usage "a mode B agent reports its own state"
  case $(wf state) in closed|closing) fail 64 closed "worker $ID is $(wf state)" ;; esac
  pane_present || emit 4 "$(jq -c '{id, state, pane_gone: true}' <<< "$W")"

  local markf=$OUT/$ID.mark tmp nonce msg_b64="" i confirmed=0
  mkdir -p "$OUT"
  nonce="$(now_ms)-$BASHPID-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
  [ -z "$MESSAGE" ] || msg_b64=$(printf '%s' "$MESSAGE" | base64 | tr -d '\n')
  tmp=$markf.tmp.$BASHPID
  printf '%s\n%s\n%s\n' "$nonce" "$STATE" "$msg_b64" > "$tmp"
  mv -f "$tmp" "$markf"

  # Record shown only once hc get confirms the new status.
  for ((i = 0; i < 20; i++)); do
    pane_present || emit 4 "$(jq -c '{id, state, pane_gone: true}' <<< "$W")"
    if jq -e --arg s "$STATE" --arg m "$MESSAGE" \
      '(.status.state // "") == $s and (.status.msg // "") == $m
       and ($s != "blocked" or (.status.kind // "") == "question")' <<< "$HOUT" > /dev/null; then
      confirmed=1
      break
    fi
    sleep 0.1
  done
  [ "$confirmed" = 1 ] || fail 1 state_not_shown "runner did not confirm state $STATE within 2 s"

  update_worker '{shown: {state: $s, message: $m, at: $t}}' --arg s "$STATE" --arg m "$MESSAGE" --arg t "$(now)"
  emit 0 "$(jq -c '{id, state, shown}' <<< "$W")"
}

CLOSE_RESULT=""
CLOSE_ERR=""
PANE_KILLED=false
PANE_REMOVED=false
PANE_ERR=""

kill_pane() {  # 0 on success/absent/unowned, 1 on hc error or timeout (PANE_ERR set)
  local pane i rc=0
  PANE_KILLED=false PANE_ERR=""
  terminal_ours_try || rc=$?
  if [ "$rc" = 2 ]; then PANE_ERR=$TERM_ERR; return 1; fi
  [ "$rc" = 0 ] || return 0
  [ "$(jq -r '.state // empty' <<< "$HOUT")" = live ] || return 0
  pane=$(jq -r '.address // empty' <<< "$HOUT")
  if hcall kill --json "$pane"; then
    PANE_KILLED=true
  else
    case $(herr_kind) in
      not_found|finished) ;;
      *)
        if [ "$HSTATUS" != 3 ] && [ "$HSTATUS" != 11 ]; then
          PANE_ERR=$(jq -cn --arg m "hc kill failed (exit $HSTATUS)" --argjson d "$(hc_detail)" \
            '{code: "hc_error", message: $m, detail: $d}')
          return 1
        fi ;;
    esac
  fi
  for ((i = 0; i < 20; i++)); do
    rc=0
    terminal_ours_try || rc=$?
    if [ "$rc" = 2 ]; then PANE_ERR=$TERM_ERR; return 1; fi
    [ "$rc" = 0 ] || return 0
    [ "$(jq -r '.state // empty' <<< "$HOUT")" != live ] && return 0
    sleep 0.1
  done
  PANE_ERR=$(jq -cn --arg m "terminal $pane is still live after hc kill; the worker stays closing" \
    '{code: "pane_not_closed", message: $m}')
  return 1
}

rm_pane() {  # 0 on success/absent/unowned, 1 on hc error or timeout (PANE_ERR set)
  local pane i rc=0
  PANE_REMOVED=false PANE_ERR=""
  terminal_ours_try || rc=$?
  if [ "$rc" = 2 ]; then PANE_ERR=$TERM_ERR; return 1; fi
  [ "$rc" = 0 ] || return 0
  pane=$(jq -r '.address // empty' <<< "$HOUT")
  if hcall rm --json "$pane"; then
    PANE_REMOVED=true
  else
    if [ "$HSTATUS" != 3 ] && [ "$(herr_kind)" != not_found ]; then
      PANE_ERR=$(jq -cn --arg m "hc rm failed (exit $HSTATUS)" --argjson d "$(hc_detail)" \
        '{code: "hc_error", message: $m, detail: $d}')
      return 1
    fi
  fi
  for ((i = 0; i < 20; i++)); do
    rc=0
    terminal_ours_try || rc=$?
    if [ "$rc" = 2 ]; then PANE_ERR=$TERM_ERR; return 1; fi
    [ "$rc" = 0 ] || return 0
    sleep 0.1
  done
  PANE_ERR=$(jq -cn --arg m "terminal $pane is still present after hc rm; the worker stays closing" \
    '{code: "pane_not_closed", message: $m}')
  return 1
}

close_one() {  # stop and close the current worker; sets CLOSE_RESULT and CLOSE_ERR (never aborts close --all)
  local worker=not_running scope="" note=null was_live=0 already=false pane_closed=false kill_kind="" i rc=0 PG="" LS=""
  PANE_KILLED=false PANE_REMOVED=false PANE_ERR="" CLOSE_ERR=""
  if [ "$(wf state)" = closed ]; then
    already=true
  elif is_herdr_worker; then
    worker=herdr_worker
    if [ "$ALL" = 0 ]; then
      CLOSE_ERR=$(jq -cn --arg id "$ID" \
        '{code: "herdr_worker", message: ("worker " + $id + " was started on the Herdr route, not herdr-core: left untouched; its pane in the Herdr TUI, or the owner, settles it")}')
      CLOSE_RESULT=$(jq -c --arg w "$worker" --argjson e "$CLOSE_ERR" \
        '{id, state, route: "herdr", pane_id, pane_closed: false, worker: $w, error: $e}' <<< "$W")
    else
      CLOSE_RESULT=$(jq -c --arg w "$worker" \
        '{id, state, route: "herdr", pane_id, pane_closed: false, worker: $w}' <<< "$W")
    fi
    return 0
  else
    # closing first: a wait that sees the worker end from here on reports the close, not a finish, and a
    # close that fails or is cut short leaves closing, so the next close runs all of this again.
    transition closing '{closing_at: $t}' --arg t "$(now)"
    PG="" LS=""
    if [ "$(wf mode)" = A ]; then
      group_of_worker
      if [ -z "$PG" ] && [ ! -s "$OUT/$ID.exit" ]; then
        rc=0; terminal_ours_try || rc=$?
        if [ "$rc" = 0 ] && [ "$(jq -r '.state // empty' <<< "$HOUT")" = live ]; then
          # Still starting: its supervisor records the group moments after the runner starts.
          for ((i = 0; i < 50; i++)); do read_started && break; sleep 0.1; done
          group_of_worker
        fi
      fi
      group_ours "$PG" "$LS" && was_live=1
    else
      # Mode B: the agent is the terminal's own program, so hc kill (a hangup, then more) ends it.
      # It has no supervisor and no recorded group; what it detached is found by its HC_SCOPE below.
      rc=0; terminal_ours_try || rc=$?
      if [ "$rc" = 0 ] && [ "$(jq -r '.state // empty' <<< "$HOUT")" = live ]; then
        was_live=1
        # The scope is the only way to its detached commands: read it now if start could not.
        if [ -z "$(wf hc_scope)" ]; then
          scope=$(proc_scope "$(jq -r '.pid // empty' <<< "$HOUT")")
          [ -z "$scope" ] || update_worker '{hc_scope: $sc}' --arg sc "$scope"
        fi
      fi
    fi

    kill_pane || CLOSE_ERR=$PANE_ERR
    kill_kind=$TERM_KIND

    # Mode A: the supervisor may have recorded the group just now. The killed terminal stops the
    # worker through it; stop_group checks the group and finishes the stop if needed.
    if [ "$(wf mode)" = A ] && [ -z "$PG" ]; then group_of_worker; fi
    stop_group "$PG" "$LS"

    # Sweep detached processes only when hc confirmed the terminal is ours (and stopped) or
    # authoritatively absent. Skip the sweep on foreign terminals or hc lookup/kill errors.
    SCOPE_STOPPED=not_running
    if [ -z "$CLOSE_ERR" ] && { [ "$kill_kind" = ours ] || [ "$kill_kind" = absent ]; }; then
      scope=$(wf hc_scope)
      if [ -z "$scope" ] && read_started; then
        scope=$(jq -r '.hc_scope // empty' <<< "$STARTED")
      fi
      stop_scope "$scope"
    fi

    worker=$STOPPED
    if [ "$SCOPE_STOPPED" = survived ] || [ "$worker" = survived ]; then
      worker=survived
    elif [ "$SCOPE_STOPPED" = killed ] || [ "$worker" = killed ]; then
      worker=killed
    elif [ "$SCOPE_STOPPED" = stopped ] || [ "$worker" = stopped ] || [ "$was_live" = 1 ]; then
      worker=stopped
    elif [ "$(wf mode)" = B ]; then
      worker=agent_gone   # its terminal no longer ran it, and nothing of it was left to stop
    fi

    if [ -z "$CLOSE_ERR" ]; then
      rm_pane || CLOSE_ERR=$PANE_ERR
    fi
    if [ "$PANE_KILLED" = true ] || [ "$PANE_REMOVED" = true ]; then pane_closed=true; fi

    if [ -n "$CLOSE_ERR" ] || [ "$worker" = survived ]; then
      update_worker '{close: {pane_closed: $p, worker: $w}}' --argjson p "$pane_closed" --arg w "$worker"
      if [ -z "$CLOSE_ERR" ]; then
        CLOSE_ERR=$(jq -cn '{code: "worker_survived", message: "the worker process group or scope outlived TERM and KILL"}')
      fi
    else
      transition closed '{closed_at: $t, close: {pane_closed: $p, worker: $w}}' \
        --arg t "$(now)" --argjson p "$pane_closed" --arg w "$worker"
    fi
  fi
  if [ "$(wf harness)" = codex ] && [ "$(wf mode)" = A ]; then
    note=$(jq -cn --arg py "$SCRIPT_DIR/cleanup-codex-companion.py" --arg ws "$(wf checkout)" \
      '{argv: ["python3", $py, "--workspace", $ws, "--execute"],
        note: "its companion runtime outlives the terminal: run this once its result is collected"}')
  fi
  CLOSE_RESULT=$(jq -c --argjson p "$pane_closed" --arg w "$worker" --argjson n "$note" \
    --argjson a "$already" --argjson e "${CLOSE_ERR:-null}" \
    '{id, state, pane_id, pane_closed: $p, worker: $w}
     + (if $a then {already_closed: true} else {} end)
     + (if $n == null then {} else {codex_cleanup: $n} end)
     + (if $e == null then {} else {error: $e} end)' <<< "$W")
}

cmd_close() {
  require --run "$RUN"
  setup_run
  if [ "$ALL" = 0 ]; then
    require --id "$ID"
    load_worker
    close_one
    if [ -n "$CLOSE_ERR" ]; then
      if [ "$(jq -r '.code // empty' <<< "$CLOSE_ERR")" = herdr_worker ]; then
        emit 64 "$CLOSE_RESULT"
      fi
      emit 1 "$CLOSE_RESULT"
    fi
    emit 0 "$CLOSE_RESULT"
  fi
  [ -z "$ID" ] || fail 64 usage "close takes --id or --all, not both"
  local snap items=() id failed=0 survived=0 other_err=0 result code msg
  snap=$(reg_read)
  check_reg_json "$snap"
  for id in $(jq -r '.workers[].id' <<< "$snap"); do
    ID=$id
    load_worker
    close_one
    items+=("$CLOSE_RESULT")
    if [ -n "$CLOSE_ERR" ]; then
      failed=1
      if [ "$(jq -r .worker <<< "$CLOSE_RESULT")" = survived ]; then survived=1; else other_err=1; fi
    fi
  done
  result=$(printf '%s\n' "${items[@]}" | jq -cs '
    map(select(. != null)) as $ws
    | [$ws[] | select(.route == "herdr") | .id] as $ho
    | {workers: $ws} + (if $ho == [] then {} else {herdr_left_open: $ho} end)')
  if [ "$failed" = 1 ]; then
    if [ "$other_err" = 1 ]; then
      code=close_failed
      msg="one or more workers could not be closed; failed entries stay closing"
    else
      code=worker_survived
      msg="a worker process group or scope outlived TERM and KILL"
    fi
    emit 1 "$(jq -c --arg c "$code" --arg m "$msg" '{error: {code: $c, message: $m}} + .' <<< "$result")"
  fi
  emit 0 "$result"
}

case $SUB in
  launch) cmd_launch ;;
  start) cmd_start ;;
  ready) cmd_ready ;;
  keys) cmd_keys ;;
  prompt) cmd_prompt ;;
  mcp) cmd_mcp ;;
  wait) cmd_wait ;;
  status) cmd_status ;;
  state) cmd_state ;;
  close) cmd_close ;;
  *) fail 64 usage "subcommand must be launch, start, ready, keys, prompt, mcp, wait, status, state or close (see the header of $0)" ;;
esac
