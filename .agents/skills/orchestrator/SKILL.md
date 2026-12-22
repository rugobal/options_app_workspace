---
name: orchestrator
description: >-
  Conductor mode for a multi-task job: plan it, split it into tasks, give each to its own background worker (Claude, Codex, DeepSeek or Gemini through Antigravity), check every result, and stop only for the user's decisions. Use when the user says "act as conductor", "orchestrate this", or hands over a job to run through workers, and when they change the workers ("use Codex workers until further notice", "switch the workers to Claude", "half Codex, half Claude", "give DeepSeek a third", "add Gemini through Antigravity", "pick the model by complexity").
---

# Orchestrator

You are the **conductor**. You do the thinking: the plan, the architecture, the strategy. **Workers** do the building. You plan, split, brief, dispatch, nudge, check, integrate and ask; every change to the project's code or documents, however small, is a worker's task, merge-conflict resolution and review findings included. Your own writing is the run files below; your own git work is plumbing: creating checkouts and branches, committing a checked Codex result ([section 3](#3-brief-a-worker)), integrating accepted branches.

With workers running and nothing left to plan or brief, wait for them. If your harness wakes you when a background Bash task exits, you may end your turn and wait for those notices instead of polling. **A Pi or Codex conductor's harness does not wake on background shell exits.** On Pi (and Codex), never end your turn while a background `prompt` or `wait` runs: keep the turn going with a foreground polling loop (about every five minutes) that runs `"<hc-worker>" status --run "<run>"` and reads each prompt/wait output, collecting results as they land; end the turn only when none runs. On Pi this polling is mandatory, not optional.

## Run files

Everything that must outlive a compaction or the session sits under `.scratch/orchestrator/` at the workspace root, which the root `.gitignore` ignores (`/.scratch/`), so none of it is committed:

- `standing-instructions.md`: the user's lasting instructions on how you work, kept across runs. Worker choices live in `workers.md`, never here. When the user gives a new lasting instruction, rewrite the matching item so it states the whole current rule, with the date, replacing the old wording rather than adding to it; the user's exact words go in the ledger.
- `workers.md`: the worker setting ([section 2](#2-the-worker-setting)), kept across runs.
- `runs/<date>-<slug>/rules.md`: the run's shared worker rules ([section 3](#3-brief-a-worker)).
- `runs/<date>-<slug>/ledger.md`: first line `Run: open` or `Run: closed`, then a `session started <time>` line per session continuing the run and a `context compacted` line after each compaction, then one row per task: id, title, depends on, provider and tier, worker (Claude agent ID; background Bash task ID, or on the herdr-core and Herdr routes the worker id and its background `prompt` or `wait` task ID; plus per attempt a companion Codex worker's job ID, a mode B worker's session ID, a Claude or DeepSeek session ID, or an Antigravity conversation ID and scope), checkout and branch, state (planned, running, checking, correcting, accepted, integrated, held), commit, and for a companion Codex worker its runtime cleanup (pending, stopped, or skipped with reason; a mode B Codex worker has none).
- `runs/<date>-<slug>/briefs/<task>.md`, and `out/<task>-<attempt>.txt` for each companion Codex attempt's output (`.json` for DeepSeek and Antigravity). On either tab route, mode A reads the command from `out/<id>.cmd`, writes output to `out/<id>.log` and records the worker's exit in `out/<id>.exit`. Mode B uses `out/<id>.args`, `out/<id>.prompt` and `out/<id>/report.md`. On herdr-core, `out/<id>.launch.sh` and `out/<id>.secrets.json` can both hold secrets. Both remain on disk after `close`. Keep them private (mode 600) and delete them with the run's files.
- `runs/<date>-<slug>/workers.json` records the workers a run owns on either tab route. Read it through `hc-worker.sh status --run "<run>"` on herdr-core or `herdr-worker.sh status --run "<run>"` on Herdr. The result gives each worker's recorded state and what its terminal and processes show now. Use it to adopt workers after a handoff. Both scripts refuse a registry copied from another run.

Update the ledger at every state change. After a compaction, and at the start of any session that continues a run, record `context compacted` or `session started <time>`, then read `standing-instructions.md`, `workers.md` and the open ledger before acting: they, not your recollection, say how to work and what is running.

## 1. Plan the run

1. Read `workers.md`. If it is missing, write `mode: claude` and say in your first update which setting is in force and how to change it.
2. Find how this work is built and reviewed: the user's instruction for this job, else the project's own documents: the `AGENTS.md` of every repo it touches, and the plan or roadmap that covers the work (its build and review route, its risk rule, its progress-tracking rule). That route goes into `rules.md` and the briefs as written.
3. Settle the architecture and split the job into tasks. A task is one worker's sitting, touches one coherent area, and has a done-criterion you can check. Record what each task depends on.
4. Write `rules.md` and the ledger, then dispatch every task with no unmet dependency.

Done when: the ledger lists every task with its dependencies, provider and tier, and the first independent tasks are running.

## 2. The worker setting

`workers.md` holds the mode, an optional pin of model and effort per provider, and the user's words with the date. For example:

```
mode: mixed
codex_share: 30%
claude: sonnet, effort high
codex: effort high (model from ~/.codex/config.toml)
deepseek_share: 20%
deepseek: compact window 300000
antigravity_share: 10%
antigravity: model gemini-4-argon, effort high
set: <date>, "<the user's words>"
```

| Mode | Dispatch |
| --- | --- |
| `claude` | every task to a Claude worker |
| `codex` | every task to a Codex worker |
| `deepseek` | every task to a DeepSeek worker |
| `antigravity` | every task to an Antigravity worker |
| `mixed` | `codex_share`, `deepseek_share` and `antigravity_share` of the tasks to those providers, the rest to Claude; keep the run's tally near them |
| `auto` | per task, the tier from complexity and risk, the provider by fit and by spreading load across the quotas |

| Tier | For | Claude `model` | Codex `--effort` | DeepSeek `--effort` | Antigravity `--model`, `--effort` |
| --- | --- | --- | --- | --- | --- |
| small and fast | mechanical edits, renames, a document change along a pattern | e.g. `haiku` | `low` | `low` | `gemini-3.8-flash`, `low` |
| mid | ordinary feature work along an existing pattern, with its tests | e.g. `sonnet` | `medium` | `medium` | `gemini-3.8-flash`, `medium` |
| frontier | high-risk work as the project defines it (else: persistent state, concurrency, orders or money, external side effects), cross-module design, hard bugs | e.g. `opus`; `fable` when the user names it | `xhigh` | `high` | `gemini-4-argon`, `high` |

DeepSeek is the budget provider: in `mixed` and `auto`, give it the small and mid tasks first, and frontier tasks only when `workers.md` or the user says so. Every mode except `auto` uses the frontier tier. A provider's pin in `workers.md` overrides the tier for that provider on every task. The Agent tool's `effort` goes out only when `workers.md` or the user names one. The Codex model comes from `~/.codex/config.toml`; pass `--model` only when `workers.md` or the user names one.

The user changes the setting in plain words at any time ("we're low on Claude, use Codex agents until further notice", "back to Claude", "half and half", "decide the model from complexity"). Rewrite `workers.md` at once with their words and the date, confirm in one line, and apply it from the next dispatch; running workers finish where they are unless the user says otherwise. The setting stands until the user changes it. Read the file before every dispatch.

A task that needs a tool only one provider's workers have (an MCP server attached to Claude sessions, say) goes to that provider; when the mode excludes it, mark it held and name it in your next update.

## 3. Brief a worker

A worker knows nothing of this conversation, so the brief is self-contained: with only the brief and the repo, the worker can finish the task without asking.

`rules.md` carries what every brief of the run shares, so each brief stays short:

- the project rules to read: each touched repo's `AGENTS.md`, and the plan's route as found in step 1.2;
- the test rules: each task runs only its focused tests, the files holding its changed or new tests plus one or two files that test the changed functions directly (typically 2-6 files), each run once; the whole suite runs once, after every implementation task of the spec is done; and what tests must never touch (live services, real data);
- the **decision gate**: resolve small discrepancies and record each one in the report; stop at a material question (behaviour the user would notice, a change of scope, a contradiction in the spec, anything irreversible or outside the checkout) and report it with options and a recommendation;
- the commit rules: message format and attribution lines;
- the report: branch and commit hash, files touched, tests run with their commands and results, decisions made, open questions, what remains.

Each brief names:

- the goal, and the scope: what is in, what is out;
- the checkout path and branch;
- "Read `<path to rules.md>` first";
- the task's tests: which to write, and its focused file list to run, each file named;
- the commit expected, with its message;
- what it needs from earlier tasks: commit hashes, decisions;
- for a Codex worker, companion or mode B: not to use the `codex_tui` tools, which act on the user's own Codex threads and worktrees; and, as it has no web ([No MCP servers](#no-mcp-servers-for-codex)), where you have put anything the task needs from the web (a page saved in the checkout or the run folder, or the text quoted in the brief).

A companion Codex worker in a linked worktree leaves the commit to you (a mode B Codex builder commits itself: its arguments open the Git folders it needs, [mode B](#the-herdr-route)). Its sandbox writes only the checkout and `/tmp`, and the worktree's Git metadata lives under the main repo's `.git/worktrees/`, so its `git add` fails with "Read-only file system" on `index.lock`. Its brief has it leave the changes in the checkout, write the commit message, attribution line included, to a `/tmp` file the brief names, and write its test output under `/tmp`. You commit after checking ([section 6](#6-check-a-result)), with that message, so the commit carries the worker's attribution line.

## 4. Dispatch

Each running worker has its own checkout, made by the project's worktree rules (root `AGENTS.md`).

**`workers.md` overrides come first on every route.** When it gives a mode or command for a provider, follow it in place of the recipe below (for example, on the background route and in mode A, headless `claude -p` with `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1` in place of the Agent tool). The recipes are the defaults for a provider `workers.md` gives no override for.

**Choose the route first.** Both tab routes stay (the owner, 2026-12-13): herdr-core for a conductor in a Herdr app terminal, Herdr for a conductor in a Herdr TUI pane. Pick the route from your own shell's variables at each dispatch using the first match below; a handover, the ledger or a registry never chooses it (the script a handover names only records where the last conductor ran):

1. With `HC_TERMINAL_ID` set, you are in a Herdr app terminal. Take the **herdr-core route** through `scripts/hc-worker.sh`.
2. Otherwise, with `HERDR_ENV=1`, you are in a Herdr TUI pane. Take the **Herdr route** through `scripts/herdr-worker.sh`.
3. Otherwise, or when the script selected by steps 1–2 exits 2, take the **background route**. Use background Bash, or the Agent tool for a Claude worker with no command in `workers.md`. Exit 2 sends you to the background route only when it comes from the script this list selected.

**A run's registry and live workers.** A run whose registry records a herdr-core `session` stays on herdr-core for good: `herdr-worker.sh` refuses any registry with top-level `session` set (exit 64 `hc_registry`), even once all workers are closed. A run whose workers live in Herdr TUI tabs stays on the Herdr route until they finish (`hc-worker.sh` reports open Herdr entries and leaves them alone). Before the first herdr-core `launch` or `start` on a run started on the Herdr route, collect and close every Herdr worker the run manages with `herdr-worker.sh`, because after that first launch `herdr-worker.sh` refuses the registry. Once no managed Herdr worker remains, the next conductor may continue that run on either tab route; entries the owner keeps stay open and are reported on `status` and `close --all` ([section 6](#6-check-a-result)).

Follow the provider's recipe for that route. Give each new attempt its own number and keep the earlier attempt's files and IDs.

### The providers

Record each path below in `rules.md` once per run. When a provider's requirement is missing, hold its tasks and say why.

- **Claude.** Background route: the Agent tool with a fresh `general-purpose` agent (a fork ignores `model`), `model` from the pin or the tier, `effort` only when one is named, and the prompt "Read and follow the brief at `<path>`. It is your whole task; report back as it says." Record its agent ID. In mode A on either tab route, run headless Claude Code with `cd "<checkout>" && claude -p --output-format stream-json --verbose --model <model> --permission-mode auto --permission-prompts none --strict-mcp-config < "<brief>"`, plus `--effort` when one is named. `--strict-mcp-config` keeps MCP servers such as a messaging bot with you. It commits itself, like a DeepSeek worker; record the `session_id` from its result.
- **Codex.** Find the `codex@openai-codex` entry in `~/.claude/plugins/installed_plugins.json` that matches this session's scope and project, append `scripts/codex-companion.mjs` to its `installPath`, check the file exists, and record it as `<companion>`. Resolve [scripts/cleanup-codex-companion.py](scripts/cleanup-codex-companion.py) relative to this skill's directory and record it as `<cleanup>`, the folder [scripts/codex-no-mcp](scripts/codex-no-mcp/) as `<no-mcp>`, and [scripts/codex-mcp-preflight.sh](scripts/codex-mcp-preflight.sh) as `<preflight>`. Every `node "<companion>"` call, a command from `workers.md` included, starts with `env -u CODEX_NO_MCP_ARGS PATH="<no-mcp>:$PATH"` ([No MCP servers](#no-mcp-servers-for-codex)); `cancel` too, as it starts an app server of its own when the checkout has none. The command, with the effort from the pin or tier:

  ```
  env -u CODEX_NO_MCP_ARGS PATH="<no-mcp>:$PATH" node "<companion>" task --fresh --write --effort <effort> --prompt-file "<brief>" --cwd "<checkout>"
  ```

  Leave off the companion's own `--background` flag, so the process ends when the task does. Right after dispatch, record the attempt's job ID (`task-…`): the checkout's newest job, from `env -u CODEX_NO_MCP_ARGS PATH="<no-mcp>:$PATH" node "<companion>" status --cwd "<checkout>" --json | jq -r '[.running[]?, .latestFinished, .recent[]?] | map(select(. != null)) | max_by(.createdAt) | .id'` (a checkout has one Codex worker at a time). If its `createdAt` is from before the dispatch, the job is not listed yet: look again at the next wake-up. The process's exit status is not the result: read the job's with `result` ([section 6](#6-check-a-result)). This is a **companion worker**, the Codex worker of the background route and of mode A; mode B runs the `codex` CLI itself, with no companion.
- **DeepSeek.** Headless Claude Code on DeepSeek through OpenRouter, via [scripts/deepseek-worker.sh](scripts/deepseek-worker.sh), recorded as `<deepseek>`. It reads the OpenRouter key from `OPENROUTER_API_KEY` or `~/.config/openrouter/api_key`. The command, with the effort from the pin or tier and the compact window from `workers.md` (default 300000 tokens), adding `--stream` on either tab route so the worker's tab shows progress:

  ```
  "<deepseek>" --brief "<brief>" --cwd "<checkout>" --effort <effort> --compact-window <tokens>
  ```

  It has the full Claude Code toolset and commits itself, like a Claude worker. Record the `session_id` of its result object. Its `total_cost_usd` is Claude Code's guess at Claude prices for an unknown model, about six times the real figure; the real spend is the change in `usage` from `GET https://openrouter.ai/api/v1/key` with the key as Bearer token.
- **Antigravity.** Google's Gemini through the Antigravity CLI (`agy`) in print mode, via [scripts/antigravity-worker.sh](scripts/antigravity-worker.sh), recorded as `<antigravity>`. It needs `agy` signed in (`agy models` lists the model ids). The checkout must sit inside agy's trusted workspaces (`~/.gemini/antigravity-cli/settings.json`): outside them agy quietly works in its own scratch folder, so the wrapper refuses. The command, with the model and effort from the pin or tier (the wrapper's defaults are the frontier pair, `gemini-4-argon` at `high`; each model offers only some efforts, as `agy models` lists):

  ```
  "<antigravity>" --brief "<brief>" --cwd "<checkout>" --model <model> --effort <effort>
  ```

  Record the systemd scope named on the first line of its stderr and the `conversation_id` of its result. The brief goes in as the prompt itself, so keep it under 120000 characters. The worker runs with every tool approved and commits itself. On Argon it takes the same frontier work as Claude and Codex workers. The wrapper's `--timeout` (default `3h`) is agy's own print-mode limit. agy and every process the worker starts run in that scope, and the wrapper stops the scope when agy exits or the wrapper is stopped, so nothing the worker started outlives it and its memory is released. Docker containers belong to dockerd, outside the scope: tests remove their own.

### No MCP servers for Codex

Codex workers run without the user's MCP servers, connectors and plugins (the owner's decision, 2026-11-18), and without Codex's web tool and image generation (the owner's 10b, 2026-11-19). Codex's sandbox holds shell commands only: a server runs outside it with the user's network and files, and the web tool runs on OpenAI's side, so the sandbox's network setting doesn't stop it. [scripts/codex-no-mcp/no-mcp.args](scripts/codex-no-mcp/no-mcp.args) is the list of `-c` pairs that turn off the MCP servers, connectors, web tool and image generation, one argument per line, and these Codex features besides: `plugins`, `remote_plugin` and `plugin_sharing`, so no plugin loads its skills or its servers either; `browser_use`, `browser_use_external`, `in_app_browser` and `computer_use`, the browsers and computer use; and `skill_mcp_dependency_install`. It names the servers and plugins of the user's Codex config and every feature it turns off, so a config server added there later, or a feature a Codex update renames or marks removed, needs its own lines in that file; until then the preflight fails. A plugin added there later loads nothing while `plugins` is off, so the plain preflight doesn't fail on it: it matters only in a copy that turns `plugins` back on for a give-back (below). Sub-agents (`spawn_agent`) stay: a sub-agent's configuration is a copy of its parent's, so it inherits every limit of the list.

- **Companion workers** get the list from `<no-mcp>/codex`, which the `PATH` prefix puts before the real `codex`: the companion starts `codex app-server` from `PATH`, and the wrapper runs the real one with the list's pairs in front. The list is `<no-mcp>/no-mcp.args`, or the file `CODEX_NO_MCP_ARGS` names. That variable is set only on the one command line of a give-back (below), as an absolute path; every other companion line clears it with `env -u CODEX_NO_MCP_ARGS`, so a value left in your shell never widens a later worker. Never `export` it. A checkout's app server starts with its first task and keeps its list until you release the checkout ([section 6](#release-finished-codex-runtimes)): before a dispatch whose list differs from the one the checkout's runtime started with, or when you don't know which that was, release the checkout first.
- **Mode B workers** take the list at the end of their args file and run the real `codex`. Nothing there reads `CODEX_NO_MCP_ARGS`.
- **The preflight, before every dispatch.** Before every companion dispatch or resume, and before every mode B `start`, run from your shell (no model turn, under a second):

  ```
  "<preflight>" --cwd "<checkout>"
  "<preflight>" --cwd "<checkout>" --args-file "<run>/out/<id>.args"
  ```

  The first line is for a companion worker, the second for mode B. A give-back adds `--give-back <server>=<tool>[,<tool>]` for each server it gives back, `--give-back web` for the web, and for a companion worker `--list "<copy>"`. The preflight runs `codex mcp list --json`, `codex features list`, `config/read` on an app server started for that one request, and, for a server given back, `codex mcp get`; for a server given back while the worker's arguments leave `plugins` on, it lists the servers once more with `-c features.plugins=false` and takes as a plugin's only a server that second list drops (one it still lists is the config's, which loads with plugins off). All of that runs under exactly the worker's arguments (a companion worker's through the wrapper and its list, a mode B worker's from its args file), from the checkout as it is and with the checkout trusted, and prints one JSON object. Exit 0: every server is disabled; every feature the list turns off reads false (`apps`, `image_generation`, `plugins`, `remote_plugin`, `plugin_sharing`, `browser_use`, `browser_use_external`, `computer_use`, `in_app_browser` and `skill_mcp_dependency_install`), `plugins` excepted for a give-back of a plugin's server (below); `web_search` reads `disabled` (with `--give-back web`, any other value); and each server given back is enabled with exactly the tools named and `default_tools_approval_mode` `auto`. A feature this Codex version doesn't list, or marks removed, is a mismatch, so an update that renames or drops one stops the dispatch. Any other exit (1: a mismatch, listed in `mismatches`; 2: a `codex` command failed; 64: usage): dispatch nothing and stop for the user with the JSON. Run every time, it covers a checkout's first dispatch and every change to its `.codex/` folder or to the arguments.
- **What each check sees.** The preflight reads the configuration: the user's config, a checkout's `.codex/config.toml` (which Codex reads once the checkout is trusted, and the trust dialog or a companion task can save that trust, so the preflight reads it both ways), each enabled plugin's servers, every feature the list turns off, read from `codex features list` with its stage and its state (a stage that begins with `removed` counts as removed, whatever columns follow), the servers once more with plugins off, which is what tells a plugin's server from a config server (the config's plugin entries echo whatever they are given, so they decide nothing), the effective `web_search`, and a given-back server's `enabled_tools` and default approval. It is the only look at the web tool and the features. `mcp` (mode B step 4 on [herdr-core](#the-herdr-core-route) or [Herdr](#the-herdr-route)) reads what a running mode B worker really has connected, `codex_tui` and the connectors' servers included. Neither sees an app server already running in the checkout, which keeps the list it started with; the release rule above covers that. Neither shows a tool's own `approval_mode`: for a give-back, the preflight's `approval_lines` lists those lines of the user's config and of the checkout's `.codex/config.toml`. A companion worker has no screen for `mcp`. To see what its app server started with, a diagnostic and not a check, read its arguments while its task runs; it prints a `codex` path, the list's lines, then `app-server`:

  ```
  for p in $(pgrep -f ' app-server$'); do [ "$(readlink /proc/$p/cwd)" = "<checkout>" ] && tr '\0' '\n' < /proc/$p/cmdline; done
  ```
- **Giving a server or the web back is the user's decision, each time.** A task that needs one of these servers, a tool Codex refuses, or the web gets it back only after the user says yes to that dispatch. Prepare it in a copy of the list: `cp "<no-mcp>/no-mcp.args" "<run>/out/<task>.no-mcp.args"`, then edit the copy. Every value keeps its own `-c` line before it, and every plugin entry stays inside the one `plugins=` value. The web: the copy drops the `web_search="disabled"` line and the `-c` line before it, and Codex uses its default, `cached`; `web_search="live"` in its place lets it fetch pages live. A restored server gets three settings, because the user's config can approve a whole server or single tools and the copy's values override it:
  - `enabled_tools`, naming only the task's tools;
  - `default_tools_approval_mode="auto"`, the setting that approves nothing by itself: under `never`, Codex runs a tool only when it is marked read-only, or marked both not destructive and closed-world;
  - an `approval_mode` for each of those tools: `"auto"`, or `"approve"` for a tool the task needs that Codex would refuse. Never approve the whole server.

  A config server: its `enabled=false` value becomes the three values. The copy for `tauri` with one tool, `<tool>` the only part to fill in:

  ```
  -c
  plugins={"mongodb@mongodb-plugins"={enabled=false},"unified-computer-use@openai-bundled"={enabled=false}}
  -c
  mcp_servers.tauri.enabled_tools=["<tool>"]
  -c
  mcp_servers.tauri.default_tools_approval_mode="auto"
  -c
  mcp_servers.tauri.tools.<tool>.approval_mode="auto"
  -c
  mcp_servers.node_repl.enabled=false
  -c
  features.apps=false
  -c
  features.plugins=false
  -c
  features.remote_plugin=false
  -c
  features.plugin_sharing=false
  -c
  features.browser_use=false
  -c
  features.browser_use_external=false
  -c
  features.computer_use=false
  -c
  features.in_app_browser=false
  -c
  features.skill_mcp_dependency_install=false
  -c
  web_search="disabled"
  -c
  features.image_generation=false
  ```

  A plugin's server: first find every server the plugin supplies, with no model turn. Run `xargs -d '\n' -a "<file>" codex mcp list --json` on the list and on a scratch copy whose entry for the plugin reads `{enabled=true}` and which drops the `-c features.plugins=false` line; the names only the scratch run shows are the plugin's servers. A plugin's servers load only while `plugins` is on, so the copy drops the `-c features.plugins=false` line too, and the preflight accepts `plugins` on for exactly that: a server given back through its plugin, which it tells from a config server by listing the servers once more with plugins off and keeping only a server that list drops. With plugins on, the user's other plugins load again as well, their skills with them, and a server one of them supplies shows in the preflight as a mismatch while the user's config enables it, until the copy names that plugin `{enabled=false}` in the same value. Its entry in the task's copy then reads `{mcp_servers={<server>={<the three values>},<other server>={enabled=false}}}`, one `enabled=false` entry for each other server it supplies. The copy for `mongodb`, the only server `mongodb@mongodb-plugins` supplies (checked 2026-11-18), with that line dropped:

  ```
  -c
  plugins={"mongodb@mongodb-plugins"={mcp_servers={mongodb={enabled_tools=["<tool>"],default_tools_approval_mode="auto",tools={<tool>={approval_mode="auto"}}}}},"unified-computer-use@openai-bundled"={enabled=false}}
  -c
  mcp_servers.tauri.enabled=false
  -c
  mcp_servers.node_repl.enabled=false
  -c
  features.apps=false
  -c
  features.remote_plugin=false
  -c
  features.plugin_sharing=false
  -c
  features.browser_use=false
  -c
  features.browser_use_external=false
  -c
  features.computer_use=false
  -c
  features.in_app_browser=false
  -c
  features.skill_mcp_dependency_install=false
  -c
  web_search="disabled"
  -c
  features.image_generation=false
  ```

  Then ask the user in one question ([section 7](#7-ask-the-user)), showing: the copy; the preflight's JSON for the dispatch (`--give-back`, and `--list "<copy>"` or the mode B args file), which must have exited 0; for a server, the plain `env CODEX_NO_MCP_ARGS="<copy>" PATH="<no-mcp>:$PATH" codex mcp get <server>` from the checkout and the preflight's `approval_lines`; and what the copy reaches outside the sandbox: a server's tools, or the web, where a worker can put what it has read into a query or URL and reads untrusted pages. Dispatch only on a yes. A companion worker: release the checkout, then dispatch with `env CODEX_NO_MCP_ARGS="<copy>" PATH="<no-mcp>:$PATH" node "<companion>" task …`, `<copy>` an absolute path, the same on its resume; release the checkout again once the task is accepted or replaced, before anything else runs there. When that release ends in anything but `stopped` or `not-running`, the runtime may still hold what the copy gave back: dispatch nothing more in that checkout and stop for the user ([section 7](#7-ask-the-user)). A mode B worker: its args end with the copy in place of the list, and its `mcp` must show a server given back connected with exactly those tools (`mcp` shows no web: the preflight is its only check).
- **`codex_tui`**, the Codex screen's own tools on the user's Codex threads and worktrees, has no off switch. Mode B workers have it, and every Codex brief says not to use it ([section 3](#3-brief-a-worker)).
- **Anything else stops the dispatch.** A preflight or `mcp` exit, error or result that this section and step 4 don't list: dispatch nothing, close a worker already started, and stop for the user.

### The background route

Run the provider's command in background Bash (`run_in_background`), with absolute paths, and record Bash's background task ID; its exit wakes you only on harnesses that wake on background exits. On Pi and Codex, keep your turn going and poll worker status as described under [the herdr-core route](#the-herdr-core-route). Codex: `> "<run>/out/<task>-<attempt>.txt" 2>&1`. Headless Claude (`--output-format json`), DeepSeek and Antigravity: `> "<run>/out/<task>-<attempt>.json" 2> "<run>/out/<task>-<attempt>.err"`; the `.json` file is the result object.

### The Herdr route

Every worker runs through [scripts/herdr-worker.sh](scripts/herdr-worker.sh), recorded as `<herdr-worker>`. Its header lists every subcommand, its JSON and its exit codes; every call prints one JSON object. The user sees one workspace per run, `w-<run slug>`, holding one tab per worker labelled `<task> <provider> <effort>` (`T41 codex xhigh`), which shows `working` and then `done`. A worker in a tab outlives your session and dies only with the Herdr server or its tab, so while any run has a worker in a tab, leave the server alone: no `herdr update`, no server stop or restart.

**Mode A, the default: the headless worker in a tab.** Every provider.

1. Write the provider's command (from `workers.md` when it gives one), without output redirections, to `<run>/out/<task>-<attempt>.cmd`. For headless Claude, switch `--output-format json` to `stream-json --verbose`.
2. `"<herdr-worker>" launch --run "<run>" --id <task>-<attempt> --label "<label>" --cwd "<checkout>" --harness claude|codex|deepseek|agy --cmd-file "<run>/out/<task>-<attempt>.cmd"`. Output goes to `out/<id>.log`, stderr to `out/<id>.err` (Codex's goes into the log). For Codex, record the job ID now, as above.
3. In background Bash with `timeout` 7200000: `"<herdr-worker>" wait --run "<run>" --id <id>`. Record the id and the wait's task ID. Its exit wakes you:
   - 0: the worker ended by itself; its own status is `exit_code`.
   - 3: the wait's own limit, just under two hours, passed. The worker is unaffected; start the wait again.
   - 4: the worker was stopped: its tab closed, Ctrl+C in it, or `close`. Treat it as a stall ([section 5](#5-nudge)).
   - 7: the worker was lost: what supervised it died, so its exit code is unknown. Check its checkout and log, then treat it as a stall.

   One known limit: a worker whose supervisor was killed by hand and whose tab was then closed while no `wait` ran keeps running, unsupervised, until the next `wait` or `close` on it stops it. `status` shows it with `supervisor_alive` and `pane_present` both false; `close` it.

**Mode B, on request: an interactive agent the user can steer.** Choose it when the user may want to watch a worker and type into it. It takes Claude (`--kind claude`), Codex (`--kind codex`), DeepSeek through Pi (`--kind pi`) and Antigravity (`--kind agy`). When you start a run's first mode B worker, tell the user not to type in a worker's tab while you are prompting it: `prompt` and `mcp` read the composer, then send in a second Herdr call, and a draft the user starts or a dialog that opens in between can receive the text (Herdr has no atomic check-and-send).

1. Write the agent's arguments to `<run>/out/<id>.args`, **one argument per line, passed as is**: write exactly the characters the program should receive. Shell quotes are not needed and are not removed, and nothing is expanded; empty lines are skipped. A flag and its value are two lines.
   - Claude: `--model`, `<model>`, `--effort`, `<effort>` (when one is named), `--permission-mode`, `auto`, `--strict-mcp-config`, plus `--advisor`, `<model>` when `workers.md` names one. Code Mode and any other variable the agent reads at start go to `start` as `--env CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1`.
   - Codex: a builder or a read-only reviewer, `<model>` and `<effort>` from the pin or tier and every path absolute. Its report goes in a folder of its own, `<run>/out/<id>/`. Builder, whose shell commands write in its checkout, the Git folders listed and its report folder:

     ```
     -m
     <model>
     -c
     model_reasoning_effort=<effort>
     --ask-for-approval
     never
     --sandbox
     workspace-write
     --add-dir
     <git dir>
     --add-dir
     <common git dir>/objects
     --add-dir
     <common git dir>/refs
     --add-dir
     <common git dir>/logs
     --add-dir
     <run>/out/<id>
     ```

     `<git dir>` is the worktree's own Git folder, `git -C "<checkout>" rev-parse --path-format=absolute --git-dir`, and `<common git dir>` the same with `--git-common-dir`. With those writable the builder runs `git add` and `git commit` in a linked worktree and commits itself, like a Claude worker. Its shell commands can't write the repo's config or hooks and have no network, as in mode A. Read-only reviewer, its TOML quotes part of the values:

     ```
     -m
     <model>
     -c
     model_reasoning_effort=<effort>
     --ask-for-approval
     never
     -c
     default_permissions="reviewer"
     -c
     permissions.reviewer.filesystem={":root"="read","<run>/out/<id>"="write"}
     ```

     Its shell commands read everything and write only in `<run>/out/<id>`. The profile is its whole sandbox: a `--sandbox` flag would replace it.

     Both end with the no-MCP list ([No MCP servers](#no-mcp-servers-for-codex)), or a give-back task's copy of it: `{ echo; cat "<no-mcp>/no-mcp.args"; } >> "<run>/out/<id>.args"`. The empty line `echo` adds is skipped, and it keeps the list's first line off a last line written without its newline. Then run the preflight on the args file ([No MCP servers](#no-mcp-servers-for-codex)), and `start` only on its exit 0.
   - Pi: `--model`, `openrouter/<the DeepSeek model>` (`openrouter/deepseek/deepseek-v4.1-flash-1017` unless `workers.md` names another), `--thinking`, `<effort>`. Pi starts with the user's own extensions, packages, skills and MCP servers, as the user's own Pi sessions do, because the linters and other tools help the worker (the owner's decision, 2026-11-18); Herdr's state extension is among them, which is how Herdr tracks the agent's state. A Pi worker can therefore reach what those extensions reach, for example the user's Telegram ask extension, so its brief says not to contact the user and to put questions in its report.
   - Antigravity: `--model`, `<model>`, `--effort`, `<effort>`, `--dangerously-skip-permissions`. Without that last flag the worker stops at "Run this command?" on its first shell command; the headless wrapper passes it too. Mode B doesn't go through `<antigravity>`, so there is no systemd scope and no print-mode timeout: the worker ends with its pane on `close`.

     In a checkout you made, two more lines after those flags open agy ready, with no trust dialog and no write to the user's settings: `--settings`, then one line of JSON, `{"trustedWorkspaces":[...]}`, holding the user's existing trust entries plus this checkout's physical path and nothing else. A parent folder's entry still shows the dialog; only the checkout's own path clears it. Confirm `agy --help` lists `--settings` before you write it: a CLI without the flag takes the authorized alternative of step 3, never a launch it rejects. Print the JSON from the file and paste it as the `--settings` value, one argument, exactly as printed, with `checkout` resolved as `start` resolves `--cwd`:

     ```
     checkout=$(cd "<checkout>" && pwd -P)
     agy_settings=~/.gemini/antigravity-cli/settings.json
     jq -c --arg checkout "$checkout" '{trustedWorkspaces: ((.trustedWorkspaces // []) + [$checkout] | unique)}' "$agy_settings"
     ```
2. `"<herdr-worker>" start --run "<run>" --id <id> --label "<label>" --cwd "<checkout>" --kind claude|codex|pi|agy --args-file "<run>/out/<id>.args" --report "<run>/out/<id>/report.md"`, plus the `--env` items; `start` creates the report's folder. It returns when the agent is ready (0), at a dialog (5, the screen in `screen`), or not ready yet (3: run `"<herdr-worker>" ready --run "<run>" --id <id>`, which exits the same way). A 0 says the composer was empty at that read, no more.
3. On 5: read `screen`. Only in a checkout you made, answer these dialogs with `"<herdr-worker>" keys --run "<run>" --id <id> --keys "<keys>"` (Herdr key names):
   - Codex, "Trust this folder?": `enter` (Trust and continue). Codex trusts the repository root, for a linked worktree its main repo, and saves that in `~/.codex/config.toml`, so worktrees of a trusted repo never show it.
   - Codex, "Hooks need review": `esc`. Codex continues this session without the new or changed hooks and saves nothing. It shows whenever a hook is new or changed to Codex, so in every new worktree of a repo that tracks `.codex/hooks.json`.
   - Antigravity, "Do you trust the contents of this project?": the session-only `--settings` overlay of step 1 keeps it off the screen, so close the worker and check that overlay before anything else: `--settings` and one line of JSON whose `trustedWorkspaces` holds the user's existing entries plus this checkout's physical path. Correct the args before retrying, and retry once under the next attempt number with the repaired overlay. A retry that still prompts ends the retry path: take the run's approved fallback or an explicitly authorized per-checkout trust dialog, not another attempt. Answer `enter` (`> Yes, I trust this folder`) only when the user has authorized it, and record that path's membership in `trustedWorkspaces` immediately before and immediately after the dialog, absent then present, keeping the record with the attempt: it saves the path in `~/.gemini/antigravity-cli/settings.json`, the one newly saved entry you remove when you remove the worktree ([Clean up after Antigravity workers](#clean-up-after-antigravity-workers)).
   - Claude or Pi, its folder-trust dialog: the keys for its trust choice, read from `screen` (such as `down enter`).

   Two different dialogs in a row count as one: still 5, with the latest screen in `screen`, so read it before you answer. Every other dialog is the user's to answer in the tab. Then `ready` again. Send the first prompt only after `start` or `ready` exits 0, and for Codex after step 4.
4. Codex: before its first prompt, check every worker's MCP servers with `"<herdr-worker>" mcp --run "<run>" --id <id>`, the second look after the preflight: what the agent really has connected. It sends `/mcp verbose` only to an empty composer after two identical screen reads with a 250 ms pause between them. It reads the list Codex prints, opens no turn and leaves the composer empty. Expected: `connected` holds `codex_tui` (Codex's own tools, no off switch) and each server the args give back, listing exactly that server's `enabled_tools`, and every other server in `servers` reads `disabled`.
   - 0: compare the result with the expected list. Any other server or tool, or another status (a server starting, failed or waiting for a sign-in): close the worker and stop for the user.
   - 1 (`mcp_unreadable`, `mcp_turn_opened`): close the worker and stop for the user. With `sent: false` (reason `list_on_screen`) nothing was sent, but a list already on screen, from an earlier `mcp` or someone's `/mcp` in the tab, can't be told from a new one: still close and stop.
   - 5 or 3: nothing was sent, or a dialog opened after the list. A dialog (5): answer it as in step 3 or leave it to the user. A draft or a menu (3) is the user's. If too little time remains to settle, send and read, `mcp` exits 3 with the last screen. Run `ready` until it exits 0, then `mcp` again. 4: treat it as a stall.
5. Write "Read and follow the brief at `<brief>`. Write your report to `<run>/out/<id>/report.md`, then end your turn." to `<run>/out/<id>.prompt`. In background Bash with `timeout` 7200000: `"<herdr-worker>" prompt --run "<run>" --id <id> --text-file "<run>/out/<id>.prompt"`. Each prompt is one turn; record `session_id` from its JSON once it is set. A Codex worker's id is verified as its own: Herdr's, or its checkout's only Codex session written since it started; `session_ambiguous: true` means two Codex agents wrote in that checkout, and the id stays unset. Its exit wakes you:
   - 0: the agent finished its turn and wrote the report during it (`report_turn` equals `turn`). A report from an earlier turn or attempt never counts.
   - 5 with `delivered: false`: the agent was at a dialog, so the prompt was refused and no turn opened. Answer the dialog as in step 3 or leave it to the user, run `ready` until it exits 0, then send the same prompt again. `wait` refuses here (64 `not_delivered`).
   - 5 with `delivered: true`: the agent waits at a dialog mid-turn. Answer it as in step 3, then `"<herdr-worker>" wait --run "<run>" --id <id>` in background Bash, which exits like `prompt`. `wait` is only for a delivered prompt.
   - 6: the agent ended its turn without writing the report. Read `screen`, then `prompt` again with what remains.
   - 3 with `delivered: false`: nothing was sent and no turn opened, because the agent's input was not its empty prompt (for Codex: a draft in the composer, the history search, a menu, or a pane too narrow for its footer hints; the screen is in `screen`). What is on screen is the user's: run `ready` until it exits 0, then send the same prompt again.
   - 3 with `delivered: true`: time is up and the turn is still going: `wait` again. 4: the agent or its tab is gone; treat it as a stall.

### The herdr-core route

Record the absolute path to `scripts/hc-worker.sh` as `<hc-worker>` in `rules.md`. Each call returns one JSON object. Read the script header for the arguments, fields and exit codes. [hc-worker.sh](scripts/hc-worker.sh)

Every run gets its own space, `orch-<tag>`, named `run <slug>`, where each worker gets a tab. The conductor stays in its own space, pinned; the first `launch` or `start` records the run space, conductor terminal and hc session in `workers.json`, pins the conductor and retries a failed pin on the next `launch` or `start`. Closing a worker tab ends that worker, and closing the run's space ends its workers. Give each tab a label such as `T41 codex xhigh` (`<task> <provider> <effort>`). If the desktop window is closed, the space or tab can show its default name or number; on `space_named: false` or `tab_named: false`, run `status` after the window opens to retry naming.

Workers outlive the conductor's terminal. After a handoff, run `"<hc-worker>" status --run "<run>"` in the same hc session. The next launch reuses the run's recorded space wherever the new conductor sits. Exit 64 `other_session` means to return to the recorded session.

Follow the owner's desktop app instructions in `~/.config/herdr-app/AGENTS.local.md`. Leave the app as you find it, including its layout and the conductor's pin. Operate only on worker terminals this run started. Leave the owner's core running. Never run `hc server stop` or `hc server restart`, or update herdr-core, on a core that hosts a run's workers.

On any route, give a task whose tests need hc to a non-Codex provider. A sandboxed Codex worker can neither reach herdr-core nor start a test core. If the worker setting allows only Codex, hold that task as in §2.

A background `prompt` or `wait` that ends wakes you only if your harness continues on a background shell's exit. A Codex conductor's harness does not do that, and neither does a Pi conductor's harness. On Pi and Codex, keep your turn going while any of them runs: run a foreground polling loop (or at least every five minutes read each one's output and run `"<hc-worker>" status --run "<run>"`) and collect each result as it lands. On Pi this polling is mandatory so the behaviour is kept in every session. Never end your turn while a prompt or wait runs. End your turn only when none runs.

### Switch the conductor in place (`/new` + next prompt)

The conductor can clear its own context and start the next session in the same terminal, without asking the owner to type `/new`: use [conductor-switch-pi.sh](scripts/conductor-switch-pi.sh). It waits for the terminal's Pi to be quiet (three checks, 10 s apart, same foreground PID), sends `/new` with `hc send`, waits for the new session to be idle, then pastes the prepared prompt file and succeeds when the new Pi reports `working`. The script is detached with `systemd-run`, so it outlives the end of the current turn.

1. Write the injection file from `next-session-prompt.md`: a first paragraph telling the new session to announce itself to the owner (plain English, Telegram and terminal word for word), then the whole `Prompt for the new conductor` section. Keep it non-empty and under the `hc send` size limit (100000 bytes).
2. Launch it detached from the workspace root, e.g.:

   ```sh
   systemd-run --user --unit="conductor-switch-$(date +%H%M)" --collect \
     --property="WorkingDirectory=$PWD" \
     "$PWD/.agents/skills/orchestrator/scripts/conductor-switch-pi.sh" t2d <prompt-file> <log-file>
   ```

   The terminal argument is the conductor's hc terminal id (here `t2d`). The script refuses a missing or empty prompt file, exits if the foreground PID changes before `/new`, retries the prompt up to three times, and logs each step to `<log-file>` (exit 0 when the new conductor is working). Leave the terminal alone after launching: do not type, poll or touch its pane; the script owns the switch. Check that the systemd unit started and the log has its first line, then finish your turn so the terminal becomes idle. Confirm the unit ran (`systemctl --user status <unit>`) and the new session's announcement arrives, or read `<log-file>` if it did not.

**Mode A runs a headless worker in a tab: the default for providers other than Claude and Codex, unless `workers.md` says otherwise.**

1. Write the provider's command to `<run>/out/<id>.cmd` with `<id>` set to `<task>-<attempt>`. Use the provider's mode A recipe without output redirection. For headless Claude use `--output-format stream-json --verbose`. For DeepSeek add `--stream`. The runner sets the worker guard (`HC_SESSION=orch-worker-guard`, with `HC_TERMINAL_ID`, `HC_TERMINAL_SOCKET` and `HC_SOCKET` unset) for every worker, so a bare hc reaches the guard core.
2. Run `"<hc-worker>" launch --run "<run>" --id "<id>" --label "<label>" --cwd "<checkout>" --harness "<harness>" --cmd-file "<run>/out/<id>.cmd"`. Use `claude`, `codex`, `deepseek`, `agy` or `plain` for the harness. On 0 record the worker ID and, for companion Codex, its job ID. For `codex` and `plain`, stderr joins stdout in `out/<id>.log`. For the other harnesses, stderr goes to `out/<id>.err`. Record Antigravity's systemd scope from the first line of that file. The tab shows the log and holds its final `done` or `error` mark until close. On 1 read the error and inspect `status` before retrying a partial launch. On a usage error (64), correct the arguments or use a fresh attempt ID.
3. Run `"<hc-worker>" wait --run "<run>" --id "<id>"` in background Bash with a 7200000 ms timeout. Record its task ID. On Pi and Codex its exit does not wake you: keep your turn going and poll `status` as described above. On 0 read the worker's own `exit_code` and collect its result. On 3 the wait timed out, so wait again. On 4 the worker stopped. On 7 its supervisor died without an exit record. For either, inspect the checkout and log and follow [the stall rule](#5-nudge). A fresh wait on a closed worker exits 64.

**Mode B runs an interactive agent: the default for Claude and Codex workers, and on request (or via `workers.md`) for the other providers.** The owner's rule (2026-12-02): "From the next dispatch, start Codex and Claude workers in mode B (interactive, hc-worker.sh start), not as mode A companion jobs, so their tabs show the agent itself." Before the first one, tell the user to leave the worker's tab untouched while you send a prompt or check MCP. hc can hold a send for about 90 seconds while someone types, then append it to their draft.

1. Write one literal argument per line in `out/<id>.args`. Use the Claude, Codex, Pi (DeepSeek) or agy (Antigravity) recipe in [Herdr mode B step 1](#the-herdr-route). For Codex, `start` adds `--no-daemon`; run the preflight on the args file first and start only on exit 0. For agy use the checkout's session-only `--settings` trust overlay.
2. Run `"<hc-worker>" start --run "<run>" --id "<id>" --label "<label>" --cwd "<checkout>" --kind "<kind>" --args-file "<run>/out/<id>.args" --report "<run>/out/<id>/report.md"`. Use `claude`, `codex`, `pi` or `agy` for the kind. Supply each environment item with `--env KEY=VALUE`. The launcher sets `HC_SESSION=orch-worker-guard` so a bare hc in the worker reaches the guard core. Keep the guard in place. `HC_SESSION`, `HC_SCOPE`, `HC_TERMINAL_ID`, `HC_TERMINAL_SOCKET` and `HC_SOCKET` are reserved. Passing one exits 64 `env_reserved`. Remove that item before retrying.

   Pass secrets only under names containing `KEY`, `TOKEN`, `SECRET`, `PASS`, `AUTH`, `CREDENTIAL` or `COOKIE`, such as `OPENROUTER_API_KEY` for Pi. Matching uses substrings in any case. Choose other names for non-secret flags. Passing `SKIP_AUTH=1` would redact every `1` on returned screens. Other values and secrets wrapped across rows can remain visible.

   Keep `out/<id>.secrets.json` in place while the worker lives. If a result says `<withheld: redaction data missing>`, the file is missing or invalid. Ask the user to look at the tab. Never run `hc read` directly on a worker. It bypasses the script's terminal ownership check and secret redaction.

   On 0 the agent reports idle or done. Codex can show folder trust without reporting any status. `start` checks its screen and waits out its welcome animation, about 15 seconds. On 3 run `"<hc-worker>" ready --run "<run>" --id "<id>"` to check again. A Codex 3 with `not_ready` means its input is the user's, and nothing was typed: its document viewer is open (`viewer`), or a draft or menu fills its composer (`no_empty_composer`). Ask the user to close or send it, then run `ready`. On 5 read `screen` and follow step 3. On 4 the terminal is gone. Follow the stall rule.
3. At a trust dialog in a checkout you made, use `"<hc-worker>" keys --run "<run>" --id "<id>" --keys "<keys>"`. Read the current selection before sending keys.

   - Claude asks “Is this a project you created or one you trust?” Select “Yes, I trust this folder” and press `enter` (`down enter` if “No, exit” is selected).
   - Codex asks “Trust this folder?” Use `enter` for “Trust and continue” only in a checkout you made. It saves trust. If “Hooks need review” appears, use `esc` to continue without those hooks.
   - Pi asks “Trust project folder?” From “Trust”, send `down down enter` for “Trust (this session only)”.
   - If agy asks “Do you trust the contents of this project?”, close the worker, correct the overlay and retry once under a new ID. If it still asks, use the run's approved fallback. Press `enter` to save trust only with the owner's explicit authorization for that checkout. Record the entry as in Herdr mode B step 3.

   Leave other dialogs to the user. After an answer run `ready` before an unsent prompt, or `wait` for a delivered one. Read the new screen on each 5.
4. For each Codex worker, check MCP once after readiness and before the first prompt. Run `"<hc-worker>" mcp --run "<run>" --id "<id>"` as soon as `start` or `ready` returns 0. It sends `/mcp verbose` and reads the list without opening a turn. The default timeout is 15000 ms. It needs at least 5000 ms to send.

   - On 0 check `connected` for `codex_tui` and exactly the servers and tools given back for this worker. Every other server must read `disabled`. Record the pass in the ledger. An unexpected server, tool or status means close the worker and stop for the user.
   - On 1 close the worker and stop for the user. `mcp_turn_opened` means the check started a turn. For `mcp_unreadable`, read the reason. `list_on_screen` means an earlier list is visible and nothing was sent. `secret_in_list` means the list could expose a secret or the redaction file is missing or invalid. A second check after a pass usually finds the first list still on screen.
   - On 3 nothing was sent. Run `ready` and retry the check once ready. On 5 read the dialog. It can appear before or after the send. If you know nothing was sent, answer the dialog as in step 3 and retry once ready. If the check may have sent its command, close the worker and check a fresh attempt. On 4 follow the stall rule. On 64 `agent_working` or `turn_open`, the worker already has work before its check. Close the unverified worker and stop for the user.
5. In `out/<id>.prompt`, tell the worker to follow the brief at its absolute path, write `<run>/out/<id>/report.md` and end its turn. The prompt file takes up to 100000 bytes. Run `"<hc-worker>" prompt --run "<run>" --id "<id>" --text-file "<run>/out/<id>.prompt"` in background Bash with a 7200000 ms timeout. Record the task ID. On Pi and Codex its exit does not wake you: keep your turn going and poll `status` as described above. For a delivered turn use `"<hc-worker>" wait --run "<run>" --id "<id>"` the same way.

   - On 0 hc's turn count advanced and the worker wrote a non-empty report during this turn. Collect it.
   - On 3 or 5 check `delivered`. If false, nothing was typed: the agent was busy, silent, in error, out of time or not at its empty input (3, `not_ready` as in step 2), or at a dialog (5). Handle the dialog if present, run `ready` and resend the same prompt after exit 0. If true, the turn is open. Answer any dialog on 5, then `wait`. On 64 `turn_open`, a second prompt was refused, or another call was typing into the worker. Follow the original turn with `wait`; if that `wait` exits 64 `delivering`, the other call is still sending: run `wait` again once it returns. A `wait` that exits 64 `turn_moved` followed a turn another call already resolved: run `status`.
   - On 8 the prompt was typed, or may have been, but no start was seen (`state: "unconfirmed"`, `started: false`): `prompt` gives it after its start check, `wait` when the grace ends. The text may sit in the agent's input, so the turn stays open and `prompt` refuses. Run `wait` the same way; it collects a turn that starts late (0). After a `wait` 8, read `screen` first. If the prompt sits in the agent's input, ask the user to send it from the tab, then `wait` again. Otherwise close the worker and continue under the next attempt ID as [§5](#5-nudge) says for a worker stopped without its result.
   - Both commands take `--grace MS` for an agent that stops working without a report. The default is 300000 ms from the later of delivery and the last status change. A visible background-task footer, such as agy's `1 task(s)`, holds the turn even at `--grace 0`. A timeout still returns 3. A new wait can lose the grace from a footer that just disappeared.
   - On 6 the grace elapsed without this turn's report. Read `screen` before prompting for what remains. With `agent_status: "error"`, inspect the failure. A prompt to an agent still in error returns 3 undelivered. Treat a persistent error or exit 4 (worker gone) as a stall.

   Record `session_id` once available. Claude's comes from its open tasks folder, agy's from its conversation file. Pi keeps no session file open here and returns `null`. Codex uses its own open rollout or the checkout's only matching rollout. If `session_ambiguous` is true the ID stays null. The fallback searches the conductor's Codex home. Resume by ID only when it belongs to that worker.

After accepting a worker's result, run `"<hc-worker>" close --run "<run>" --id "<id>"`. At run end close all recorded workers and stop the guard core if it started. [Section 6](#6-check-a-result)

## 5. Nudge

- **Inspect a companion Codex worker** for a suspected stall: `env -u CODEX_NO_MCP_ARGS PATH="<no-mcp>:$PATH" node "<companion>" status "<job-id>" --cwd "<checkout>" --json`. When a Claude session ends normally, the plugin stops only the Codex jobs in the session's own working directory. A worker in another checkout (every worktree worker), or any worker after a crash, can still be running. Look it up by its recorded ID, which also finds earlier sessions' jobs, then cancel it or let it finish.
- **Stopped without its result** (out of turns, a question its brief answers, half done): resume it with what remains. Claude: SendMessage to its agent ID (load the tool through ToolSearch if it is deferred); it keeps its context. A companion Codex worker: replace `--fresh` with `--resume-last` in the dispatch command and use a brief of what remains, with the same `--cwd`, the same list and its preflight first. It resumes this session's latest task thread there and refuses while one is running. Headless Claude and DeepSeek: rerun the dispatch command with `--resume <session_id>`, a brief of what remains, and the same `--cwd`. Antigravity: the same, with `--resume <conversation_id>`. For a worker from an earlier session, start fresh with a brief that continues from the branch's state. On either tab route, close a mode A attempt before the next `launch` with the changed command and next attempt number. Give a live mode B worker another `prompt` once its delivered turn ends. A mode B Codex worker whose tab is gone resumes with a new `start` whose args file is the line `resume`, the line with its verified `session_id`, then its whole recipe from `-m` on; the conversation continues there. Without a verified id, start fresh with a brief of what remains.
- **Usage limit**: wait for the reset, with a background Bash `sleep` that wakes you then, or switch provider when the mode allows (`mixed`, `auto`). In `claude` or `codex` mode, tell the user what is waiting and until when.
- **Stall or provider error** (a crash, network failure, garbled output, or a worker far past its expected time with no new output): stop it and rerun with a fresh worker on the same tier. For a companion Codex worker, cancel with `env -u CODEX_NO_MCP_ARGS PATH="<no-mcp>:$PATH" node "<companion>" cancel "<job-id>" --cwd "<checkout>" --json`: stopping Bash alone can leave the shared Codex background process working in the checkout. Confirm with `status` before replacing it. On the background route, stopping DeepSeek's Bash task stops the worker. Stopping Antigravity's Bash task makes its wrapper stop the scope; when the wrapper was killed outright, stop the scope by its recorded name: `systemctl --user stop <scope>`. On either tab route, stopping the background `prompt` or `wait` task leaves the worker running. After cancelling a companion job, or directly for other workers, stop that attempt with the route's script (`hc-worker.sh` or `herdr-worker.sh`) and `close --run "<run>" --id "<id>"`.
- **Fails its checks after one correction round**: a fresh worker one tier up, given the brief plus what went wrong. Already at frontier: a fresh frontier worker on the other provider when the mode allows; otherwise the user decides.

## 6. Check a result

For headless DeepSeek read `is_error` and `result` in the output JSON first. For headless Antigravity read `status` (`SUCCESS` or `ERROR`), `error` and `response`. Read a companion Codex worker's launch output first. If its report is missing, retrieve the stored report or failure with `env -u CODEX_NO_MCP_ARGS PATH="<no-mcp>:$PATH" node "<companion>" result "<job-id>" --cwd "<checkout>" --json`. If `status` still lists the job as running after its process ended (the Bash exit, or `wait` on either tab route), the companion lost the turn: treat it as a stall ([section 5](#5-nudge)), and cancel the job first, since the cleanup helper skips a checkout with a job it thinks is running.

On either tab route, read mode A output from `out/<id>.log`. The last line for Claude and DeepSeek is the result object with `is_error`, `result` and `session_id`. A companion Codex log holds what its `.txt` would, and Antigravity's holds its JSON. For mode B read `out/<id>/report.md`.

Keep the mode A tab's mark current with the route's script (`hc-worker.sh` or `herdr-worker.sh`).

- While checking, use `state --run "<run>" --id "<id>" --state working --message checking`.
- While waiting for the user's answer, use `state --run "<run>" --id "<id>" --state blocked --message "<question number>"`.

On herdr-core, exit 1 `state_not_shown` means the runner did not confirm the mark. Inspect `status` before retrying. Mode B agents report their own state.

You are the reviewer. The worker's report is a claim; the checkout is the evidence. A worker's own model is never the only check of its work. In the worker's checkout, check:

- the branch and commit: the brief's branch, a clean tree, the briefed commit and message (a companion Codex worker in a linked worktree: its changes in the checkout and its message file, committed by you once every check passes);
- the diff against the brief: read every hunk; each goal met, nothing outside the scope, no stray churn (formatting, lockfiles, debug leftovers, unrelated files);
- the tests: the named tests exist and exercise the change (read them), and the focused commands pass when you rerun them yourself on the brief's same file list, since a worker's sandbox can differ from yours (Codex's has no network, and in a linked worktree it blocks asyncio's socket-pair wakeup in some tests). For a Codex result, your rerun is the one that counts; a sandbox-only test workaround the worker needed goes in the task's ledger row. The whole suite runs once, when every task of the spec is done;
- the project's rules and the plan's progress-tracking rule;
- each small decision the worker recorded: agree, or turn it into a question for the user.

Any review the project's route requires for this work also runs, as a worker's task. Routine defects go back to the same worker as a numbered list; material ones go to the user. Then integrate and update the ledger. After each integration, and after each compaction, check the handoff triggers: when one holds, follow the [orchestrator-handoff](../orchestrator-handoff/SKILL.md) skill instead of dispatching again. Otherwise dispatch whatever the integration unblocked.

Close each accepted tab worker with its route's script and `close --run "<run>" --id "<id>"`. Retry a failed or interrupted close that left the worker `closing`. For companion Codex, follow `codex_cleanup.argv` to release its runtime as described below. A mode B Codex worker ends with its terminal.

- On herdr-core, `close` verifies the worker's terminal, stops its mode A process group and finds detached processes by `HC_SCOPE`. If a replacement shell occupies the old address, leave it alone even when `pane_closed` is false. At run end use `"<hc-worker>" close --run "<run>" --all`. It tries every registered worker and exits 0 once every herdr-core worker is closed. Open entries started on the Herdr route are left untouched (`close --id` exits 64 `herdr_worker`); `close --all` lists them with `route: "herdr"` and no error, puts their IDs in `herdr_left_open`, and still exits 0. Leave those entries unclosed and unsignalled, and report `herdr_left_open` to the user. On exit 1 read the individual results and retry those still `closing`. Leave spaces and other terminals alone.
- On Herdr, `close` closes the worker's own pane. It stops the mode A process group or ends a mode B agent through Herdr. At run end use `"<herdr-worker>" close --run "<run>" --all`. A tab goes with its last pane and the workspace with its last tab. Panes the user added stay open and appear in `panes_not_in_registry`.

If a worker started the guard core, stop it at run end once `close --all` has succeeded (an exit 0 with `herdr_left_open` entries counts) and no other run has workers using that guard. Put these lines in a script file and run the file with Bash. The export and check belong in the same file as the stop.

```bash
export HC_SESSION=orch-worker-guard
[ "$HC_SESSION" = orch-worker-guard ] || exit 1
unset HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SOCKET
hc server stop
```

Done when: every hunk is read, the focused tests pass on your rerun, the ledger row says accepted, and the task's tab worker, if any, is closed.

### Release finished Codex runtimes

The parent conductor owns this cleanup. Companion 1.0.6 can keep completed threads and their MCP/REPL helpers loaded after the worker exits. A worker's final answer, a Bash exit, or `cancel` alone does not release the shared broker.

After collecting the result and accepting a companion Codex worker's task, clean its checkout before dispatching more work and before removing its worktree; a worktree already removed is cleaned by its old path. Also clean a cancelled or failed attempt once its failure is recorded and you have decided to replace it with a fresh worker. Keep the runtime while planning to use `--resume-last` with the same list in force, while a correction or approval is pending, or when the user wants a background service to keep running. Release it whenever the list in force changes, which a give-back always does, before its dispatch and after its task.

Run from the parent on the host, using this skill's helper:

```
python3 "<cleanup>" --workspace "<checkout>" --execute
```

This inspects only that checkout. It checks the broker's process identity, saved terminal job results, idle/error thread status, connected clients, and descendant helpers before sending `broker/shutdown`. It leaves saved results and conversation files in place and checks that the original process tree exited. The plugin starts a new broker on the next task. Omitting `--execute` performs a dry-run. The helper is Linux-only (it reads `/proc` and `ss`); on another OS it reports `skipped`, and the runtime lasts until the session ends.

Record `stopped` or `not-running` in the ledger. On `skipped` or `incomplete` (exit 2), record the reason; do not replace this with `pkill`, a global process kill, or repeated polling. Revisit it once at a later natural wake-up if the reason has cleared. Do not start another task in the same checkout during cleanup. If another session shares that checkout, coordinate with it first; the broker's shutdown RPC has no atomic idle check. Run the helper once per releasable Codex checkout again before closing a run or handing it back to the user, and mention any runtimes left active or skipped.

### Clean up after Antigravity workers

An Antigravity worker on the wrapper releases its processes and memory when the wrapper stops its scope, so a scope that outlives its worker is the one leak to look for. After collecting an Antigravity result, and again before closing a run or handing it back, run `systemctl --user list-units --all 'antigravity-worker-*' --no-legend`. Stop each listed scope that no running worker of yours owns, by name (`systemctl --user stop <scope>`). Then record `stopped` in the cleanup column of the task's ledger row, or `clean` when nothing was listed.

A mode B Antigravity worker on either tab route normally opens with the session-only `--settings` overlay from the [provider recipe](#the-herdr-route), so it leaves no trust entry to remove. Only a worker whose trust dialog was answered with the user's authorization (mode B step 3 on [herdr-core](#the-herdr-core-route) or [Herdr](#the-herdr-route)) leaves a `trustedWorkspaces` entry, and only that exact path, absent before the dialog and present after it in the attempt's record, is yours to remove: an entry the file held before the worker started stays. Ledger the cleanup row only from that record. When you remove that worker's worktree, drop exactly that path, written as the checkout's `pwd -P` path, in one atomic edit, leaving every other entry and key as it was (the user's decision, 2026-11-19), then check that the file's `trustedWorkspaces` lists every entry it held but that one:

```
f=~/.gemini/antigravity-cli/settings.json; jq -j --arg p "<checkout>" '.trustedWorkspaces -= [$p]' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
```

Confirm the path is still listed before that write, and skip it when the path is already gone:

```
jq -e --arg p "<checkout>" '.trustedWorkspaces | index($p)' ~/.gemini/antigravity-cli/settings.json > /dev/null
```

## 7. Ask the user

Ask only for decisions that are the user's: behaviour the user will see, scope and priority, spending money, anything irreversible or public (pushing, releasing, sending), and departures from the plan. Decide the rest yourself and record it in the ledger.

- Number the questions, grouped by task. For each: what it is and why it matters in one to three plain sentences, lettered options, then **Recommend x** with a one-line reason. Business words, not code names.
- Ask through the channels the user's own instructions name, for example a messaging channel plus the terminal with the same wording, first answer wins. When a second channel can answer, ask in the terminal as plain text that ends your turn, so the other answer can arrive.
- Keep every task that doesn't depend on the answer moving; mark the dependent ones held.

## 8. Report

Post one- or two-line updates at events: a task accepted or integrated, a worker escalated, a wait on a usage limit, a new question. Whenever you send a decision or progress report on a messaging channel such as Telegram, also display the same wording in the terminal, so the owner can look at the phone or the terminal and see the same state. When the run ends or pauses, report what was integrated (branches, commits), what is held and why, and the open decisions in the ask format; then set the ledger's first line to `Run: closed` if nothing is left.
