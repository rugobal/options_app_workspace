#!/usr/bin/env python3
"""CLI tests for hc-worker.sh (common parts, mode A and mode B) against an isolated hc session.

Mode B tests never start a real agent: every start goes through start_agent, which puts a folder
of fake claude, codex, pi and agy programs first on the agent's PATH.

Run: python3 .agents/skills/orchestrator/scripts/test_hc_worker.py
"""

import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True

SCRIPT = Path(__file__).with_name('hc-worker.sh')

# A fake interactive agent: it reports OSC 7501 states and reacts to the lines typed into it.
FAKE_AGENT = r'''#!/usr/bin/env bash
st() {
  local seq="state=$1"
  [ -z "${2:-}" ] || seq+=":kind=$2"
  # FAKE_MSG: a diagnostic that echoes the agent's key, as its status message
  [ -z "${FAKE_MSG:-}" ] || seq+=":msg=$(printf 'diag %s' "${FAKE_API_KEY:-}" | base64 -w0)"
  printf '\033]7501;%s:app=fake\033\\' "$seq"
}
dir=${FAKE_DIR:?}
printf '%s\n' "$0" "$@" > "$dir/argv"
printf 'var=%s\nhc_terminal_id=%s\nhc_scope=%s\nhc_session=%s\nhc_terminal_socket=%s\nhc_socket=%s\n' "${FAKE_VAR:-unset}" "${HC_TERMINAL_ID:-unset}" "${HC_SCOPE:-unset}" \
  "${HC_SESSION:-unset}" "${HC_TERMINAL_SOCKET:-unset}" "${HC_SOCKET:-unset}" > "$dir/env"
draw_mcp_header() {
  [ -z "${FAKE_MCP_NOTE:-}" ] || echo "[hc] incomplete: older output may be missing"
  echo "fake agent up"
  [ -z "${FAKE_API_KEY:-}" ] || echo "key in use: $FAKE_API_KEY"
}
draw_mcp_list() {
  printf '\033[H\033[2J'
  draw_mcp_header
  printf '\n/mcp\n\n🔌  MCP Tools\n\n'
  if [ "$1" != no_tui ]; then
    printf '  • codex_tui (environment local): connected (2 tools)\n'
    printf '    • Auth: Unsupported\n'
    printf '    • Tools: codex_tui_list, codex_tui_read\n'
    printf '    • Resources: (none)\n'
    printf '    • Resource templates: (none)\n\n'
  fi
  printf '  • tauri: disabled (0 tools)\n'
  printf '    • Auth: Unsupported\n'
  printf '    • Tools: (none)\n'
  printf '    • Resources: (none)\n'
  printf '    • Resource templates: (none)\n\n'
  printf '›\n\n  ? for shortcuts\n'
  [ -z "${FAKE_MCP_NOTE:-}" ] || echo "[hc] only its screen: fake note"
}
if [ -n "${FAKE_MCP:-}" ]; then
  stty -echo 2>/dev/null || true
else
  echo "fake agent up"
fi
# A fake codex (not an MCP one) draws Codex's empty composer with its passive hint when it waits for input.
codex=""
[ "$(basename "$0")" != codex ] || [ -n "${FAKE_MCP:-}" ] || codex=1
composer() { [ -z "$codex" ] || printf '\n›\n\n  ? for shortcuts\n'; }
anim_pid=""
stop_anim() {
  if [ -n "$anim_pid" ]; then
    kill "$anim_pid" 2>/dev/null || true
    wait "$anim_pid" 2>/dev/null || true
    anim_pid=""
  fi
}
trap stop_anim EXIT
midturn=0
case ${FAKE_SESSION:-} in
  claude)   # what Claude Code keeps open: <tmp>/claude-<uid>/<cwd-slug>/<session-id>/tasks
    mkdir -p "$dir/claude-$(id -u)/slug/$FAKE_SID/tasks"
    exec 8< "$dir/claude-$(id -u)/slug/$FAKE_SID/tasks" ;;
  codex)    # what Codex keeps open: its own rollout and a sub-agent's
    mkdir -p "$dir/sessions/2026/12/02"
    main="$dir/sessions/2026/12/02/rollout-2026-12-02T10-00-00-$FAKE_SID.jsonl"
    sub="$dir/sessions/2026/12/02/rollout-2026-12-02T10-00-01-11111111-2222-3333-4444-555555555555.jsonl"
    printf '{"type":"session_meta","payload":{"id":"%s","source":"cli"}}\n' "$FAKE_SID" > "$main"
    printf '{"type":"session_meta","payload":{"id":"11111111-2222-3333-4444-555555555555","source":{"subagent":{"other":"guardian"}},"parent_thread_id":"%s"}}\n' "$FAKE_SID" > "$sub"
    exec 7< "$main" 8< "$sub" ;;
esac
case ${FAKE_START:-idle} in
  idle)
    if [ -n "${FAKE_MCP:-}" ]; then
      printf '\033[H\033[2J'
      draw_mcp_header
      printf '\n›\n\n  ? for shortcuts\n'
      [ -z "${FAKE_MCP_NOTE:-}" ] || echo "[hc] only its screen: fake note"
    fi
    st idle
    composer
    if [ -n "${FAKE_MCP_ANIM:-}" ]; then
      (
        frames=('⠁ ⠂' '⠄ ⠈' '⠐ ⠠' '⡀ ⢀' '⠋ ⠙' '⠹ ⠸' '⠼ ⠴' '⠦ ⠧')
        limit=55
        [ "${FAKE_MCP_ANIM}" != dialog ] || limit=45
        i=0
        # Draw changing braille dots past Codex start's 3 s status-standing period.
        while [ "$i" -lt "$limit" ]; do
          f1=${frames[$((i % ${#frames[@]}))]}
          f2=${frames[$(((i + 3) % ${#frames[@]}))]}
          printf '\033[3;1H› %s  \n  %s  ? for shortcuts\n' "$f1" "$f2"
          i=$((i + 1))
          printf '%s\n' "$i" > "$dir/anim_frames"
          sleep 0.1
        done
        if [ "${FAKE_MCP_ANIM}" = dialog ]; then
          printf '\033[H\033[2J  Trust this folder?\n\n› 1. Trust and continue\n  2. Open restricted\n\n  Press enter to continue\n'
        fi
        : > "$dir/anim_done"
      ) &
      anim_pid=$!
    fi ;;
  codex_mcp_list)
    draw_mcp_list ok
    st idle ;;
  blocked) echo "Do you trust this folder? y/n"; [ -z "${FAKE_API_KEY:-}" ] || echo "key in use: $FAKE_API_KEY"; [ -z "${FAKE_MODE:-}" ] || echo "mode: $FAKE_MODE"; st blocked permission ;;
  codex_transcript)   # a finished turn: a numbered line and the word Enter, with the composer beneath
    printf '› 1. Which key confirms?\n\n• Press Enter.\n\n›\n\n  ? for shortcuts\n'; st idle ;;
  silent) ;;
  codex_dialog) printf '  Trust this folder?\n\n› 1. Trust and continue\n  2. Open restricted\n\n  Press enter to continue\n' ;;
  codex_viewer)   # Codex 0.173.0's document viewer over the composer, while Codex reports idle
    printf '  report.md   brief.md\n\n  # Report\n\n  Done.\n\n›\n\n  ↑/↓ read · f3 find · Tab link · ^x [ select …\n'; st idle ;;
  codex_viewer_hint)   # the viewer footer beside a passive hint (synthetic): the viewer still wins
    printf '  report.md\n\n  Done.\n\n›\n\n  ? for shortcuts   ↑/↓ read · f3 find · Tab link · Esc close\n'; st idle ;;
  codex_draft)    # a person's unsent draft in Codex's composer: no passive hint, while Codex reports idle
    printf '\n› half-typed note\n\n  100%% context left\n'; st idle ;;
esac
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$dir/received"
  case $line in
    "/mcp verbose")
      stop_anim
      case ${FAKE_MCP:-} in
        ok) draw_mcp_list ok ;;
        no_tui) draw_mcp_list no_tui ;;
        open_turn) st working ;;
      esac ;;
    y)
      if [ "$midturn" = 1 ]; then
        midturn=0; st working; sleep 0.3; echo "report after dialog" > "$FAKE_REPORT"; st done
      else
        st idle
      fi ;;
    work) st working; sleep 0.5; echo "report" > "$FAKE_REPORT"; st done ;;
    fast) st working; echo "report" > "$FAKE_REPORT"; st done ;;
    late) sleep 12; st working; sleep 0.5; echo "report" > "$FAKE_REPORT"; st done ;;
    blockonly) echo "Run this command? y/n"; st blocked permission ;;   # a dialog, never working
    reportonly) echo "report" > "$FAKE_REPORT" ;;                        # a report, no status change
    noreport) st working; sleep 0.5; st done ;;
    dirreport) st working; rm -rf "$FAKE_REPORT"; mkdir -p "$FAKE_REPORT"; echo x > "$FAKE_REPORT/scratch"; sleep 0.3; st done ;;
    quit) exit 0 ;;
    pause) st working; sleep 0.5; st done; sleep 2; st working; sleep 0.5; echo "report" > "$FAKE_REPORT"; st done ;;
    bgtask) st working; sleep 0.3; st done; echo "1 task(s) · /tasks"; sleep 3; st working; sleep 0.3; echo "report" > "$FAKE_REPORT"; st done ;;
    hold) st working ;;
    block) st working; sleep 0.3; echo "Run this command? y/n"; midturn=1; st blocked permission ;;
    spawn) setsid sleep 300 < /dev/null > /dev/null 2>&1 & echo $! > "$dir/child" ;;
  esac
  case ${FAKE_START:-idle} in codex_viewer|codex_viewer_hint|codex_draft) ;; *) composer ;; esac
done
'''


def proc_alive(pid: int) -> bool:
    """Return True if pid exists and is not a zombie."""
    stat = Path(f'/proc/{pid}/stat')
    if not stat.exists():
        return False
    try:
        text = stat.read_text()
    except OSError:
        return False
    rparen = text.rfind(')')
    if rparen < 0:
        return False
    fields = text[rparen + 2:].split()
    return bool(fields) and fields[0] != 'Z'


def proc_start(pid: int):
    """Return process start time (field 22 of /proc/pid/stat) or None."""
    stat = Path(f'/proc/{pid}/stat')
    try:
        text = stat.read_text()
    except OSError:
        return None
    rparen = text.rfind(')')
    if rparen < 0:
        return None
    fields = text[rparen + 2:].split()
    return fields[19] if len(fields) > 19 else None


def pgid_alive(pgid: int) -> bool:
    """Return True if any non-zombie process belongs to pgid."""
    res = subprocess.run(['pgrep', '-g', str(pgid)], capture_output=True, text=True)
    if res.returncode != 0:
        return False
    return any(proc_alive(int(p)) for p in res.stdout.split() if p.isdigit())


class HcWorkerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Short path under /tmp so HERDR_APP_HOME/herdr-app.sock stays well under 100 bytes.
        cls.tmp = Path(tempfile.mkdtemp(prefix='hcw-'))
        cls.session = f'hcw-test-{os.getpid()}'
        env = os.environ.copy()
        for k in ('HC_TERMINAL_ID', 'HC_SCOPE', 'HC_TERMINAL_SOCKET', 'HC_SOCKET', 'HERDR_ENV', 'HERDR_PANE_ID'):
            env.pop(k, None)
        env['HC_SESSION'] = cls.session
        for name, sub in (
            ('XDG_STATE_HOME', 'st'),
            ('XDG_CONFIG_HOME', 'cf'),
            ('XDG_DATA_HOME', 'da'),
            ('XDG_CACHE_HOME', 'ca'),
            ('HERDR_APP_HOME', 'ap'),
        ):
            p = cls.tmp / sub
            p.mkdir(parents=True, exist_ok=True)
            env[name] = str(p)
        cls.base_env = env
        cls.runs_dir = cls.tmp / 'runs'
        cls.runs_dir.mkdir()
        cls.run_seq = 0
        cls.extra_terminals = []

    @classmethod
    def tearDownClass(cls):
        try:
            subprocess.run(
                ['hc', 'server', 'stop'],
                env=cls.base_env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=15,
            )
        finally:
            shutil.rmtree(cls.tmp, ignore_errors=True)

    def hc(self, *args, check=True):
        res = subprocess.run(['hc', *args], env=self.base_env, capture_output=True, text=True, timeout=20)
        if check and res.returncode != 0:
            self.fail(f'hc {" ".join(args)} failed (rc={res.returncode}): stdout={res.stdout!r} stderr={res.stderr!r}')
        return res

    def hc_json(self, *args):
        res = self.hc(*args)
        return json.loads(res.stdout)

    def start_fake_terminal(self, name, labels=None):
        cmd = ['run', '--bg', '--json', '--no-parent', '--no-notify', '--name', name, '--cwd', str(self.tmp)]
        for k, v in (labels or {}).items():
            cmd.extend(['--label', f'{k}={v}'])
        cmd.extend(['--', 'bash', '-c', 'sleep 300'])
        info = self.hc_json(*cmd)
        addr = info['address']
        self.addCleanup(self.cleanup_terminal, addr)
        return addr

    def cleanup_terminal(self, addr):
        subprocess.run(['hc', 'kill', '--json', addr], env=self.base_env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(['hc', 'rm', '--json', addr], env=self.base_env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def make_run(self, suffix):
        type(self).run_seq += 1
        d = self.runs_dir / f'2026-12-02-{suffix}-{self.run_seq}'
        d.mkdir(parents=True)
        return d

    def write_cmd(self, run_dir, name, body):
        p = run_dir / f'{name}.cmd'
        p.write_text(body)
        return p

    def run_script(self, *args, conductor=None, timeout=30, env_extra=None):
        env = self.base_env.copy()
        if conductor is not None:
            env['HC_TERMINAL_ID'] = conductor
        if env_extra:
            env.update(env_extra)
        res = subprocess.run([str(SCRIPT), *args], env=env, capture_output=True, text=True, timeout=timeout)
        self.assertEqual(res.stderr, '', f'unexpected stderr for {args}: {res.stderr!r}')
        lines = [ln for ln in res.stdout.splitlines() if ln.strip()]
        self.assertEqual(len(lines), 1, f'expected one JSON line for {args}, got stdout={res.stdout!r}')
        data = json.loads(lines[0])
        self.assertEqual(data.get('ok'), res.returncode == 0, f'ok mismatch: rc={res.returncode} data={data}')
        return res.returncode, data

    def make_hc_wrapper(self, run_dir, name, body):
        bin_dir = run_dir / f'bin-{name}'
        bin_dir.mkdir(exist_ok=True)
        real_hc = shutil.which('hc')
        wrapper = bin_dir / 'hc'
        wrapper.write_text(f'#!/usr/bin/env bash\nREAL_HC={real_hc!r}\n{body}')
        wrapper.chmod(0o755)
        return {'PATH': f'{bin_dir}:{self.base_env["PATH"]}'}

    def start_agent(self, run_dir, cond, wid, kind='claude', fake_start='idle', extra=(), args_lines=('--model', 'fake')):
        """start a mode B worker whose program is the fake agent; returns (rc, data, fake_dir, report)."""
        fakebin = run_dir / 'fakebin'
        if not fakebin.exists():
            fakebin.mkdir()
            for name in ('claude', 'codex', 'pi', 'agy'):
                p = fakebin / name
                p.write_text(FAKE_AGENT)
                p.chmod(0o755)
        fake_dir = run_dir / f'fake-{wid}'
        fake_dir.mkdir()
        report = run_dir / 'out' / wid / 'report.md'
        args_file = run_dir / f'{wid}.args'
        args_file.write_text(''.join(f'{a}\n' for a in args_lines))
        rc, data = self.run_script(
            'start', '--run', str(run_dir), '--id', wid, '--label', f'{wid} {kind}', '--cwd', str(run_dir),
            '--kind', kind, '--args-file', str(args_file), '--report', str(report),
            # The fake programs come first on the agent's PATH, so no real agent can start.
            '--env', f'PATH={fakebin}:{self.base_env["PATH"]}',
            '--env', f'FAKE_DIR={fake_dir}', '--env', f'FAKE_REPORT={report}', '--env', f'FAKE_START={fake_start}',
            *extra, conductor=cond, timeout=60,
        )
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)
        return rc, data, fake_dir, report

    def prompt(self, run_dir, cond, wid, text, *extra, timeout=60):
        f = run_dir / f'{wid}.prompt'
        f.write_text(text + '\n')
        return self.run_script('prompt', '--run', str(run_dir), '--id', wid, '--text-file', str(f), *extra,
                               conductor=cond, timeout=timeout)

    def worker(self, run_dir, wid):
        reg = json.loads((run_dir / 'workers.json').read_text())
        return next(w for w in reg['workers'] if w['id'] == wid)

    def spawn_script(self, *args, conductor=None, env_extra=None):
        env = self.base_env.copy()
        if conductor is not None:
            env['HC_TERMINAL_ID'] = conductor
        if env_extra:
            env.update(env_extra)
        return subprocess.Popen([str(SCRIPT), *args], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def finish_script(self, proc, timeout=60):
        out, err = proc.communicate(timeout=timeout)
        self.assertEqual(err, '', f'unexpected stderr: {err!r}')
        lines = [ln for ln in out.splitlines() if ln.strip()]
        self.assertEqual(len(lines), 1, f'expected one JSON line, got stdout={out!r}')
        data = json.loads(lines[0])
        self.assertEqual(data.get('ok'), proc.returncode == 0, data)
        return proc.returncode, data

    def park_wrapper(self, run_dir, name, verb):
        """An hc that holds the first VERB call while <run>/<name>.park exists; returns (env, park, parked)."""
        park, parked = run_dir / f'{name}.park', run_dir / f'{name}.parked'
        park.touch()
        env = self.make_hc_wrapper(
            run_dir, name,
            f'if [ "${{1:-}}" = {verb} ] && [ -e {shlex.quote(str(park))} ]; then\n'
            f'  : > {shlex.quote(str(parked))}\n'
            f'  while [ -e {shlex.quote(str(park))} ]; do sleep 0.1; done\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n')
        return env, park, parked

    def wait_file(self, path, timeout=30):
        end = time.monotonic() + timeout
        while time.monotonic() < end and not path.exists():
            time.sleep(0.1)
        return path.exists()

    def test_01_no_terminal(self):
        rc, data = self.run_script('status', '--run', str(self.tmp), conductor=None)
        self.assertEqual(rc, 2)
        self.assertEqual(data['error']['code'], 'not_in_hc')
        self.assertIn('dispatch with background Bash instead', data['error']['message'])

    def test_02_first_launch_conductor_in_space(self):
        cond = self.start_fake_terminal('cond-sp', {'herdr.space': 'sp-alpha'})
        run_dir = self.make_run('inspace')
        run_real = str(run_dir.resolve())
        run_tag = hashlib.sha1(run_real.encode()).hexdigest()[:4]
        expected_space = f'orch-{run_tag}'
        cmd = self.write_cmd(run_dir, 'w1', 'echo started; sleep 60\n')

        rc, data = self.run_script(
            'launch',
            '--run', str(run_dir),
            '--id', 'T1-1',
            '--label', 'T1 claude high',
            '--cwd', str(run_dir),
            '--harness', 'claude',
            '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertEqual(data['space'], expected_space)
        self.assertEqual(data['tab_id'], f'orch-{run_tag}-T1-1')
        self.assertIs(data['tab_named'], False)
        self.assertEqual(data['state'], 'running')
        self.assertIs(data['reported'], True)
        self.assertNotIn('token', data)
        self.assertNotIn('hc_scope', data)

        pane = data['pane_id']
        tpid = data['terminal_pid']
        self.assertIsInstance(tpid, int)

        # Worker terminal carries run labels and the run's own space, not the conductor's.
        term = self.hc_json('get', '--json', pane)
        self.assertEqual(term['state'], 'live')
        self.assertEqual(term['pid'], tpid)
        self.assertEqual(term['labels'].get('orch.run'), run_tag)
        self.assertEqual(term['labels'].get('orch.id'), 'T1-1')
        self.assertEqual(term['labels'].get('herdr.space'), expected_space)
        self.assertEqual(term['labels'].get('herdr.tab'), f'orch-{run_tag}-T1-1')
        self.assertEqual(term['status']['state'], 'working')
        self.assertEqual(term['status']['app'], 'claude-code')
        self.assertEqual(term['status']['msg'], 'T1 claude high')

        # Conductor stayed in its own space and got pinned.
        cond_term = self.hc_json('get', '--json', cond)
        self.assertEqual(cond_term['labels'].get('herdr.space'), 'sp-alpha')
        self.assertEqual(cond_term['labels'].get('herdr.pinned'), '1')

        # Registry recorded the run's own space, conductor, and worker.
        reg = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual(reg['run'], run_real)
        self.assertEqual(reg['space'], expected_space)
        self.assertIs(reg['space_new'], True)
        self.assertEqual(reg['space_label'], 'run inspace')
        self.assertIs(reg['space_named'], False)
        self.assertEqual(reg['conductor'], cond)
        self.assertEqual(len(reg['workers']), 1)
        self.assertIs(reg['workers'][0]['tab_named'], False)

        # status reports hc live fields + supervisor_alive + pane_present.
        rc, st = self.run_script('status', '--run', str(run_dir), conductor=cond)
        self.assertEqual(rc, 0)
        self.assertEqual(st['space'], expected_space)
        self.assertIs(st['space_new'], True)
        self.assertEqual(st['space_label'], 'run inspace')
        self.assertIs(st['space_named'], False)
        self.assertEqual(st['conductor'], cond)
        w = st['workers'][0]
        self.assertIs(w['live']['pane_present'], True)
        self.assertIs(w['live']['supervisor_alive'], True)
        self.assertEqual(w['live']['state'], 'live')
        self.assertEqual(w['live']['pid'], tpid)
        self.assertEqual(w['live']['status']['state'], 'working')
        self.assertIsNone(w['live']['exit_code'])

    def test_03_first_launch_without_space_and_reuse_from_other_conductor(self):
        cond1 = self.start_fake_terminal('cond-nosp')
        cond2 = self.start_fake_terminal('cond-other', {'herdr.space': 'sp-other'})
        run_dir = self.make_run('nospace')
        run_real = str(run_dir.resolve())
        run_tag = hashlib.sha1(run_real.encode()).hexdigest()[:4]
        expected_space = f'orch-{run_tag}'
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')

        rc1, w1 = self.run_script(
            'launch',
            '--run', str(run_dir),
            '--id', 'T2-1',
            '--label', 'T2 codex high',
            '--cwd', str(run_dir),
            '--harness', 'codex',
            '--cmd-file', str(cmd),
            conductor=cond1,
        )
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond1)
        self.assertEqual(rc1, 0)
        self.assertEqual(w1['space'], expected_space)
        self.assertEqual(self.hc_json('get', '--json', w1['pane_id'])['labels'].get('herdr.space'), expected_space)
        self.assertEqual(self.hc_json('get', '--json', cond1)['labels'].get('herdr.pinned'), '1')

        # Second launch from a different conductor address reuses the recorded space.
        rc2, w2 = self.run_script(
            'launch',
            '--run', str(run_dir),
            '--id', 'T2-2',
            '--label', 'T2b agy high',
            '--cwd', str(run_dir),
            '--harness', 'agy',
            '--cmd-file', str(cmd),
            conductor=cond2,
        )
        self.assertEqual(rc2, 0)
        self.assertEqual(w2['space'], expected_space)
        self.assertEqual(self.hc_json('get', '--json', w2['pane_id'])['labels'].get('herdr.space'), expected_space)

        reg = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual(reg['space'], expected_space)
        self.assertEqual(reg['conductor'], cond1)
        self.assertNotIn('herdr.pinned', self.hc_json('get', '--json', cond2)['labels'])

    def test_04_runner_reports_done_error_and_plain(self):
        cond = self.start_fake_terminal('cond-rep', {'herdr.space': 'sp-rep'})
        run_dir = self.make_run('reports')
        env_dump = run_dir / 'worker-env.txt'
        cmd_ok = self.write_cmd(
            run_dir,
            'ok',
            f'printf "tid=%s\\nscope=%s\\n" "${{HC_TERMINAL_ID:-}}" "${{HC_SCOPE:-}}" > {env_dump}\nexit 0\n',
        )
        cmd_err = self.write_cmd(run_dir, 'err', 'echo failing >&2\nexit 3\n')
        cmd_plain = self.write_cmd(run_dir, 'plain', 'exit 0\n')

        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        # Exit 0 -> done, app=codex, HC_TERMINAL_ID unset, HC_SCOPE kept.
        rc, w_ok = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'R1-1', '--label', 'R1 codex',
            '--cwd', str(run_dir), '--harness', 'codex', '--cmd-file', str(cmd_ok),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        rc, waited = self.run_script('wait', '--run', str(run_dir), '--id', 'R1-1', '--timeout', '15000', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertEqual(waited['state'], 'finished')
        self.assertEqual(waited['exit_code'], 0)

        term_ok = self.hc_json('get', '--json', w_ok['pane_id'])
        self.assertEqual(term_ok['state'], 'live')
        self.assertEqual(term_ok['status']['state'], 'done')
        self.assertEqual(term_ok['status']['app'], 'codex')
        self.assertEqual(term_ok['status']['msg'], 'R1 codex: exit 0')

        env_lines = dict(ln.split('=', 1) for ln in env_dump.read_text().splitlines())
        self.assertEqual(env_lines['tid'], '')
        self.assertNotEqual(env_lines['scope'], '')

        # Exit 3 -> error, app=antigravity.
        rc, w_err = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'R2-1', '--label', 'R2 agy',
            '--cwd', str(run_dir), '--harness', 'agy', '--cmd-file', str(cmd_err),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        rc, waited = self.run_script('wait', '--run', str(run_dir), '--id', 'R2-1', '--timeout', '15000', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertEqual(waited['state'], 'finished')
        self.assertEqual(waited['exit_code'], 3)

        term_err = self.hc_json('get', '--json', w_err['pane_id'])
        self.assertEqual(term_err['state'], 'live')
        self.assertEqual(term_err['status']['state'], 'error')
        self.assertEqual(term_err['status']['app'], 'antigravity')
        self.assertEqual(term_err['status']['msg'], 'R2 agy: exit 3')

        # Plain harness leaves app out.
        rc, w_plain = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'R3-1', '--label', 'R3 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd_plain),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        rc, waited = self.run_script('wait', '--run', str(run_dir), '--id', 'R3-1', '--timeout', '15000', conductor=cond)
        self.assertEqual(rc, 0)
        term_plain = self.hc_json('get', '--json', w_plain['pane_id'])
        self.assertEqual(term_plain['state'], 'live')
        self.assertEqual(term_plain['status']['state'], 'done')
        self.assertNotIn('app', term_plain['status'])
        self.assertEqual(term_plain['status']['msg'], 'R3 plain: exit 0')

    def test_05_state_blocked_then_working(self):
        cond = self.start_fake_terminal('cond-st', {'herdr.space': 'sp-st'})
        run_dir = self.make_run('state')
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        rc, w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'S1-1', '--label', 'S1 deepseek',
            '--cwd', str(run_dir), '--harness', 'deepseek', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        pane = w['pane_id']

        rc, res = self.run_script(
            'state', '--run', str(run_dir), '--id', 'S1-1', '--state', 'blocked', '--message', '7',
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        self.assertEqual(res['shown']['state'], 'blocked')
        self.assertEqual(res['shown']['message'], '7')
        term = self.hc_json('get', '--json', pane)
        self.assertEqual(term['status']['state'], 'blocked')
        self.assertEqual(term['status']['kind'], 'question')
        self.assertEqual(term['status']['app'], 'claude-code')
        self.assertEqual(term['status']['msg'], '7')

        rc, res = self.run_script(
            'state', '--run', str(run_dir), '--id', 'S1-1', '--state', 'working',
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        self.assertEqual(res['shown']['state'], 'working')
        term = self.hc_json('get', '--json', pane)
        self.assertEqual(term['status']['state'], 'working')
        self.assertEqual(term['status']['app'], 'claude-code')

    def test_06_close_stops_group_detached_child_and_removes_terminal(self):
        cond = self.start_fake_terminal('cond-cl', {'herdr.space': 'sp-cl'})
        run_dir = self.make_run('close')
        det_file = run_dir / 'detached.pid'
        cmd = self.write_cmd(
            run_dir,
            'w',
            f'setsid bash -c \'echo $$ > "{det_file}"; exec sleep 120\' </dev/null >/dev/null 2>&1 &\nsleep 120\n',
        )

        rc, w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'C1-1', '--label', 'C1 claude',
            '--cwd', str(run_dir), '--harness', 'claude', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        pane = w['pane_id']
        pgid = w['pgid']

        # Wait for detached child to write its pid.
        deadline = time.monotonic() + 5.0
        while not (det_file.exists() and det_file.read_text().strip()) and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertTrue(det_file.exists() and det_file.read_text().strip(), 'detached child did not start')
        det_pid = int(det_file.read_text().strip())
        det_start = proc_start(det_pid)
        self.addCleanup(
            lambda: os.kill(det_pid, 9) if det_start and proc_start(det_pid) == det_start and proc_alive(det_pid) else None
        )
        self.assertTrue(pgid_alive(pgid))
        self.assertTrue(proc_alive(det_pid))

        # Start a concurrent wait before close so we verify wait exits 4 on close.
        wait_env = self.base_env.copy()
        wait_env['HC_TERMINAL_ID'] = cond
        wait_proc = subprocess.Popen(
            [str(SCRIPT), 'wait', '--run', str(run_dir), '--id', 'C1-1', '--timeout', '30000'],
            env=wait_env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        time.sleep(0.3)

        rc, closed = self.run_script('close', '--run', str(run_dir), '--id', 'C1-1', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertEqual(closed['state'], 'closed')
        self.assertIs(closed['pane_closed'], True)
        self.assertFalse(pgid_alive(pgid))
        self.assertFalse(proc_alive(det_pid))

        # Terminal was removed.
        get_res = self.hc('get', '--json', pane, check=False)
        self.assertEqual(get_res.returncode, 3)

        # The wait running across close exits 4.
        w_out, w_err = wait_proc.communicate(timeout=15)
        self.assertEqual(w_err, '')
        self.assertEqual(wait_proc.returncode, 4)
        w_data = json.loads(w_out.strip())
        self.assertIs(w_data['ok'], False)

        # A fresh wait on an already-closed worker exits 64 (herdr-worker.sh contract).
        rc_after, after = self.run_script('wait', '--run', str(run_dir), '--id', 'C1-1', conductor=cond)
        self.assertEqual(rc_after, 64)
        self.assertEqual(after['error']['code'], 'closed')

        # Conductor terminal was untouched.
        self.assertEqual(self.hc_json('get', '--json', cond)['state'], 'live')

    def test_07_close_refuses_foreign_pid_or_missing_run_label(self):
        cond = self.start_fake_terminal('cond-own', {'herdr.space': 'sp-own'})
        run_dir = self.make_run('ownership')
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')

        # Case A: orch.run label removed from the terminal at pane_id.
        rc, w1 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'O1-1', '--label', 'O1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        pane1, pid1 = w1['pane_id'], w1['terminal_pid']
        self.addCleanup(self.cleanup_terminal, pane1)
        self.hc('label', '--json', pane1, 'orch.run=')

        rc, cl1 = self.run_script('close', '--run', str(run_dir), '--id', 'O1-1', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertIs(cl1['pane_closed'], False)
        t1 = self.hc_json('get', '--json', pane1)
        self.assertEqual(t1['state'], 'live')
        self.assertEqual(t1['pid'], pid1)

        # Case B: terminal at pane_id has another pid (kept-terminal recovery mismatch).
        rc, w2 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'O2-1', '--label', 'O2 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        pane2, pid2 = w2['pane_id'], w2['terminal_pid']
        self.addCleanup(self.cleanup_terminal, pane2)

        reg_path = run_dir / 'workers.json'
        reg = json.loads(reg_path.read_text())
        for entry in reg['workers']:
            if entry['id'] == 'O2-1':
                entry['terminal_pid'] = pid2 + 1
        reg_path.write_text(json.dumps(reg))

        rc, cl2 = self.run_script('close', '--run', str(run_dir), '--id', 'O2-1', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertIs(cl2['pane_closed'], False)
        t2 = self.hc_json('get', '--json', pane2)
        self.assertEqual(t2['state'], 'live')
        self.assertEqual(t2['pid'], pid2)

    def test_08_hc_error_exit_code_in_detail(self):
        run_dir = self.make_run('hcerr')
        cmd = self.write_cmd(run_dir, 'w', 'exit 0\n')

        # Missing conductor makes hc get fail with real exit code 3 (not_found).
        rc, data = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'E1-1', '--label', 'E1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor='t9999',
        )
        self.assertEqual(rc, 1)
        self.assertEqual(data['error']['code'], 'hc_error')
        self.assertIn('exit 3', data['error']['message'])
        self.assertEqual(data['error']['detail']['exit_code'], 3)
        self.assertEqual(data['error']['detail']['error']['kind'], 'not_found')

        # status on a worker whose terminal was removed still succeeds (hlook catches exit 3).
        cond = self.start_fake_terminal('cond-hcerr', {'herdr.space': 'sp-hcerr'})
        rc, w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'E2-1', '--label', 'E2 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)
        self.assertEqual(rc, 0)
        self.cleanup_terminal(w['pane_id'])
        rc, st = self.run_script('status', '--run', str(run_dir), '--id', 'E2-1', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertIs(st['workers'][0]['live']['pane_present'], False)

    def test_09_log_osc_stripped_keeps_raw_log_and_tab_done(self):
        cond = self.start_fake_terminal('cond-osc', {'herdr.space': 'sp-osc'})
        run_dir = self.make_run('osc')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)
        cmd = self.write_cmd(
            run_dir,
            'osc',
            r"printf 'before\033]7501;state=blocked:kind=question:msg=ZmFrZQ==\033\\after\n'" '\n'
            r"printf 'bell\033]7501;state=error\007tail\n'" '\n'
            'sleep 0.8\n'
            'exit 0\n',
        )

        rc, w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'OSC1-1', '--label', 'OSC1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        pane = w['pane_id']

        # Poll while running to verify the tab never flips to blocked or error.
        seen_states = set()
        for _ in range(6):
            st = self.hc_json('get', '--json', pane)['status']
            if st:
                seen_states.add(st['state'])
            time.sleep(0.1)
        self.assertNotIn('blocked', seen_states)
        self.assertNotIn('error', seen_states)

        rc, waited = self.run_script('wait', '--run', str(run_dir), '--id', 'OSC1-1', '--timeout', '15000', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertEqual(waited['exit_code'], 0)

        term = self.hc_json('get', '--json', pane)
        self.assertEqual(term['state'], 'live')
        self.assertEqual(term['status']['state'], 'done')
        self.assertEqual(term['status']['msg'], 'OSC1 plain: exit 0')

        # Raw log on disk keeps the original OSC bytes untouched.
        raw_log = Path(w['out_log']).read_bytes()
        self.assertIn(b'\x1b]7501;state=blocked:kind=question:msg=ZmFrZQ==\x1b\\', raw_log)
        self.assertIn(b'\x1b]7501;state=error\x07', raw_log)

    def test_10_state_fails_state_not_shown_when_unconfirmed(self):
        cond = self.start_fake_terminal('cond-sns', {'herdr.space': 'sp-sns'})
        run_dir = self.make_run('statens')
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        rc, w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'SN1-1', '--label', 'SN1 claude',
            '--cwd', str(run_dir), '--harness', 'claude', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        runner_pid = w['terminal_pid']
        runner_start = proc_start(runner_pid)

        rc, res = self.run_script(
            'state', '--run', str(run_dir), '--id', 'SN1-1', '--state', 'blocked', '--message', '7',
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        self.assertEqual(res['shown']['state'], 'blocked')

        # Freeze the runner so it stays live but cannot apply the next mark.
        def sig_runner(sig):
            if runner_start and proc_start(runner_pid) == runner_start:
                os.kill(runner_pid, sig)

        self.addCleanup(sig_runner, signal.SIGCONT)
        sig_runner(signal.SIGSTOP)
        try:
            rc, err = self.run_script(
                'state', '--run', str(run_dir), '--id', 'SN1-1', '--state', 'working', '--message', 'checking',
                conductor=cond,
            )
        finally:
            sig_runner(signal.SIGCONT)

        self.assertEqual(rc, 1)
        self.assertEqual(err['error']['code'], 'state_not_shown')

        reg = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual(reg['workers'][0]['shown']['state'], 'blocked')
        self.assertEqual(reg['workers'][0]['shown']['message'], '7')

    def test_11_other_session_rejected_before_hc_or_process_action(self):
        cond = self.start_fake_terminal('cond-sess', {'herdr.space': 'sp-sess'})
        run_dir = self.make_run('session')
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        rc, w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'SE1-1', '--label', 'SE1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0)
        reg = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual(reg['session'], self.session)

        reject_hc = self.make_hc_wrapper(
            run_dir,
            'reject-hc',
            'printf \'%s\\n\' \'{"error":{"kind":"unexpected","message":"hc must not be called"}}\' >&2\n'
            'exit 99\n',
        )
        other_env = {'HC_SESSION': f'{self.session}-other', **reject_hc}
        for argv in (
            ('status', '--run', str(run_dir)),
            ('close', '--run', str(run_dir), '--id', 'SE1-1'),
            ('close', '--run', str(run_dir), '--all'),
            ('launch', '--run', str(run_dir), '--id', 'SE1-2', '--label', 'SE2', '--cwd', str(run_dir),
             '--harness', 'plain', '--cmd-file', str(cmd)),
        ):
            with self.subTest(cmd=argv[0]):
                rc_o, data_o = self.run_script(*argv, conductor=cond, env_extra=other_env)
                self.assertEqual(rc_o, 64)
                self.assertEqual(data_o['error']['code'], 'other_session')

        # Original worker terminal and process group are completely untouched.
        self.assertEqual(self.hc_json('get', '--json', w['pane_id'])['state'], 'live')
        self.assertTrue(pgid_alive(w['pgid']))

    def test_12_close_all_continues_after_per_worker_hc_error(self):
        cond = self.start_fake_terminal('cond-ca', {'herdr.space': 'sp-ca'})
        run_dir = self.make_run('closeall')
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        rc1, w1 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'CA1-1', '--label', 'CA1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        rc2, w2 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'CA2-1', '--label', 'CA2 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc1, 0)
        self.assertEqual(rc2, 0)
        pane1, pane2 = w1['pane_id'], w2['pane_id']

        wrap_env = self.make_hc_wrapper(
            run_dir,
            'killfail',
            f'if [ "${{1:-}}" = kill ] && [ "${{3:-}}" = {pane1!r} ]; then\n'
            '  printf \'%s\\n\' \'{"error":{"kind":"transient","message":"injected kill error"}}\' >&2\n'
            '  exit 7\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n',
        )

        rc, res = self.run_script('close', '--run', str(run_dir), '--all', conductor=cond, env_extra=wrap_env)
        self.assertEqual(rc, 1)
        by_id = {item['id']: item for item in res['workers']}
        self.assertEqual(set(by_id), {'CA1-1', 'CA2-1'})
        self.assertEqual(by_id['CA1-1']['state'], 'closing')
        self.assertEqual(by_id['CA1-1']['error']['detail']['exit_code'], 7)
        self.assertEqual(by_id['CA2-1']['state'], 'closed')
        self.assertIs(by_id['CA2-1']['pane_closed'], True)
        self.assertEqual(self.hc('get', '--json', pane2, check=False).returncode, 3)

        # Retrying close --all with real hc closes CA1-1 cleanly.
        rc_retry, retry = self.run_script('close', '--run', str(run_dir), '--all', conductor=cond)
        self.assertEqual(rc_retry, 0)
        by_id = {item['id']: item for item in retry['workers']}
        self.assertEqual(by_id['CA1-1']['state'], 'closed')
        self.assertIs(by_id['CA1-1']['pane_closed'], True)
        self.assertIs(by_id['CA2-1']['already_closed'], True)
        self.assertEqual(self.hc('get', '--json', pane1, check=False).returncode, 3)

    def test_13_partial_launch_cleanup_and_bounded_startup_error(self):
        cond = self.start_fake_terminal('cond-pl', {'herdr.space': 'sp-pl'})
        run_dir = self.make_run('partial')
        run_tag = hashlib.sha1(str(run_dir.resolve()).encode()).hexdigest()[:4]
        expected_space = f'orch-{run_tag}'
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        # Case A: hc run creates the terminal, then exits 1 without printing an address.
        wrap_save_fail = self.make_hc_wrapper(
            run_dir,
            'savefail',
            'if [ "${1:-}" = run ]; then\n'
            '  "$REAL_HC" "$@" > /dev/null 2>&1 || true\n'
            '  printf \'%s\\n\' \'{"error":{"kind":"registry_save","message":"simulated save failure"}}\' >&2\n'
            '  exit 1\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n',
        )
        rc, err = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'PL1-1', '--label', 'PL1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
            env_extra=wrap_save_fail,
        )
        self.assertEqual(rc, 1)
        self.assertEqual(err['error']['code'], 'hc_error')

        reg = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual(reg['conductor'], cond)
        self.assertEqual(reg['session'], self.session)
        self.assertEqual(reg['space'], expected_space)
        self.assertIs(reg['space_new'], True)
        self.assertEqual(reg['space_label'], 'run partial')
        self.assertIs(reg['space_named'], False)
        self.assertEqual(self.hc_json('get', '--json', cond)['labels'].get('herdr.pinned'), '1')
        w0 = reg['workers'][0]
        self.assertEqual(w0['id'], 'PL1-1')
        self.assertEqual(w0['state'], 'closed')
        self.assertTrue(w0.get('error'))
        # Orphaned terminal created by hc run was found by agent_name, killed and removed.
        self.assertEqual(self.hc('get', '--json', w0['agent_name'], check=False).returncode, 3)

        # Retry with next attempt reuses the recorded space.
        rc2, w2 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'PL1-2', '--label', 'PL1 retry',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc2, 0)
        self.assertEqual(w2['space'], reg['space'])

        # Case B: runner fails to write .started -> bounded structured startup error with supervisor_log, no screen/token.
        wrap_no_start = self.make_hc_wrapper(
            run_dir,
            'nostart',
            'if [ "${1:-}" = run ]; then\n'
            '  args=()\n'
            '  while [ $# -gt 0 ]; do\n'
            '    if [ "$1" = "--" ]; then args+=("--" "bash" "-c" "echo SECRET_SCREEN_LINE; sleep 60"); break; fi\n'
            '    args+=("$1"); shift\n'
            '  done\n'
            '  exec "$REAL_HC" "${args[@]}"\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n',
        )
        rc3, err3 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'PL2-1', '--label', 'PL2 nostart',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
            env_extra=wrap_no_start,
            timeout=35,
        )
        self.assertEqual(rc3, 1)
        self.assertEqual(err3['error']['code'], 'runner_not_started')
        detail = err3['error']['detail']
        self.assertIsInstance(detail, dict)
        self.assertEqual(detail['supervisor_log'], str((run_dir / 'out' / 'PL2-1.sup.log').resolve()))
        self.assertNotIn('screen', detail)
        reg_after = json.loads((run_dir / 'workers.json').read_text())
        pl2 = next(x for x in reg_after['workers'] if x['id'] == 'PL2-1')
        err_text = json.dumps(err3)
        self.assertNotIn('SECRET_SCREEN_LINE', err_text)
        self.assertNotIn(pl2['token'], err_text)
        self.assertEqual(pl2['state'], 'closed')
        self.assertEqual(self.hc('get', '--json', pl2['agent_name'], check=False).returncode, 3)

    def test_14_case_insensitive_duplicate_id_refused(self):
        cond = self.start_fake_terminal('cond-dup', {'herdr.space': 'sp-dup'})
        run_dir = self.make_run('caseid')
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        rc1, w1 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'T1-1', '--label', 'T1 upper',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc1, 0)

        rc2, err = self.run_script(
            'launch', '--run', str(run_dir), '--id', 't1-1', '--label', 'T1 lower',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc2, 64)
        self.assertEqual(err['error']['code'], 'duplicate_id')

        # First worker is completely untouched.
        t1 = self.hc_json('get', '--json', w1['pane_id'])
        self.assertEqual(t1['state'], 'live')
        self.assertEqual(t1['pid'], w1['terminal_pid'])
        reg = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual([w['id'] for w in reg['workers']], ['T1-1'])

    def test_15_cleanup_lookup_error_leaves_closing_and_skips_sweep(self):
        cond = self.start_fake_terminal('cond-lke', {'herdr.space': 'sp-lke'})
        run_dir = self.make_run('lookuperr')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')

        # Case A: partial launch where cleanup's hc get fails with a non-not_found error.
        wrap_launch_lke = self.make_hc_wrapper(
            run_dir,
            'launch-lke',
            f'if [ "${{1:-}}" = run ]; then\n'
            '  "$REAL_HC" "$@" > /dev/null 2>&1 || true\n'
            '  printf \'%s\\n\' \'{"error":{"kind":"registry_save","message":"simulated save failure"}}\' >&2\n'
            '  exit 1\n'
            'fi\n'
            f'if [ "${{1:-}}" = get ] && [ "${{3:-}}" != {cond!r} ]; then\n'
            '  printf \'%s\\n\' \'{"error":{"kind":"io","message":"injected lookup error"}}\' >&2\n'
            '  exit 8\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n',
        )
        rc, err = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'CL1-1', '--label', 'CL1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
            env_extra=wrap_launch_lke,
        )
        self.assertEqual(rc, 1)
        reg = json.loads((run_dir / 'workers.json').read_text())
        w1 = reg['workers'][0]
        self.assertEqual(w1['state'], 'closing')
        self.assertEqual(self.hc_json('get', '--json', w1['agent_name'])['state'], 'live')

        # Retrying close with real hc cleans up the terminal and closes CL1-1.
        rc_c1, cl1 = self.run_script('close', '--run', str(run_dir), '--id', 'CL1-1', conductor=cond)
        self.assertEqual(rc_c1, 0)
        self.assertEqual(cl1['state'], 'closed')
        self.assertIs(cl1['pane_closed'], True)
        self.assertEqual(self.hc('get', '--json', w1['agent_name'], check=False).returncode, 3)

        # Case B: close on a live worker with detached child when hc get fails with a lookup error.
        det_file = run_dir / 'det-lke.pid'
        cmd_det = self.write_cmd(
            run_dir,
            'wdet',
            f'setsid bash -c \'echo $$ > "{det_file}"; exec sleep 120\' </dev/null >/dev/null 2>&1 &\nsleep 120\n',
        )
        rc2, w2 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'CL2-1', '--label', 'CL2 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd_det),
            conductor=cond,
        )
        self.assertEqual(rc2, 0)
        pane2 = w2['pane_id']

        deadline = time.monotonic() + 5.0
        while not (det_file.exists() and det_file.read_text().strip()) and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertTrue(det_file.exists() and det_file.read_text().strip())
        det_pid = int(det_file.read_text().strip())
        det_start = proc_start(det_pid)
        self.addCleanup(
            lambda: os.kill(det_pid, 9) if det_start and proc_start(det_pid) == det_start and proc_alive(det_pid) else None
        )

        wrap_get_fail = self.make_hc_wrapper(
            run_dir,
            'getfail',
            f'if [ "${{1:-}}" = get ] && [ "${{3:-}}" = {pane2!r} ]; then\n'
            '  printf \'%s\\n\' \'{"error":{"kind":"io","message":"injected get error"}}\' >&2\n'
            '  exit 8\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n',
        )
        rc_fail, cl_fail = self.run_script(
            'close', '--run', str(run_dir), '--id', 'CL2-1', conductor=cond, env_extra=wrap_get_fail,
        )
        self.assertEqual(rc_fail, 1)
        self.assertEqual(cl_fail['state'], 'closing')
        self.assertEqual(cl_fail['error']['detail']['exit_code'], 8)
        # Terminal and detached child stay untouched because ownership could not be verified.
        self.assertEqual(self.hc_json('get', '--json', pane2)['state'], 'live')
        self.assertTrue(proc_alive(det_pid))

        # Retrying close with real hc stops the detached child, removes the terminal, and closes CL2-1.
        rc_ok, cl_ok = self.run_script('close', '--run', str(run_dir), '--id', 'CL2-1', conductor=cond)
        self.assertEqual(rc_ok, 0)
        self.assertEqual(cl_ok['state'], 'closed')
        self.assertIs(cl_ok['pane_closed'], True)
        self.assertFalse(proc_alive(det_pid))
        self.assertEqual(self.hc('get', '--json', pane2, check=False).returncode, 3)

    def test_16_pin_failure_does_not_fail_launch_and_retries(self):
        cond = self.start_fake_terminal('cond-pin', {'herdr.space': 'sp-pin'})
        run_dir = self.make_run('pinretry')
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        wrap_pin_fail = self.make_hc_wrapper(
            run_dir,
            'pinfail',
            'if [ "${1:-}" = label ]; then\n'
            '  printf \'%s\\n\' \'{"error":{"kind":"transient","message":"injected label error"}}\' >&2\n'
            '  exit 7\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n',
        )
        rc1, w1 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'P1-1', '--label', 'P1 first',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
            env_extra=wrap_pin_fail,
        )
        self.assertEqual(rc1, 0)
        self.assertEqual(w1['state'], 'running')
        reg1 = json.loads((run_dir / 'workers.json').read_text())
        self.assertIs(reg1['pinned'], False)
        self.assertNotIn('herdr.pinned', self.hc_json('get', '--json', cond)['labels'])

        # Next launch retries pinning the recorded conductor and marks pinned true.
        rc2, w2 = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'P1-2', '--label', 'P1 second',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc2, 0)
        self.assertEqual(w2['state'], 'running')
        reg2 = json.loads((run_dir / 'workers.json').read_text())
        self.assertIs(reg2['pinned'], True)
        self.assertEqual(self.hc_json('get', '--json', cond)['labels'].get('herdr.pinned'), '1')

    def test_17_start_ready_env_argv_and_status(self):
        cond = self.start_fake_terminal('cond-b17', {'herdr.space': 'sp-b17'})
        run_dir = self.make_run('bstart')
        run_tag = hashlib.sha1(str(run_dir.resolve()).encode()).hexdigest()[:4]
        expected_space = f'orch-{run_tag}'
        secret = 'hello world $HOME "q"'
        rc, data, fake_dir, report = self.start_agent(
            run_dir, cond, 'B1-1', extra=(f'--env=FAKE_VAR={secret}',),
            args_lines=('--model', 'a b', '', '$HOME', "it's"))
        self.assertEqual(rc, 0, data)
        self.assertEqual(data['state'], 'ready')
        self.assertEqual(data['agent_status'], 'idle')
        self.assertEqual(data['turn'], 0)
        self.assertIsNone(data['delivered'])
        self.assertIs(data['report_ready'], False)
        self.assertEqual(data['report'], str(report.resolve()))
        self.assertTrue(report.parent.is_dir())

        w = self.worker(run_dir, 'B1-1')
        self.assertEqual(w['mode'], 'B')
        self.assertEqual(w['space'], expected_space)
        term = self.hc_json('get', '--json', w['pane_id'])
        self.assertEqual(term['state'], 'live')
        self.assertEqual(term['pid'], w['terminal_pid'])
        self.assertEqual(term['labels'].get('orch.run'), run_tag)
        self.assertEqual(term['labels'].get('orch.id'), 'B1-1')
        self.assertEqual(term['labels'].get('herdr.space'), expected_space)
        self.assertEqual(term['labels'].get('herdr.tab'), f'orch-{run_tag}-B1-1')
        self.assertIsNone(term['parent'])
        self.assertEqual(term['status']['state'], 'idle')
        cond_term = self.hc_json('get', '--json', cond)
        self.assertEqual(cond_term['labels'].get('herdr.space'), 'sp-b17')
        self.assertEqual(cond_term['labels'].get('herdr.pinned'), '1')
        reg17 = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual(reg17['space'], expected_space)
        self.assertIs(reg17['space_new'], True)
        self.assertIs(reg17['space_named'], False)
        # --env values travel in the launcher file only: not on hc's command line.
        launcher = run_dir / 'out' / 'B1-1.launch.sh'
        self.assertEqual(term['argv'], ['bash', str(launcher.resolve())])
        self.assertEqual(launcher.stat().st_mode & 0o077, 0)
        # No --env name here is a secret name: the redaction data is the empty list.
        secrets = run_dir / 'out' / 'B1-1.secrets.json'
        self.assertEqual(json.loads(secrets.read_text()), [])
        self.assertEqual(secrets.stat().st_mode & 0o077, 0)

        # The agent got the variable as given, lost HC_TERMINAL_ID, kept HC_SCOPE, and got the args
        # file's lines as argv: one line one argument, empty lines skipped, nothing expanded.
        env = dict(ln.split('=', 1) for ln in (fake_dir / 'env').read_text().splitlines())
        self.assertEqual(env['var'], secret)
        self.assertEqual(env['hc_terminal_id'], 'unset')
        self.assertNotEqual(env['hc_scope'], 'unset')
        # The guard: a bare hc inside the worker would reach a throwaway core, not the conductor's.
        self.assertEqual(env['hc_session'], 'orch-worker-guard')
        self.assertEqual(env['hc_terminal_socket'], 'unset')
        self.assertEqual(env['hc_socket'], 'unset')
        argv = (fake_dir / 'argv').read_text().splitlines()
        self.assertEqual(Path(argv[0]).name, 'claude')
        self.assertEqual(argv[1:], ['--model', 'a b', '$HOME', "it's"])

        rc, st = self.run_script('status', '--run', str(run_dir), '--id', 'B1-1', conductor=cond)
        self.assertEqual(rc, 0)
        live = st['workers'][0]['live']
        self.assertIs(live['pane_present'], True)
        self.assertEqual(live['status']['state'], 'idle')
        self.assertIs(live['report_written_this_turn'], False)
        self.assertNotIn('hc_scope', st['workers'][0])

        # A bad --env item is refused without echoing it.
        rc, bad = self.run_script(
            'start', '--run', str(run_dir), '--id', 'B1-2', '--label', 'x', '--cwd', str(run_dir), '--kind', 'claude',
            '--args-file', str(run_dir / 'B1-1.args'), '--report', str(report), '--env', 'topsecretvalue', conductor=cond)
        self.assertEqual(rc, 64)
        self.assertNotIn('topsecretvalue', json.dumps(bad))
        rc, bad = self.run_script('start', '--run', str(run_dir), '--id', 'B1-2', '--bogus=topsecretvalue', conductor=cond)
        self.assertEqual(rc, 64)
        self.assertNotIn('topsecretvalue', json.dumps(bad))

        # hc's own variables can't be set: the scope is how close finds what an agent detached.
        for key in ('HC_SCOPE', 'HC_TERMINAL_ID', 'HC_TERMINAL_SOCKET', 'HC_SOCKET', 'HC_SESSION'):
            rc, res = self.run_script(
                'start', '--run', str(run_dir), '--id', 'B1-2', '--label', 'x', '--cwd', str(run_dir), '--kind', 'claude',
                '--args-file', str(run_dir / 'B1-1.args'), '--report', str(report), '--env', f'{key}=shared', conductor=cond)
            self.assertEqual((rc, res['error']['code']), (64, 'env_reserved'), res)
        reg = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual([w['id'] for w in reg['workers']], ['B1-1'])   # nothing was reserved

        # Codex gets --no-daemon ahead of its own arguments.
        rc, cx, cx_dir, _ = self.start_agent(run_dir, cond, 'B1-3', kind='codex', args_lines=('-m', 'fake'))
        self.assertEqual(rc, 0, cx)
        cx_argv = (cx_dir / 'argv').read_text().splitlines()
        self.assertEqual(Path(cx_argv[0]).name, 'codex')
        self.assertEqual(cx_argv[1:], ['--no-daemon', '-m', 'fake'])

    def test_18_start_at_dialog_keys_then_ready(self):
        cond = self.start_fake_terminal('cond-b18')
        run_dir = self.make_run('bdialog')
        long_key, short_key = 'sk-secret-0123456789', 'Zq7x'
        rc, data, _, _ = self.start_agent(run_dir, cond, 'B2-1', fake_start='blocked',
                                          extra=('--env', f'FAKE_API_KEY={long_key}', '--env', 'FAKE_MSG=1'))
        self.assertEqual(rc, 5, data)
        self.assertEqual(data['state'], 'blocked')
        self.assertEqual(data['agent_status'], 'blocked')
        self.assertIn('Do you trust this folder?', data['screen'])
        # The agent printed its secret on its screen: the result carries it redacted.
        self.assertIn('key in use: <redacted>', data['screen'])
        self.assertNotIn(long_key, json.dumps(data))
        secrets = run_dir / 'out' / 'B2-1.secrets.json'
        self.assertEqual(json.loads(secrets.read_text()), [long_key])
        self.assertEqual(secrets.stat().st_mode & 0o077, 0)

        # A second worker with another secret, 4 characters long, and a 4-character plain value:
        # a secret name decides, not the length.
        rc, d2, _, _ = self.start_agent(
            run_dir, cond, 'B2-2', fake_start='blocked',
            extra=('--env', f'FAKE_API_KEY={short_key}', '--env', 'FAKE_MODE=abcd', '--env', 'FAKE_MSG=1'))
        self.assertEqual(rc, 5, d2)
        self.assertIn('key in use: <redacted>', d2['screen'])
        self.assertIn('mode: abcd', d2['screen'])
        self.assertNotIn(short_key, d2['screen'])

        # status over all workers: each worker's own secret is redacted from its status message,
        # and hc's state, kind and app stay as hc reports them.
        rc, st = self.run_script('status', '--run', str(run_dir), conductor=cond)
        self.assertEqual(rc, 0, st)
        self.assertNotIn(long_key, json.dumps(st))
        for w in st['workers']:
            status = w['live']['status']
            self.assertEqual((status['state'], status['kind'], status['app']), ('blocked', 'permission', 'fake'), w)
            self.assertEqual(status['msg'], 'diag <redacted>', w)

        # Without its redaction data a worker's screens and free text are withheld whole.
        (run_dir / 'out' / 'B2-2.secrets.json').unlink()
        rc, st2 = self.run_script('status', '--run', str(run_dir), '--id', 'B2-2', conductor=cond)
        self.assertEqual(rc, 0, st2)
        self.assertEqual(st2['workers'][0]['live']['status']['msg'], '<withheld: redaction data missing>')
        self.assertEqual(st2['workers'][0]['live']['status']['state'], 'blocked')
        rc, r2 = self.run_script('ready', '--run', str(run_dir), '--id', 'B2-2', conductor=cond)
        self.assertEqual(rc, 5, r2)
        self.assertEqual(r2['screen'], '<withheld: redaction data missing>')

        rc, bad = self.run_script('keys', '--run', str(run_dir), '--id', 'B2-1', '--keys', 'bogus', conductor=cond)
        self.assertEqual(rc, 64)
        rc, keys = self.run_script('keys', '--run', str(run_dir), '--id', 'B2-1', '--keys', 'y enter', conductor=cond)
        self.assertEqual(rc, 0, keys)
        self.assertEqual(keys['keys'], 'y enter')

        rc, ready = self.run_script('ready', '--run', str(run_dir), '--id', 'B2-1', conductor=cond)
        self.assertEqual(rc, 0, ready)
        self.assertEqual(ready['state'], 'ready')
        self.assertEqual(ready['agent_status'], 'idle')

    def test_19_start_never_reports_and_codex_dialog_on_screen(self):
        cond = self.start_fake_terminal('cond-b19')
        run_dir = self.make_run('bsilent')
        rc, data, _, _ = self.start_agent(run_dir, cond, 'B3-1', fake_start='silent', extra=('--timeout', '2500'))
        self.assertEqual(rc, 3, data)
        self.assertEqual(data['state'], 'starting')
        self.assertEqual(data['agent_status'], 'unknown')
        self.assertIn('fake agent up', data['screen'])
        # It stays: a later ready looks again.
        self.assertEqual(self.hc_json('get', '--json', self.worker(run_dir, 'B3-1')['pane_id'])['state'], 'live')

        # Codex's trust dialog reports no status: the screen decides.
        rc, cx, _, _ = self.start_agent(run_dir, cond, 'B3-2', kind='codex', fake_start='codex_dialog')
        self.assertEqual(rc, 5, cx)
        self.assertEqual(cx['state'], 'blocked')
        self.assertIn('Trust this folder?', cx['screen'])
        rc, pr = self.prompt(run_dir, cond, 'B3-2', 'work')
        self.assertEqual(rc, 5, pr)
        self.assertIs(pr['delivered'], False)
        self.assertEqual(pr['turn'], 0)

        # A finished turn whose transcript shows a numbered line and "Press Enter." above the
        # composer is not a dialog: Codex is ready.
        rc, tr, _, _ = self.start_agent(run_dir, cond, 'B3-4', kind='codex', fake_start='codex_transcript')
        self.assertEqual(rc, 0, tr)
        self.assertEqual(tr['state'], 'ready')

        # A program that is not on the agent's PATH: the terminal ends at once, and start says gone.
        rc, nf, _, _ = self.start_agent(run_dir, cond, 'B3-3', kind='pi', extra=('--env', 'PATH=/nonexistent'))
        self.assertEqual(rc, 4, nf)
        self.assertEqual(nf['state'], 'gone')
        self.assertIn('not found', nf['screen'])

    def test_20_prompt_turns_report_and_dialog_mid_turn(self):
        cond = self.start_fake_terminal('cond-b20')
        run_dir = self.make_run('bturns')
        sid = '0a1b2c3d-1111-2222-3333-444455556666'
        rc, data, _, report = self.start_agent(
            run_dir, cond, 'B4-1', extra=('--env', 'FAKE_SESSION=claude', '--env', f'FAKE_SID={sid}'))
        self.assertEqual(rc, 0, data)
        self.assertEqual(data['session_id'], sid)   # from the agent's open tasks folder

        # First prompt: working, then done with the report written in the turn.
        rc, p1 = self.prompt(run_dir, cond, 'B4-1', 'work')
        self.assertEqual(rc, 0, p1)
        self.assertEqual(p1['state'], 'reported')
        self.assertEqual((p1['turn'], p1['report_turn']), (1, 1))
        self.assertIs(p1['delivered'], True)
        self.assertIs(p1['report_ready'], True)
        self.assertEqual(p1['agent_status'], 'done')
        self.assertTrue(report.read_text().startswith('report'))

        # A prompt that fails before any send says so, whatever the last turn held.
        empty = run_dir / 'empty.prompt'
        empty.write_text('')
        for text_file in (empty, run_dir / 'no-such.prompt'):
            rc, e = self.run_script('prompt', '--run', str(run_dir), '--id', 'B4-1', '--text-file', str(text_file), conductor=cond)
            self.assertEqual((rc, e['error']['code']), (64, 'usage'), e)
            self.assertIs(e['delivered'], False)
            self.assertIs(e['report_ready'], False)

        # A second prompt reaches an agent that reports done.
        rc, p2 = self.prompt(run_dir, cond, 'B4-1', 'work')
        self.assertEqual(rc, 0, p2)
        self.assertEqual((p2['turn'], p2['report_turn']), (2, 2))

        # Blocked mid-turn: 5 with delivered true; keys answer it and wait gets the turn's report.
        rc, p3 = self.prompt(run_dir, cond, 'B4-1', 'block')
        self.assertEqual(rc, 5, p3)
        self.assertIs(p3['delivered'], True)
        self.assertEqual(p3['turn'], 3)
        self.assertIn('Run this command?', p3['screen'])
        rc, _ = self.run_script('keys', '--run', str(run_dir), '--id', 'B4-1', '--keys', 'y enter', conductor=cond)
        self.assertEqual(rc, 0)
        rc, w3 = self.run_script('wait', '--run', str(run_dir), '--id', 'B4-1', conductor=cond, timeout=60)
        self.assertEqual(rc, 0, w3)
        self.assertEqual((w3['turn'], w3['report_turn']), (3, 3))
        self.assertEqual(report.read_text().strip(), 'report after dialog')

        # The agent exits. A prompt that can't reach the send says so, whatever the last turn held.
        pane = self.worker(run_dir, 'B4-1')['pane_id']
        self.hc('send', '--', pane, 'quit')
        for _ in range(50):
            if self.hc_json('get', '--json', pane)['state'] == 'finished':
                break
            time.sleep(0.1)
        for _ in range(2):   # the look that finds it gone, then the recorded gone
            rc, p4 = self.prompt(run_dir, cond, 'B4-1', 'work')
            self.assertEqual(rc, 4, p4)
            self.assertIs(p4['delivered'], False)
            self.assertIs(p4['report_ready'], False)
            self.assertEqual(p4['state'], 'gone')

    def test_21_turn_ends_without_report(self):
        cond = self.start_fake_terminal('cond-b21')
        run_dir = self.make_run('bnorep')
        rc, data, _, report = self.start_agent(run_dir, cond, 'B5-1')
        self.assertEqual(rc, 0, data)
        t0 = time.time()
        rc, p = self.prompt(run_dir, cond, 'B5-1', 'noreport', '--grace', '1500')
        self.assertEqual(rc, 6, p)
        self.assertGreaterEqual(time.time() - t0, 1.5)
        self.assertEqual(p['state'], 'settled')
        self.assertIs(p['delivered'], True)
        self.assertIs(p['report_ready'], False)
        self.assertIsNone(p['report_turn'])
        self.assertIn('noreport', p['screen'])
        self.assertFalse(report.exists())

        # A folder at the report's path is not a report.
        rc, p = self.prompt(run_dir, cond, 'B5-1', 'dirreport', '--grace', '1500')
        self.assertEqual(rc, 6, p)
        self.assertTrue(report.is_dir())
        # A symlink to a regular file is one, when the file it names is rewritten in the turn.
        shutil.rmtree(report)
        target = run_dir / 'real-report.md'
        target.write_text('old\n')
        report.symlink_to(target)
        rc, p = self.prompt(run_dir, cond, 'B5-1', 'work', '--grace', '1500')
        self.assertEqual(rc, 0, p)
        self.assertEqual((p['turn'], p['report_turn']), (3, 3))
        self.assertEqual(target.read_text().strip(), 'report')

    def test_22_turn_pauses_then_works_again_and_reports(self):
        cond = self.start_fake_terminal('cond-b22')
        run_dir = self.make_run('bpause')
        rc, data, _, report = self.start_agent(run_dir, cond, 'B6-1')
        self.assertEqual(rc, 0, data)
        # The agent ends its turn without the report, works again 2 s later and writes it.
        rc, p = self.prompt(run_dir, cond, 'B6-1', 'pause', '--grace', '8000')
        self.assertEqual(rc, 0, p)
        self.assertEqual(p['state'], 'reported')
        self.assertEqual((p['turn'], p['report_turn']), (1, 1))
        self.assertTrue(report.exists())
        # hc counted two turns for the one prompt.
        self.assertEqual(self.hc_json('get', '--json', self.worker(run_dir, 'B6-1')['pane_id'])['turn'], 2)

        # A background task in the footer holds the turn open whatever the grace, 0 included (3 s pause).
        rc, p = self.prompt(run_dir, cond, 'B6-1', 'bgtask', '--grace', '0')
        self.assertEqual(rc, 0, p)
        self.assertEqual((p['turn'], p['report_turn']), (2, 2))

    def test_23_prompt_refused_at_dialog_and_while_working(self):
        cond = self.start_fake_terminal('cond-b23')
        run_dir = self.make_run('brefuse')
        rc, data, _, _ = self.start_agent(run_dir, cond, 'B7-1', fake_start='blocked')
        self.assertEqual(rc, 5, data)
        rc, p = self.prompt(run_dir, cond, 'B7-1', 'work')
        self.assertEqual(rc, 5, p)
        self.assertIs(p['delivered'], False)
        self.assertEqual(p['turn'], 0)
        self.assertIn('Do you trust this folder?', p['screen'])
        self.assertNotIn('work', p['screen'])

        rc, data, _, report = self.start_agent(run_dir, cond, 'B7-2')
        self.assertEqual(rc, 0, data)
        rc, held = self.prompt(run_dir, cond, 'B7-2', 'hold', '--timeout', '2500')
        self.assertEqual(rc, 3, held)
        self.assertIs(held['delivered'], True)
        self.assertEqual(held['agent_status'], 'working')
        pane = self.worker(run_dir, 'B7-2')['pane_id']
        before = self.hc('read', pane).stdout
        # One open turn at a time: until wait resolves the delivered turn, a prompt is refused,
        # sends nothing, and leaves the turn, its hc counter and its report snapshot alone.
        w_before = self.worker(run_dir, 'B7-2')
        rc, p = self.prompt(run_dir, cond, 'B7-2', 'work')
        self.assertEqual(rc, 64, p)
        self.assertEqual(p['error']['code'], 'turn_open')
        self.assertIs(p['delivered'], False)
        self.assertIs(p['report_ready'], False)
        self.assertEqual(self.hc('read', pane).stdout, before)   # nothing was typed
        self.assertFalse(report.exists())
        w = self.worker(run_dir, 'B7-2')
        self.assertEqual((w['turn'], w['delivered'], w['state']), (1, True, 'working'))
        self.assertEqual((w['hc_turn'], w['report_snapshot']), (w_before['hc_turn'], w_before['report_snapshot']))
        rc, wt = self.run_script('wait', '--run', str(run_dir), '--id', 'B7-2', '--timeout', '1500', conductor=cond)
        self.assertEqual(rc, 3, wt)
        self.assertIs(wt['delivered'], True)

        # An agent working with no turn of ours open (someone typed in its tab): 3, nothing sent.
        rc, data, _, report3 = self.start_agent(run_dir, cond, 'B7-3')
        self.assertEqual(rc, 0, data)
        pane3 = self.worker(run_dir, 'B7-3')['pane_id']
        self.hc('send', '--', pane3, 'hold')
        before3 = self.hc('read', pane3).stdout
        rc, p = self.prompt(run_dir, cond, 'B7-3', 'work')
        self.assertEqual(rc, 3, p)
        self.assertIs(p['delivered'], False)
        self.assertEqual(p['agent_status'], 'working')
        self.assertEqual(self.hc('read', pane3).stdout, before3)
        self.assertEqual(p['turn'], 0)

    def test_24_close_mode_b_stops_agent_detached_child_and_removes_terminal(self):
        cond = self.start_fake_terminal('cond-b24')
        run_dir = self.make_run('bclose')
        sid = '0a1b2c3d-aaaa-bbbb-cccc-444455556666'
        rc, data, fake_dir, _ = self.start_agent(
            run_dir, cond, 'B8-1', kind='codex', extra=('--env', 'FAKE_SESSION=codex', '--env', f'FAKE_SID={sid}'))
        self.assertEqual(rc, 0, data)
        self.assertEqual(data['session_id'], sid)   # its own open rollout, not the sub-agent's
        w = self.worker(run_dir, 'B8-1')
        pane, tpid = w['pane_id'], w['terminal_pid']
        self.hc('send', '--', pane, 'spawn')
        child_file = fake_dir / 'child'
        for _ in range(50):
            if child_file.exists() and child_file.read_text().strip():
                break
            time.sleep(0.1)
        child = int(child_file.read_text().strip())
        child_start = proc_start(child)
        self.addCleanup(lambda: proc_start(child) == child_start and os.kill(child, signal.SIGKILL))
        self.assertTrue(proc_alive(child))
        self.assertTrue(proc_alive(tpid))

        rc, closed = self.run_script('close', '--run', str(run_dir), '--id', 'B8-1', conductor=cond, timeout=60)
        self.assertEqual(rc, 0, closed)
        self.assertEqual(closed['state'], 'closed')
        self.assertIs(closed['pane_closed'], True)
        self.assertIn(closed['worker'], ('stopped', 'killed'))
        self.assertNotIn('codex_cleanup', closed)   # a mode B Codex runs no companion
        self.assertFalse(proc_alive(tpid))
        self.assertFalse(proc_alive(child))
        self.assertEqual(self.hc('get', '--json', pane, check=False).returncode, 3)
        self.assertEqual(self.worker(run_dir, 'B8-1')['state'], 'closed')

        rc, again = self.run_script('close', '--run', str(run_dir), '--id', 'B8-1', conductor=cond)
        self.assertEqual(rc, 0)
        self.assertIs(again['already_closed'], True)
        rc, p = self.prompt(run_dir, cond, 'B8-1', 'work')
        self.assertEqual(rc, 64)
        self.assertEqual(p['error']['code'], 'closed')
        self.assertIs(p['delivered'], False)
        self.assertIs(p['report_ready'], False)

    def received_lines(self, fake_dir):
        f = fake_dir / 'received'
        if not f.exists():
            return []
        return [ln for ln in f.read_text().splitlines() if ln]

    def test_25_mcp_ok_hc_notes_done_and_list_on_screen(self):
        cond = self.start_fake_terminal('cond-m25')
        run_dir = self.make_run('mcpok')
        secret = 'sk-mcp-secret-9876'

        # Fake Codex with [hc] note rows in its screen and a secret in --env.
        rc, data, fake_dir, _ = self.start_agent(
            run_dir, cond, 'M1-1', kind='codex',
            extra=('--env', 'FAKE_MCP=ok', '--env', 'FAKE_MCP_NOTE=1', '--env', f'FAKE_API_KEY={secret}'),
        )
        self.assertEqual(rc, 0, data)
        before_reg = self.worker(run_dir, 'M1-1')

        rc, res = self.run_script('mcp', '--run', str(run_dir), '--id', 'M1-1', conductor=cond, timeout=30)
        self.assertEqual(rc, 0, res)
        self.assertEqual(res['id'], 'M1-1')
        self.assertEqual(res['agent_name'], before_reg['agent_name'])
        self.assertEqual(res['state'], 'ready')
        self.assertEqual(res['connected'], {'codex_tui': ['codex_tui_list', 'codex_tui_read']})
        self.assertEqual(res['servers'], [
            {
                'name': 'codex_tui',
                'environment': 'local',
                'status': 'connected',
                'tools': 2,
                'tool_names': ['codex_tui_list', 'codex_tui_read'],
            },
            {
                'name': 'tauri',
                'environment': None,
                'status': 'disabled',
                'tools': 0,
            },
        ])
        # Registry lifecycle state and entry are untouched.
        self.assertEqual(self.worker(run_dir, 'M1-1'), before_reg)
        self.assertEqual(self.received_lines(fake_dir), ['/mcp verbose'])

        # Calling mcp again while a list is already on screen: 1 list_on_screen, sent false, nothing typed.
        rc, dup = self.run_script('mcp', '--run', str(run_dir), '--id', 'M1-1', conductor=cond, timeout=30)
        self.assertEqual(rc, 1, dup)
        self.assertEqual(dup['error']['code'], 'mcp_unreadable')
        detail = dup['error']['detail']
        self.assertEqual(detail['reason'], 'list_on_screen')
        self.assertIs(detail['sent'], False)
        self.assertIn('key in use: <redacted>', detail['screen'])
        self.assertNotIn(secret, json.dumps(dup))
        self.assertEqual(self.received_lines(fake_dir), ['/mcp verbose'])
        self.assertEqual(self.worker(run_dir, 'M1-1'), before_reg)

        # A fresh Codex starting with a list already on screen: nothing typed at all.
        rc, data2, fake_dir2, _ = self.start_agent(
            run_dir, cond, 'M1-2', kind='codex', fake_start='codex_mcp_list',
            extra=('--env', 'FAKE_MCP=ok'),
        )
        self.assertEqual(rc, 0, data2)
        rc, pre = self.run_script('mcp', '--run', str(run_dir), '--id', 'M1-2', conductor=cond, timeout=30)
        self.assertEqual(rc, 1, pre)
        self.assertEqual(pre['error']['code'], 'mcp_unreadable')
        self.assertEqual(pre['error']['detail']['reason'], 'list_on_screen')
        self.assertIs(pre['error']['detail']['sent'], False)
        self.assertEqual(self.received_lines(fake_dir2), [])

        # On a done agent (after a completed turn), with hc read adding [hc] notes of its own.
        rc, data3, fake_dir3, _ = self.start_agent(
            run_dir, cond, 'M1-3', kind='codex', extra=('--env', 'FAKE_MCP=ok'),
        )
        self.assertEqual(rc, 0, data3)
        rc, p1 = self.prompt(run_dir, cond, 'M1-3', 'work')
        self.assertEqual(rc, 0, p1)
        self.assertEqual(p1['agent_status'], 'done')
        done_reg = self.worker(run_dir, 'M1-3')

        wrap_notes = self.make_hc_wrapper(
            run_dir,
            'hcread-notes',
            'if [ "${1:-}" = read ]; then\n'
            '  out=$("$REAL_HC" "$@") || exit $?\n'
            '  printf "[hc] incomplete: older output may be missing\\n%s\\n[hc] only its screen: alt screen\\n" "$out"\n'
            '  exit 0\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n',
        )
        rc, res3 = self.run_script(
            'mcp', '--run', str(run_dir), '--id', 'M1-3',
            conductor=cond, timeout=30, env_extra=wrap_notes,
        )
        self.assertEqual(rc, 0, res3)
        self.assertEqual(res3['state'], 'reported')
        self.assertEqual(res3['connected'], {'codex_tui': ['codex_tui_list', 'codex_tui_read']})
        self.assertEqual(self.worker(run_dir, 'M1-3'), done_reg)
        self.assertEqual(self.received_lines(fake_dir3), ['work', '/mcp verbose'])

    def test_26_mcp_no_codex_tui_and_turn_opened(self):
        cond = self.start_fake_terminal('cond-m26')
        run_dir = self.make_run('mcpfail')
        secret = 'sk-notui-5544'

        # No codex_tui connected -> 1 mcp_unreadable (no_codex_tui, sent true), screen redacted, state unchanged.
        rc, data, _, _ = self.start_agent(
            run_dir, cond, 'M2-1', kind='codex',
            extra=('--env', 'FAKE_MCP=no_tui', '--env', f'FAKE_API_KEY={secret}'),
        )
        self.assertEqual(rc, 0, data)
        before_reg = self.worker(run_dir, 'M2-1')

        rc, res = self.run_script(
            'mcp', '--run', str(run_dir), '--id', 'M2-1', '--timeout', '7000',
            conductor=cond, timeout=30,
        )
        self.assertEqual(rc, 1, res)
        self.assertEqual(res['error']['code'], 'mcp_unreadable')
        detail = res['error']['detail']
        self.assertEqual(detail['reason'], 'no_codex_tui')
        self.assertIs(detail['sent'], True)
        self.assertIn('key in use: <redacted>', detail['screen'])
        self.assertNotIn(secret, json.dumps(res))
        self.assertEqual(self.worker(run_dir, 'M2-1'), before_reg)

        # Agent goes working after the send -> 1 mcp_turn_opened, registry unchanged.
        rc, data2, _, _ = self.start_agent(
            run_dir, cond, 'M2-2', kind='codex', extra=('--env', 'FAKE_MCP=open_turn'),
        )
        self.assertEqual(rc, 0, data2)
        before_reg2 = self.worker(run_dir, 'M2-2')

        rc, res2 = self.run_script('mcp', '--run', str(run_dir), '--id', 'M2-2', conductor=cond, timeout=30)
        self.assertEqual(rc, 1, res2)
        self.assertEqual(res2['error']['code'], 'mcp_turn_opened')
        self.assertEqual(self.worker(run_dir, 'M2-2'), before_reg2)

    def test_27_mcp_refuses_blocked_dialog_working_turn_open_and_short_timeout(self):
        cond = self.start_fake_terminal('cond-m27')
        run_dir = self.make_run('mcprefuse')
        secret = 'sk-blk-3322'

        # Status blocked -> 5, nothing typed, screen redacted, state unchanged.
        rc, data, fake_dir1, _ = self.start_agent(
            run_dir, cond, 'M3-1', kind='codex', fake_start='blocked',
            extra=('--env', f'FAKE_API_KEY={secret}'),
        )
        self.assertEqual(rc, 5, data)
        reg1 = self.worker(run_dir, 'M3-1')
        rc, res1 = self.run_script('mcp', '--run', str(run_dir), '--id', 'M3-1', conductor=cond, timeout=30)
        self.assertEqual(rc, 5, res1)
        self.assertEqual(res1['agent_status'], 'blocked')
        self.assertIn('Do you trust this folder?', res1['screen'])
        self.assertIn('key in use: <redacted>', res1['screen'])
        self.assertNotIn(secret, json.dumps(res1))
        self.assertEqual(self.received_lines(fake_dir1), [])
        self.assertEqual(self.worker(run_dir, 'M3-1'), reg1)

        # Codex screen-only dialog (no status reported) -> 5, nothing typed, state unchanged.
        rc, data2, fake_dir2, _ = self.start_agent(
            run_dir, cond, 'M3-2', kind='codex', fake_start='codex_dialog',
        )
        self.assertEqual(rc, 5, data2)
        reg2 = self.worker(run_dir, 'M3-2')
        rc, res2 = self.run_script('mcp', '--run', str(run_dir), '--id', 'M3-2', conductor=cond, timeout=30)
        self.assertEqual(rc, 5, res2)
        self.assertEqual(res2['agent_status'], 'blocked')
        self.assertIn('Trust this folder?', res2['screen'])
        self.assertEqual(self.received_lines(fake_dir2), [])
        self.assertEqual(self.worker(run_dir, 'M3-2'), reg2)

        # Too little time for hc send's start check -> 3, nothing typed; then working -> 64 agent_working, nothing typed.
        rc, data3, fake_dir3, _ = self.start_agent(
            run_dir, cond, 'M3-3', kind='codex', extra=('--env', 'FAKE_MCP=ok'),
        )
        self.assertEqual(rc, 0, data3)
        reg3 = self.worker(run_dir, 'M3-3')
        rc, short = self.run_script(
            'mcp', '--run', str(run_dir), '--id', 'M3-3', '--timeout', '2000',
            conductor=cond, timeout=30,
        )
        self.assertEqual(rc, 3, short)
        self.assertEqual(self.received_lines(fake_dir3), [])
        self.assertEqual(self.worker(run_dir, 'M3-3'), reg3)

        pane3 = reg3['pane_id']
        self.hc('send', '--', pane3, 'hold')
        for _ in range(50):
            st = (self.hc_json('get', '--json', pane3).get('status') or {}).get('state')
            if st == 'working':
                break
            time.sleep(0.1)
        rc, wrk = self.run_script('mcp', '--run', str(run_dir), '--id', 'M3-3', conductor=cond, timeout=30)
        self.assertEqual(rc, 64, wrk)
        self.assertEqual(wrk['error']['code'], 'agent_working')
        self.assertEqual(self.received_lines(fake_dir3), ['hold'])
        self.assertEqual(self.worker(run_dir, 'M3-3'), reg3)

        # Delivered turn open -> 64 turn_open, nothing typed, registry unchanged.
        rc, data4, fake_dir4, _ = self.start_agent(
            run_dir, cond, 'M3-4', kind='codex', extra=('--env', 'FAKE_MCP=ok'),
        )
        self.assertEqual(rc, 0, data4)
        rc, held = self.prompt(run_dir, cond, 'M3-4', 'hold', '--timeout', '2000')
        self.assertEqual(rc, 3, held)
        self.assertIs(held['delivered'], True)
        reg4 = self.worker(run_dir, 'M3-4')
        rc, to = self.run_script('mcp', '--run', str(run_dir), '--id', 'M3-4', conductor=cond, timeout=30)
        self.assertEqual(rc, 64, to)
        self.assertEqual(to['error']['code'], 'turn_open')
        self.assertEqual(self.received_lines(fake_dir4), ['hold'])
        self.assertEqual(self.worker(run_dir, 'M3-4'), reg4)

    def test_28_mcp_refuses_non_codex_workers(self):
        cond = self.start_fake_terminal('cond-m28')
        run_dir = self.make_run('mcpnoncodex')

        rc, data, _, _ = self.start_agent(run_dir, cond, 'M4-1', kind='claude')
        self.assertEqual(rc, 0, data)
        rc, res = self.run_script('mcp', '--run', str(run_dir), '--id', 'M4-1', conductor=cond, timeout=30)
        self.assertEqual(rc, 64, res)
        self.assertEqual(res['error']['code'], 'usage')

        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        rc, w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'M4-2', '--label', 'M4 codex A',
            '--cwd', str(run_dir), '--harness', 'codex', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0, w)
        rc, res2 = self.run_script('mcp', '--run', str(run_dir), '--id', 'M4-2', conductor=cond, timeout=30)
        self.assertEqual(rc, 64, res2)
        self.assertEqual(res2['error']['code'], 'usage')

    def test_29_mcp_secret_in_list_and_missing_redaction(self):
        cond = self.start_fake_terminal('cond-m29')
        run_dir = self.make_run('mcpsec')

        # Secret matching a tool name in the parsed list -> 1 mcp_unreadable (secret_in_list), no secret in JSON.
        rc, data, _, _ = self.start_agent(
            run_dir, cond, 'M5-1', kind='codex',
            extra=('--env', 'FAKE_MCP=ok', '--env', 'FAKE_API_KEY=codex_tui_read'),
        )
        self.assertEqual(rc, 0, data)
        reg1 = self.worker(run_dir, 'M5-1')

        rc, res = self.run_script('mcp', '--run', str(run_dir), '--id', 'M5-1', conductor=cond, timeout=30)
        self.assertEqual(rc, 1, res)
        self.assertEqual(res['error']['code'], 'mcp_unreadable')
        detail = res['error']['detail']
        self.assertEqual(detail['reason'], 'secret_in_list')
        self.assertIs(detail['sent'], True)
        self.assertIn('<redacted>', detail['screen'])
        self.assertNotIn('codex_tui_read', json.dumps(res))
        self.assertEqual(self.worker(run_dir, 'M5-1'), reg1)

        # Missing out/<id>.secrets.json -> 1 mcp_unreadable (secret_in_list) with withheld screen.
        rc, data2, _, _ = self.start_agent(
            run_dir, cond, 'M5-2', kind='codex', extra=('--env', 'FAKE_MCP=ok'),
        )
        self.assertEqual(rc, 0, data2)
        reg2 = self.worker(run_dir, 'M5-2')
        (run_dir / 'out' / 'M5-2.secrets.json').unlink()

        rc, res2 = self.run_script('mcp', '--run', str(run_dir), '--id', 'M5-2', conductor=cond, timeout=30)
        self.assertEqual(rc, 1, res2)
        self.assertEqual(res2['error']['code'], 'mcp_unreadable')
        detail2 = res2['error']['detail']
        self.assertEqual(detail2['reason'], 'secret_in_list')
        self.assertIs(detail2['sent'], True)
        self.assertEqual(detail2['screen'], '<withheld: redaction data missing>')
        self.assertNotIn('codex_tui', json.dumps(res2))
        self.assertEqual(self.worker(run_dir, 'M5-2'), reg2)

        # Two JSON documents in out/<id>.secrets.json ([] followed by a second array) is invalid:
        # screen is withheld and mcp returns 1 secret_in_list.
        rc, data3, _, _ = self.start_agent(
            run_dir, cond, 'M5-3', kind='codex', extra=('--env', 'FAKE_MCP=ok'),
        )
        self.assertEqual(rc, 0, data3)
        reg3 = self.worker(run_dir, 'M5-3')
        (run_dir / 'out' / 'M5-3.secrets.json').write_text('[]\n["codex_tui_read"]\n')

        rc, res3 = self.run_script('mcp', '--run', str(run_dir), '--id', 'M5-3', conductor=cond, timeout=30)
        self.assertEqual(rc, 1, res3)
        self.assertEqual(res3['error']['code'], 'mcp_unreadable')
        detail3 = res3['error']['detail']
        self.assertEqual(detail3['reason'], 'secret_in_list')
        self.assertIs(detail3['sent'], True)
        self.assertEqual(detail3['screen'], '<withheld: redaction data missing>')
        self.assertNotIn('codex_tui', json.dumps(res3))
        self.assertEqual(self.worker(run_dir, 'M5-3'), reg3)

    def test_30_mcp_braille_welcome_animation(self):
        cond = self.start_fake_terminal('cond-m30')
        run_dir = self.make_run('mcpanim')

        # Fake Codex redraws changing braille-pattern characters for ~5.5 s.
        # start must return 0 only after the animation stops and two raw reads 500 ms apart match.
        t0 = time.monotonic()
        rc, data, fake_dir, _ = self.start_agent(
            run_dir, cond, 'M6-1', kind='codex',
            extra=('--env', 'FAKE_MCP=ok', '--env', 'FAKE_MCP_ANIM=1'),
        )
        elapsed = time.monotonic() - t0
        self.assertEqual(rc, 0, data)
        self.assertTrue((fake_dir / 'anim_done').exists(), f'start returned before animation stopped ({elapsed:.2f}s)')
        self.assertGreaterEqual(elapsed, 5.5)
        reg = self.worker(run_dir, 'M6-1')

        # mcp then succeeds with exactly one /mcp verbose received.
        rc, res = self.run_script('mcp', '--run', str(run_dir), '--id', 'M6-1', conductor=cond, timeout=30)
        self.assertEqual(rc, 0, res)
        self.assertEqual(res['connected'], {'codex_tui': ['codex_tui_list', 'codex_tui_read']})
        self.assertEqual(self.received_lines(fake_dir), ['/mcp verbose'])
        self.assertEqual(self.worker(run_dir, 'M6-1'), reg)

    def test_31_codex_animation_into_screen_only_dialog(self):
        cond = self.start_fake_terminal('cond-m31')
        run_dir = self.make_run('mcpanimdlg')

        # Fake Codex animates past 3 s while reporting idle, then draws a screen-only dialog keeping status idle.
        # start must wait through the animation, detect the dialog and exit 5; mcp must type nothing.
        rc, data, fake_dir, _ = self.start_agent(
            run_dir, cond, 'M7-1', kind='codex',
            extra=('--env', 'FAKE_MCP=ok', '--env', 'FAKE_MCP_ANIM=dialog'),
        )
        self.assertEqual(rc, 5, data)
        self.assertEqual(data['state'], 'blocked')
        self.assertIn('Trust this folder?', data['screen'])
        reg = self.worker(run_dir, 'M7-1')

        rc, res = self.run_script('mcp', '--run', str(run_dir), '--id', 'M7-1', conductor=cond, timeout=30)
        self.assertEqual(rc, 5, res)
        self.assertEqual(res['agent_status'], 'blocked')
        self.assertIn('Trust this folder?', res['screen'])
        self.assertEqual(self.received_lines(fake_dir), [])
        self.assertEqual(self.worker(run_dir, 'M7-1'), reg)

    def test_32_mode_a_worker_guard(self):
        cond = self.start_fake_terminal('cond-guard', {'herdr.space': 'sp-guard'})
        run_dir = self.make_run('aguard')
        env_file = run_dir / 'worker-env.nul'
        # Dump the worker's exported environment (never run hc: a bare hc would reach the real guard core).
        cmd = self.write_cmd(
            run_dir,
            'guard',
            f'env -0 > "{env_file}"\nexit 0\n',
        )
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        rc, w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'G1-1', '--label', 'G1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0, w)
        rc, waited = self.run_script('wait', '--run', str(run_dir), '--id', 'G1-1', '--timeout', '15000', conductor=cond)
        self.assertEqual(rc, 0, waited)
        self.assertEqual(waited['state'], 'finished')
        self.assertEqual(waited['exit_code'], 0)

        env_map = {}
        for entry in env_file.read_bytes().split(b'\x00'):
            if not entry:
                continue
            key, _, val = entry.decode('utf-8', errors='replace').partition('=')
            env_map[key] = val

        self.assertEqual(env_map.get('HC_SESSION'), 'orch-worker-guard')
        self.assertNotIn('HC_TERMINAL_ID', env_map)
        self.assertNotIn('HC_TERMINAL_SOCKET', env_map)
        self.assertNotIn('HC_SOCKET', env_map)
        self.assertTrue(env_map.get('HC_SCOPE'))

    def make_herdr_app_wrapper(self, run_dir, name, log_path):
        bin_dir = run_dir / f'bin-{name}'
        bin_dir.mkdir(exist_ok=True)
        wrapper = bin_dir / 'herdr-app'
        wrapper.write_text(
            '#!/usr/bin/env bash\n'
            f'printf "%s\\n" "$*" >> {str(log_path)!r}\n'
            'exit 0\n'
        )
        wrapper.chmod(0o755)
        return {'PATH': f'{bin_dir}:{self.base_env["PATH"]}'}

    def test_33_registry_with_other_space_moves_to_own_space(self):
        # Part A: a registry that recorded another space (space_new: false) moves to orch-<tag>
        # on the next launch, while earlier workers keep their labels and stay reachable.
        cond = self.start_fake_terminal('cond-mig', {'herdr.space': 'sp-cond'})
        run_dir = self.make_run('migrate')
        run_tag = hashlib.sha1(str(run_dir.resolve()).encode()).hexdigest()[:4]
        own_space = f'orch-{run_tag}'
        cmd = self.write_cmd(run_dir, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir), '--all', conductor=cond)

        rc0, w_old = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'OLD-1', '--label', 'OLD plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc0, 0, w_old)
        old_pane = w_old['pane_id']

        # Put the run into the pre-HC6 state: recorded conductor space with space_new: false.
        self.hc('label', '--json', old_pane, 'herdr.space=sp-cond')
        reg_path = run_dir / 'workers.json'
        reg_old = json.loads(reg_path.read_text())
        reg_old['space'] = 'sp-cond'
        reg_old['space_new'] = False
        reg_old['space_label'] = None
        reg_old['space_named'] = None
        reg_old['workers'][0]['space'] = 'sp-cond'
        reg_path.write_text(json.dumps(reg_old))

        rc1, w_new = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'NEW-1', '--label', 'NEW plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc1, 0, w_new)
        self.assertEqual(w_new['space'], own_space)
        self.assertEqual(w_new['tab_id'], f'orch-{run_tag}-NEW-1')

        new_term = self.hc_json('get', '--json', w_new['pane_id'])
        self.assertEqual(new_term['labels'].get('herdr.space'), own_space)
        self.assertEqual(new_term['labels'].get('herdr.tab'), f'orch-{run_tag}-NEW-1')
        self.assertEqual(new_term['labels'].get('orch.run'), run_tag)
        self.assertEqual(new_term['labels'].get('orch.id'), 'NEW-1')

        # Earlier worker keeps its original labels and stays untouched in the old space.
        old_term = self.hc_json('get', '--json', old_pane)
        self.assertEqual(old_term['state'], 'live')
        self.assertEqual(old_term['labels'].get('herdr.space'), 'sp-cond')
        self.assertEqual(old_term['labels'].get('herdr.tab'), f'orch-{run_tag}-OLD-1')
        self.assertEqual(old_term['labels'].get('orch.run'), run_tag)
        self.assertEqual(old_term['labels'].get('orch.id'), 'OLD-1')

        # Conductor stayed in its own space and remained pinned.
        cond_term = self.hc_json('get', '--json', cond)
        self.assertEqual(cond_term['labels'].get('herdr.space'), 'sp-cond')
        self.assertEqual(cond_term['labels'].get('herdr.pinned'), '1')

        reg_after = json.loads(reg_path.read_text())
        self.assertEqual(reg_after['space'], own_space)
        self.assertIs(reg_after['space_new'], True)
        self.assertEqual(reg_after['space_label'], 'run migrate')
        self.assertIs(reg_after['space_named'], False)
        self.assertEqual(reg_after['conductor'], cond)
        self.assertIs(reg_after['pinned'], True)
        self.assertEqual(reg_after['session'], self.session)
        by_id = {w['id']: w for w in reg_after['workers']}
        self.assertEqual(by_id['OLD-1']['space'], 'sp-cond')
        self.assertEqual(by_id['NEW-1']['space'], own_space)

        # status finds both workers live and retries naming only the run's new space when the app is available.
        app_log = run_dir / 'herdr-app.log'
        app_env = self.make_herdr_app_wrapper(run_dir, 'app', app_log)
        rc_st, st = self.run_script('status', '--run', str(run_dir), conductor=cond, env_extra=app_env)
        self.assertEqual(rc_st, 0, st)
        self.assertEqual(st['space'], own_space)
        self.assertIs(st['space_new'], True)
        self.assertEqual(st['space_label'], 'run migrate')
        self.assertIs(st['space_named'], True)
        st_by_id = {w['id']: w for w in st['workers']}
        self.assertIs(st_by_id['OLD-1']['live']['pane_present'], True)
        self.assertIs(st_by_id['NEW-1']['live']['pane_present'], True)
        log_lines = app_log.read_text().splitlines()
        self.assertIn(f'do space.rename --id {own_space} --name run migrate', log_lines)
        self.assertFalse(any('sp-cond' in ln for ln in log_lines))

        # A subsequent launch reuses the named run space without re-renaming it.
        rc2, w_next = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'NEW-2', '--label', 'NEW2 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond, env_extra=app_env,
        )
        self.assertEqual(rc2, 0, w_next)
        self.assertEqual(w_next['space'], own_space)
        space_renames = [ln for ln in app_log.read_text().splitlines() if 'space.rename' in ln]
        self.assertEqual(len(space_renames), 1)

        # close still finds and closes the earlier worker by its own record.
        rc_cl, cl = self.run_script('close', '--run', str(run_dir), '--id', 'OLD-1', conductor=cond)
        self.assertEqual(rc_cl, 0, cl)
        self.assertEqual(cl['state'], 'closed')
        self.assertIs(cl['pane_closed'], True)
        self.assertEqual(self.hc('get', '--json', old_pane, check=False).returncode, 3)
        self.assertEqual(self.hc_json('get', '--json', w_new['pane_id'])['state'], 'live')

        # Part B: mode B start also moves a registry with space_new: false to the run's own space.
        cond2 = self.start_fake_terminal('cond-migb', {'herdr.space': 'sp-cond2'})
        run_dir2 = self.make_run('migmodeb')
        run_tag2 = hashlib.sha1(str(run_dir2.resolve()).encode()).hexdigest()[:4]
        own_space2 = f'orch-{run_tag2}'
        cmd2 = self.write_cmd(run_dir2, 'w', 'sleep 60\n')
        self.addCleanup(self.run_script, 'close', '--run', str(run_dir2), '--all', conductor=cond2)

        rc_b0, w_bold = self.run_script(
            'launch', '--run', str(run_dir2), '--id', 'OLDB-1', '--label', 'OLDB plain',
            '--cwd', str(run_dir2), '--harness', 'plain', '--cmd-file', str(cmd2),
            conductor=cond2,
        )
        self.assertEqual(rc_b0, 0, w_bold)
        oldb_pane = w_bold['pane_id']
        self.hc('label', '--json', oldb_pane, 'herdr.space=sp-cond2')
        reg2_path = run_dir2 / 'workers.json'
        reg2_old = json.loads(reg2_path.read_text())
        reg2_old['space'] = 'sp-cond2'
        reg2_old['space_new'] = False
        reg2_old['space_label'] = None
        reg2_old['space_named'] = None
        reg2_old['workers'][0]['space'] = 'sp-cond2'
        reg2_path.write_text(json.dumps(reg2_old))

        rc_b1, b_data, _, _ = self.start_agent(
            run_dir2, cond2, 'NEWB-1', extra=('--workspace-label', 'custom run'),
        )
        self.assertEqual(rc_b1, 0, b_data)
        newb = self.worker(run_dir2, 'NEWB-1')
        self.assertEqual(newb['space'], own_space2)
        self.assertEqual(self.hc_json('get', '--json', newb['pane_id'])['labels'].get('herdr.space'), own_space2)
        self.assertEqual(self.hc_json('get', '--json', oldb_pane)['labels'].get('herdr.space'), 'sp-cond2')
        reg2_after = json.loads(reg2_path.read_text())
        self.assertEqual(reg2_after['space'], own_space2)
        self.assertIs(reg2_after['space_new'], True)
        self.assertEqual(reg2_after['space_label'], 'custom run')
        self.assertIs(reg2_after['space_named'], False)
        self.assertEqual(reg2_after['conductor'], cond2)
        self.assertIs(reg2_after['pinned'], True)

    def test_34_prompt_start_viewer_draft_unconfirmed_and_fast_turn(self):
        cond = self.start_fake_terminal('cond-p34')
        run_dir = self.make_run('pstart')
        # Codex's document viewer over its composer while Codex reports idle: not ready, and nothing is typed.
        rc, v, vdir, _ = self.start_agent(run_dir, cond, 'P1-1', kind='codex', fake_start='codex_viewer',
                                          extra=('--timeout', '6000'))
        self.assertEqual(rc, 3, v)
        self.assertEqual((v['state'], v['agent_status'], v['not_ready']), ('starting', 'idle', 'viewer'))
        self.assertIn('f3 find', v['screen'])
        rc, pv = self.prompt(run_dir, cond, 'P1-1', 'work')
        self.assertEqual(rc, 3, pv)
        self.assertEqual((pv['delivered'], pv['turn'], pv['not_ready']), (False, 0, 'viewer'))
        rc, mv = self.run_script('mcp', '--run', str(run_dir), '--id', 'P1-1', conductor=cond)
        self.assertEqual((rc, mv['not_ready']), (3, 'viewer'), mv)
        self.assertEqual(self.received_lines(vdir), [])
        # The viewer's footer beside a passive hint is still the viewer.
        rc, vh, vhdir, _ = self.start_agent(run_dir, cond, 'P1-4', kind='codex', fake_start='codex_viewer_hint',
                                            extra=('--timeout', '6000'))
        self.assertEqual((rc, vh['not_ready']), (3, 'viewer'), vh)
        rc, pvh = self.prompt(run_dir, cond, 'P1-4', 'work')
        self.assertEqual((rc, pvh['delivered'], pvh['not_ready']), (3, False, 'viewer'), pvh)
        self.assertEqual(self.received_lines(vhdir), [])

        # A person's unsent draft in Codex's composer, Codex reporting idle: not ready, and the draft stays.
        rc, d, ddir, _ = self.start_agent(run_dir, cond, 'P1-3', kind='codex', fake_start='codex_draft',
                                          extra=('--timeout', '6000'))
        self.assertEqual(rc, 3, d)
        self.assertEqual((d['state'], d['agent_status'], d['not_ready']), ('starting', 'idle', 'no_empty_composer'))
        self.assertIn('half-typed note', d['screen'])
        rc, pd = self.prompt(run_dir, cond, 'P1-3', 'work')
        self.assertEqual(rc, 3, pd)
        self.assertEqual((pd['delivered'], pd['started'], pd['turn'], pd['not_ready']),
                         (False, False, 0, 'no_empty_composer'))
        self.assertEqual(self.received_lines(ddir), [])

        # A send hc accepts that starts no turn: 8 at once (not after the 600 s grace), and the turn stays open.
        rc, data, fdir, _ = self.start_agent(run_dir, cond, 'P1-2')
        self.assertEqual(rc, 0, data)
        t0 = time.monotonic()
        rc, pu = self.prompt(run_dir, cond, 'P1-2', 'nothing', '--grace', '600000')
        self.assertEqual(rc, 8, pu)
        self.assertLess(time.monotonic() - t0, 20)
        self.assertEqual((pu['state'], pu['delivered'], pu['started'], pu['report_ready'], pu['turn']),
                         ('unconfirmed', True, False, False, 1))
        self.assertIn('nothing', pu['screen'])
        rc, again = self.prompt(run_dir, cond, 'P1-2', 'work')
        self.assertEqual((rc, again['error']['code'], again['delivered']), (64, 'turn_open', False), again)
        # ready does not reopen it either: the turn was delivered, so wait is the way on.
        rc, rd = self.run_script('ready', '--run', str(run_dir), '--id', 'P1-2', conductor=cond)
        self.assertEqual(rc, 64, rd)
        self.assertEqual(self.worker(run_dir, 'P1-2')['state'], 'unconfirmed')
        self.assertEqual(self.received_lines(fdir), ['nothing'])
        # The grace ends with no start seen: still 8 and still open, so a blind second prompt is refused.
        rc, ws = self.run_script('wait', '--run', str(run_dir), '--id', 'P1-2', '--grace', '0', conductor=cond)
        self.assertEqual((rc, ws['state'], ws['started'], ws['delivered']), (8, 'unconfirmed', False, True), ws)
        rc, again = self.prompt(run_dir, cond, 'P1-2', 'work')
        self.assertEqual((rc, again['error']['code']), (64, 'turn_open'), again)
        # The person sends it from the tab (here a new line): the turn starts, and wait collects it.
        self.hc('send', '--', self.worker(run_dir, 'P1-2')['pane_id'], 'work')
        rc, wr = self.run_script('wait', '--run', str(run_dir), '--id', 'P1-2', conductor=cond, timeout=60)
        self.assertEqual((rc, wr['state'], wr['turn'], wr['report_turn'], wr['started']), (0, 'reported', 1, 1, True), wr)

        # A turn that starts and ends before anything samples working still counts: hc's turn count moved.
        rc, p3 = self.prompt(run_dir, cond, 'P1-2', 'fast')
        self.assertEqual(rc, 0, p3)
        self.assertEqual((p3['state'], p3['turn'], p3['report_turn'], p3['started']), ('reported', 2, 2, True))

        # An agent that pauses past the start check, then starts its turn: 8, and wait collects the late turn.
        rc, pl = self.prompt(run_dir, cond, 'P1-2', 'late')
        self.assertEqual((rc, pl['state'], pl['started']), (8, 'unconfirmed', False), pl)
        rc, wl = self.run_script('wait', '--run', str(run_dir), '--id', 'P1-2', conductor=cond, timeout=60)
        self.assertEqual(rc, 0, wl)
        self.assertEqual((wl['state'], wl['turn'], wl['report_turn'], wl['started']), ('reported', 3, 3, True))

    def test_35_resumed_codex_session_prompts(self):
        cond = self.start_fake_terminal('cond-p35')
        run_dir = self.make_run('presume')
        sid = '0a1b2c3d-5555-6666-7777-444455556666'
        rc, a, adir, _ = self.start_agent(run_dir, cond, 'R1-1', kind='codex',
                                          extra=('--env', 'FAKE_SESSION=codex', '--env', f'FAKE_SID={sid}'))
        self.assertEqual(rc, 0, a)
        rc, p = self.prompt(run_dir, cond, 'R1-1', 'work')
        self.assertEqual(rc, 0, p)
        self.assertEqual((p['session_id'], p['started']), (sid, True))
        rc, closed = self.run_script('close', '--run', str(run_dir), '--id', 'R1-1', conductor=cond, timeout=60)
        self.assertEqual(rc, 0, closed)
        # The same session resumed by a new worker, on its old rollout file: start evidence is hc's, not the rollout's.
        rc, b, _, _ = self.start_agent(run_dir, cond, 'R1-2', kind='codex',
                                       extra=('--env', 'FAKE_SESSION=codex', '--env', f'FAKE_SID={sid}',
                                              '--env', f'FAKE_DIR={adir}'))
        self.assertEqual(rc, 0, b)
        rc, p2 = self.prompt(run_dir, cond, 'R1-2', 'work')
        self.assertEqual(rc, 0, p2)
        self.assertEqual((p2['session_id'], p2['turn'], p2['report_turn'], p2['started']), (sid, 1, 1, True))

    def test_36_send_error_is_unconfirmed_unless_hc_typed_nothing(self):
        cond = self.start_fake_terminal('cond-p36')
        run_dir = self.make_run('psenderr')
        rc, data, fdir, _ = self.start_agent(run_dir, cond, 'E1-1')
        self.assertEqual(rc, 0, data)
        def wrapped(name, hint):
            env = self.make_hc_wrapper(
                run_dir, name,
                'if [ "${1:-}" = send ]; then\n'
                f'  printf \'%s\\n\' \'{{"error":{{"kind":"transient","message":"injected send error"{hint}}}}}\' >&2\n'
                '  exit 7\n'
                'fi\n'
                'exec "$REAL_HC" "$@"\n')
            f = run_dir / 'E1-1.prompt'
            f.write_text('work\n')
            return self.run_script('prompt', '--run', str(run_dir), '--id', 'E1-1', '--text-file', str(f),
                                   conductor=cond, timeout=60, env_extra=env)
        # hc says it typed nothing: nothing was sent (3), no turn opened.
        rc, p0 = wrapped('sendnone', ',"hint":"nothing was typed"')
        self.assertEqual(rc, 3, p0)
        self.assertEqual((p0['delivered'], p0['turn'], p0['state']), (False, 0, 'ready'))
        # Any other send failure may have typed it: 8 with hc's error, and the turn stays open.
        rc, p1 = wrapped('sendfail', '')
        self.assertEqual(rc, 8, p1)
        self.assertEqual((p1['state'], p1['delivered'], p1['started'], p1['turn'], p1['error']['code']),
                         ('unconfirmed', True, False, 1, 'hc_error'))
        self.assertEqual(p1['error']['detail']['exit_code'], 7)
        rc, again = self.prompt(run_dir, cond, 'E1-1', 'work')
        self.assertEqual((rc, again['error']['code']), (64, 'turn_open'), again)
        self.assertEqual(self.received_lines(fdir), [])

    def test_37_start_evidence_dialog_report_and_gone(self):
        cond = self.start_fake_terminal('cond-p37')
        run_dir = self.make_run('pevidence')
        rc, data, fdir, _ = self.start_agent(run_dir, cond, 'S1-1')
        self.assertEqual(rc, 0, data)
        pane = self.worker(run_dir, 'S1-1')['pane_id']
        wait = lambda *x: self.run_script('wait', '--run', str(run_dir), '--id', 'S1-1', *x, conductor=cond, timeout=60)
        # A dialog without any working is no start: 8, then 5 at the dialog, and once it is answered
        # the grace still ends in 8, not 6.
        rc, pb = self.prompt(run_dir, cond, 'S1-1', 'blockonly')
        self.assertEqual((rc, pb['state'], pb['started']), (8, 'unconfirmed', False), pb)
        rc, wb = wait('--grace', '0')
        self.assertEqual((rc, wb['state'], wb['started'], wb['delivered']), (5, 'blocked', False, True), wb)
        rc, _ = self.run_script('keys', '--run', str(run_dir), '--id', 'S1-1', '--keys', 'y enter', conductor=cond)
        self.assertEqual(rc, 0)
        rc, wb2 = wait('--grace', '0')
        self.assertEqual((rc, wb2['state'], wb2['started']), (8, 'unconfirmed', False), wb2)
        rc, again = self.prompt(run_dir, cond, 'S1-1', 'work')
        self.assertEqual((rc, again['error']['code']), (64, 'turn_open'), again)
        self.hc('send', '--', pane, 'work')
        rc, w1 = wait()
        self.assertEqual((rc, w1['turn'], w1['report_turn'], w1['started']), (0, 1, 1, True), w1)

        # A fresh report with no status change is no start either, at the prompt or at the grace.
        rc, pr = self.prompt(run_dir, cond, 'S1-1', 'reportonly')
        self.assertEqual((rc, pr['state'], pr['started'], pr['report_ready']), (8, 'unconfirmed', False, False), pr)
        rc, wr = wait('--grace', '0')
        self.assertEqual((rc, wr['state'], wr['started']), (8, 'unconfirmed', False), wr)
        self.hc('send', '--', pane, 'work')
        rc, w2 = wait()
        self.assertEqual((rc, w2['turn'], w2['report_turn'], w2['started']), (0, 2, 2, True), w2)

        # A record from before the start check (no started) settles as before: 6 after the grace.
        rc, pn = self.prompt(run_dir, cond, 'S1-1', 'nothing')
        self.assertEqual(rc, 8, pn)
        reg_file = run_dir / 'workers.json'
        reg = json.loads(reg_file.read_text())
        for w in reg['workers']:
            if w['id'] == 'S1-1':
                del w['started']
                w['state'] = 'working'
        reg_file.write_text(json.dumps(reg))
        rc, wn = wait('--grace', '0')
        self.assertEqual((rc, wn['state'], wn['turn']), (6, 'settled', 3), wn)

        # An agent that goes away is 4, never a start.
        rc, pq = self.prompt(run_dir, cond, 'S1-1', 'quit')
        self.assertEqual(rc, 4, pq)
        self.assertIsNot(pq['started'], True)
        self.assertIsNot(self.worker(run_dir, 'S1-1').get('started'), True)

    def test_38_competing_prompt_and_stale_wait(self):
        cond = self.start_fake_terminal('cond-p38')
        run_dir = self.make_run('pclaim')
        rc, data, fdir, _ = self.start_agent(run_dir, cond, 'C1-1')
        self.assertEqual(rc, 0, data)
        # A second prompt while the first holds the worker's claim, before the first has reserved its
        # turn: refused, and the registry stays as it was.
        env, park, parked = self.park_wrapper(run_dir, 'first', 'get')
        f = run_dir / 'C1-1.first.prompt'
        f.write_text('work\n')
        first = self.spawn_script('prompt', '--run', str(run_dir), '--id', 'C1-1', '--text-file', str(f),
                                  conductor=cond, env_extra=env)
        self.assertTrue(self.wait_file(parked))
        before = self.worker(run_dir, 'C1-1')
        rc, second = self.prompt(run_dir, cond, 'C1-1', 'work')
        self.assertEqual((rc, second['error']['code'], second['delivered']), (64, 'turn_open', False), second)
        self.assertEqual(self.worker(run_dir, 'C1-1'), before)
        park.unlink()
        rc, p1 = self.finish_script(first)
        self.assertEqual((rc, p1['turn'], p1['report_turn']), (0, 1, 1), p1)
        self.assertEqual(self.received_lines(fdir), ['work'])

        # A stale wait: it looked at turn 2, another wait settled turn 2 and a prompt claimed turn 3.
        # It then writes nothing (64 turn_moved), and turn 3 stays open.
        rc, p2 = self.prompt(run_dir, cond, 'C1-1', 'noreport', '--timeout', '8000', '--grace', '600000')
        self.assertEqual((rc, p2['delivered'], p2['turn']), (3, True, 2), p2)
        env, park, parked = self.park_wrapper(run_dir, 'stale', 'read')
        stale = self.spawn_script('wait', '--run', str(run_dir), '--id', 'C1-1', '--grace', '0',
                                  conductor=cond, env_extra=env)
        self.assertTrue(self.wait_file(parked))
        rc, w2 = self.run_script('wait', '--run', str(run_dir), '--id', 'C1-1', '--grace', '0', conductor=cond)
        self.assertEqual((rc, w2['state'], w2['turn']), (6, 'settled', 2), w2)
        rc, p3 = self.prompt(run_dir, cond, 'C1-1', 'hold', '--timeout', '8000')
        self.assertEqual((rc, p3['delivered'], p3['turn'], p3['state']), (3, True, 3, 'working'), p3)
        park.unlink()
        rc, ws = self.finish_script(stale)
        self.assertEqual((rc, ws['error']['code']), (64, 'turn_moved'), ws)
        w = self.worker(run_dir, 'C1-1')
        self.assertEqual((w['turn'], w['state'], w['delivered']), (3, 'working', True))
        rc, again = self.prompt(run_dir, cond, 'C1-1', 'work')
        self.assertEqual((rc, again['error']['code']), (64, 'turn_open'), again)

    def test_39_reported_turn_is_final_for_an_older_wait(self):
        cond = self.start_fake_terminal('cond-p39')
        run_dir = self.make_run('pfinal')
        rc, data, fdir, _ = self.start_agent(run_dir, cond, 'R1-1')
        self.assertEqual(rc, 0, data)
        pane = self.worker(run_dir, 'R1-1')['pane_id']
        rc, pn = self.prompt(run_dir, cond, 'R1-1', 'nothing')
        self.assertEqual((rc, pn['state'], pn['started']), (8, 'unconfirmed', False), pn)
        # An older wait looks before the late start and stops at its screen read, started false in hand.
        env, park, parked = self.park_wrapper(run_dir, 'older', 'read')
        older = self.spawn_script('wait', '--run', str(run_dir), '--id', 'R1-1', '--grace', '0',
                                  conductor=cond, env_extra=env)
        self.assertTrue(self.wait_file(parked))
        # The turn starts late and reports, and a newer wait collects it.
        self.hc('send', '--', pane, 'work')
        rc, wb = self.run_script('wait', '--run', str(run_dir), '--id', 'R1-1', conductor=cond, timeout=60)
        self.assertEqual((rc, wb['state'], wb['started'], wb['report_ready']), (0, 'reported', True, True), wb)
        # The older wait then returns that result and writes nothing over it.
        park.unlink()
        rc, wa = self.finish_script(older)
        self.assertEqual((rc, wa['state'], wa['turn'], wa['started'], wa['report_ready']),
                         (0, 'reported', 1, True, True), wa)
        self.assertEqual(self.worker(run_dir, 'R1-1')['state'], 'reported')
        rc, p2 = self.prompt(run_dir, cond, 'R1-1', 'work')
        self.assertEqual((rc, p2['turn']), (0, 2), p2)

    def test_40_wait_refused_while_a_prompt_sends(self):
        cond = self.start_fake_terminal('cond-p40')
        run_dir = self.make_run('psending')
        rc, data, fdir, _ = self.start_agent(run_dir, cond, 'D1-1')
        self.assertEqual(rc, 0, data)
        wait = lambda *x: self.run_script('wait', '--run', str(run_dir), '--id', 'D1-1', *x, conductor=cond, timeout=60)
        # The first prompt has claimed turn 1 and its send hangs; hc will then say it typed nothing.
        park, parked, refuse = run_dir / 'send.park', run_dir / 'send.parked', run_dir / 'send.refuse'
        park.touch()
        env = self.make_hc_wrapper(
            run_dir, 'sendpark',
            'if [ "${1:-}" = send ]; then\n'
            f'  : > {shlex.quote(str(parked))}\n'
            f'  while [ -e {shlex.quote(str(park))} ]; do sleep 0.1; done\n'
            f'  if [ -e {shlex.quote(str(refuse))} ]; then\n'
            '    printf \'%s\\n\' \'{"error":{"kind":"transient","message":"injected send error","hint":"nothing was typed"}}\' >&2\n'
            '    exit 7\n'
            '  fi\n'
            'fi\n'
            'exec "$REAL_HC" "$@"\n')
        f = run_dir / 'D1-1.first.prompt'
        f.write_text('work\n')
        first = self.spawn_script('prompt', '--run', str(run_dir), '--id', 'D1-1', '--text-file', str(f),
                                  conductor=cond, env_extra=env)
        self.assertTrue(self.wait_file(parked))
        before = self.worker(run_dir, 'D1-1')
        self.assertEqual((before['turn'], before['delivered']), (1, True))
        # A wait then is refused at once and follows nothing.
        rc, w0 = wait('--timeout', '4000', '--grace', '0')
        self.assertEqual((rc, w0['error']['code']), (64, 'delivering'), w0)
        self.assertEqual(self.worker(run_dir, 'D1-1'), before)
        refuse.touch()
        park.unlink()
        rc, p1 = self.finish_script(first)
        self.assertEqual((rc, p1['delivered'], p1['turn']), (3, False, 0), p1)
        rc, w1 = wait('--grace', '0')
        self.assertEqual((rc, w1['error']['code']), (64, 'not_prompted'), w1)
        # The next prompt takes turn 1 for itself.
        rc, p2 = self.prompt(run_dir, cond, 'D1-1', 'work')
        self.assertEqual((rc, p2['turn'], p2['report_turn']), (0, 1, 1), p2)
        self.assertEqual(self.received_lines(fdir), ['work'])
        # A prompt past its send and start check, in its turn's long wait, lets a wait join.
        f.write_text('hold\n')
        holder = self.spawn_script('prompt', '--run', str(run_dir), '--id', 'D1-1', '--text-file', str(f),
                                   '--timeout', '15000', conductor=cond)
        end = time.monotonic() + 30
        while time.monotonic() < end and self.worker(run_dir, 'D1-1').get('started') is not True:
            time.sleep(0.2)
        time.sleep(1)
        rc, w2 = wait('--timeout', '2000')
        self.assertEqual((rc, w2['turn'], w2['delivered'], w2['state']), (3, 2, True, 'working'), w2)
        rc, p3 = self.finish_script(holder)
        self.assertEqual((rc, p3['turn'], p3['delivered']), (3, 2, True), p3)

    def test_41_ready_overtaken_by_a_prompt_writes_nothing(self):
        cond = self.start_fake_terminal('cond-p41')
        run_dir = self.make_run('preadyrace')
        rc, data, fdir, _ = self.start_agent(run_dir, cond, 'Y1-1')
        self.assertEqual(rc, 0, data)
        # A ready check begins on turn 0 and stops at its first look; it runs out of time meanwhile.
        env, park, parked = self.park_wrapper(run_dir, 'ready', 'get')
        ready = self.spawn_script('ready', '--run', str(run_dir), '--id', 'Y1-1', '--timeout', '3000',
                                  conductor=cond, env_extra=env)
        self.assertTrue(self.wait_file(parked))
        rc, p1 = self.prompt(run_dir, cond, 'Y1-1', 'hold', '--timeout', '8000')
        self.assertEqual((rc, p1['delivered'], p1['turn'], p1['state']), (3, True, 1, 'working'), p1)
        park.unlink()
        rc, r = self.finish_script(ready)
        self.assertEqual((rc, r['error']['code']), (64, 'turn_open'), r)
        w = self.worker(run_dir, 'Y1-1')
        self.assertEqual((w['turn'], w['state'], w['delivered']), (1, 'working', True))
        rc, again = self.prompt(run_dir, cond, 'Y1-1', 'work')
        self.assertEqual((rc, again['error']['code']), (64, 'turn_open'), again)

    def test_42_concurrent_readiness_results_stay_readiness(self):
        cond = self.start_fake_terminal('cond-p42')
        run_dir = self.make_run('preadypair')
        rc, data, fdir, _ = self.start_agent(run_dir, cond, 'Q1-1')
        self.assertEqual(rc, 0, data)
        # Ready A runs out of time at its first look, writes starting, and stops right after that write,
        # at its next registry read. Ready B then writes ready.
        catpark, catparked = run_dir / 'cat.park', run_dir / 'cat.parked'
        env, hpark, hparked = self.park_wrapper(run_dir, 'slowready', 'get')
        bin_dir = Path(env['PATH'].split(':')[0])
        catpark.touch()
        (bin_dir / 'cat').write_text(
            '#!/usr/bin/env bash\n'
            f'if [[ ${{1:-}} == */workers.json ]] && [ -e {shlex.quote(str(catpark))} ] &&\n'
            '  grep -q -E \'"state": *"starting"\' "$1"; then\n'
            f'  : > {shlex.quote(str(catparked))}\n'
            f'  while [ -e {shlex.quote(str(catpark))} ]; do sleep 0.1; done\n'
            'fi\n'
            f'exec {shlex.quote(shutil.which("cat"))} "$@"\n')
        (bin_dir / 'cat').chmod(0o755)
        slow = self.spawn_script('ready', '--run', str(run_dir), '--id', 'Q1-1', '--timeout', '100',
                                 conductor=cond, env_extra=env)
        self.assertTrue(self.wait_file(hparked))
        time.sleep(0.3)
        hpark.unlink()
        self.assertTrue(self.wait_file(catparked))
        self.assertEqual(self.worker(run_dir, 'Q1-1')['state'], 'starting')
        rc, rb = self.run_script('ready', '--run', str(run_dir), '--id', 'Q1-1', conductor=cond)
        self.assertEqual((rc, rb['state']), (0, 'ready'), rb)
        # A keeps its own readiness result (3, out of time): the worker is not gone.
        catpark.unlink()
        rc, ra = self.finish_script(slow)
        self.assertEqual(rc, 3, ra)
        self.assertNotEqual(ra.get('agent_status'), 'gone', ra)
        self.assertEqual(self.worker(run_dir, 'Q1-1')['state'], 'ready')
        rc, p1 = self.prompt(run_dir, cond, 'Q1-1', 'work')
        self.assertEqual((rc, p1['turn']), (0, 1), p1)

    def test_43_herdr_tui_entries_reported_and_left_alone(self):
        cond = self.start_fake_terminal('cond-h43', {'herdr.space': 'sp-h43'})
        run_dir = self.make_run('herdrmix')
        cmd = self.write_cmd(run_dir, 'hc1', 'sleep 300\n')
        rc, hc_w = self.run_script(
            'launch', '--run', str(run_dir), '--id', 'HC1-1', '--label', 'HC1 plain',
            '--cwd', str(run_dir), '--harness', 'plain', '--cmd-file', str(cmd),
            conductor=cond,
        )
        self.assertEqual(rc, 0, hc_w)
        hc_pane = hc_w['pane_id']
        self.addCleanup(self.cleanup_terminal, hc_pane)
        hc_pgid = hc_w['pgid']
        self.addCleanup(lambda: (os.killpg(hc_pgid, signal.SIGKILL) if pgid_alive(hc_pgid) else None))

        # Simulate a live Herdr TUI mode A worker's process group (in its own session/group).
        herdr_proc = subprocess.Popen(
            ['sleep', '300'],
            start_new_session=True,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        herdr_pgid = herdr_proc.pid
        herdr_lstart = proc_start(herdr_pgid)
        self.assertIsNotNone(herdr_lstart)

        def cleanup_herdr_proc():
            try:
                os.killpg(herdr_pgid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            try:
                herdr_proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass

        self.addCleanup(cleanup_herdr_proc)

        out_dir = run_dir / 'out'
        out_dir.mkdir(exist_ok=True)
        (out_dir / 'HA1-1.started').write_text(json.dumps({
            'token': 'deadbeefcafe',
            'supervisor_pid': herdr_pgid,
            'supervisor_start': herdr_lstart,
            'pgid': herdr_pgid,
            'leader_start': herdr_lstart,
        }) + '\n')

        ha_entry = {
            'id': 'HA1-1',
            'label': 'HA1 plain',
            'harness': 'plain',
            'mode': 'A',
            'agent_name': 'herdrmix-0000-ha1-1-plain',
            'checkout': str(run_dir.resolve()),
            'cmd_file': str(cmd),
            'runner': str(out_dir / 'HA1-1.sh'),
            'out_log': str(out_dir / 'HA1-1.log'),
            'out_err': None,
            'token': 'deadbeefcafe',
            'pgid': herdr_pgid,
            'leader_start': herdr_lstart,
            'state': 'running',
            'exit_code': None,
            'stop_signal': None,
            'started_at': '2026-12-13T10:00:00+01:00',
            'ended_at': None,
            'finished_at': None,
            'shown': None,
            'workspace_id': 'w1',
            'tab_id': 'w1:t1',
            'pane_id': 'w1:p1',
            'terminal_id': 'herdr-term-a1',
        }
        hb_entry = {
            'id': 'HB1-1',
            'label': 'HB1 codex',
            'harness': 'codex',
            'mode': 'B',
            'agent_name': 'herdrmix-0000-hb1-1-codex',
            'checkout': str(run_dir.resolve()),
            'report': str(out_dir / 'HB1-1' / 'report.md'),
            'session_id': None,
            'state': 'working',
            'turn': 1,
            'delivered': True,
            'report_turn': None,
            'report_snapshot': 'absent',
            'prompted_at': '2026-12-13T10:00:00+01:00',
            'started_at': '2026-12-13T10:00:00+01:00',
            'started_ms': 1797152400000,
            'workspace_id': 'w1',
            'tab_id': 'w1:t2',
            'pane_id': 'w1:p2',
            'terminal_id': 'herdr-term-b1',
        }
        hc0_entry = {
            'id': 'HC0-1',
            'label': 'HC0 claude',
            'harness': 'claude',
            'mode': 'B',
            'agent_name': 'herdrmix-0000-hc0-1-claude',
            'checkout': str(run_dir.resolve()),
            'report': str(out_dir / 'HC0-1' / 'report.md'),
            'session_id': None,
            'state': 'closed',
            'turn': 1,
            'delivered': True,
            'report_turn': 1,
            'report_snapshot': 'absent',
            'prompted_at': '2026-12-13T09:00:00+01:00',
            'started_at': '2026-12-13T09:00:00+01:00',
            'started_ms': 1797148800000,
            'workspace_id': 'w1',
            'tab_id': 'w1:t0',
            'pane_id': 'w1:p0',
            'terminal_id': 'herdr-term-c0',
        }

        reg_path = run_dir / 'workers.json'
        reg = json.loads(reg_path.read_text())
        reg['workers'] = [hc0_entry, ha_entry, hb_entry] + reg['workers']
        reg_path.write_text(json.dumps(reg))

        # status reports open Herdr TUI entries as route=herdr without probing hc, and keeps closed entries live=null.
        rc, st = self.run_script('status', '--run', str(run_dir), conductor=cond)
        self.assertEqual(rc, 0, st)
        by_id = {w['id']: w for w in st['workers']}
        self.assertEqual(by_id['HA1-1']['live']['route'], 'herdr', by_id['HA1-1'])
        self.assertIsNone(by_id['HA1-1']['live']['pane_present'])
        self.assertEqual(by_id['HB1-1']['live']['route'], 'herdr', by_id['HB1-1'])
        self.assertIsNone(by_id['HB1-1']['live']['pane_present'])
        self.assertIsNone(by_id['HC0-1']['live'])
        self.assertIs(by_id['HC1-1']['live']['pane_present'], True)

        # wait refuses both open Herdr TUI entries (64 herdr_worker) and leaves them untouched.
        rc, wa = self.run_script('wait', '--run', str(run_dir), '--id', 'HA1-1', '--timeout', '2000', conductor=cond)
        self.assertEqual((rc, wa['error']['code']), (64, 'herdr_worker'), wa)
        rc, wb = self.run_script('wait', '--run', str(run_dir), '--id', 'HB1-1', '--timeout', '2000', '--grace', '0', conductor=cond)
        self.assertEqual((rc, wb['error']['code']), (64, 'herdr_worker'), wb)
        self.assertTrue(pgid_alive(herdr_pgid))
        self.assertEqual(self.worker(run_dir, 'HA1-1'), ha_entry)
        self.assertEqual(self.worker(run_dir, 'HB1-1'), hb_entry)

        # close --id refuses open Herdr entries without killing or changing them; already-closed stays ok.
        rc, ca = self.run_script('close', '--run', str(run_dir), '--id', 'HA1-1', conductor=cond)
        self.assertEqual((rc, ca['error']['code'], ca['route'], ca['pane_closed'], ca['worker']),
                         (64, 'herdr_worker', 'herdr', False, 'herdr_worker'), ca)
        rc, cb = self.run_script('close', '--run', str(run_dir), '--id', 'HB1-1', conductor=cond)
        self.assertEqual((rc, cb['error']['code'], cb['route'], cb['pane_closed'], cb['worker']),
                         (64, 'herdr_worker', 'herdr', False, 'herdr_worker'), cb)
        rc, c0 = self.run_script('close', '--run', str(run_dir), '--id', 'HC0-1', conductor=cond)
        self.assertEqual((rc, c0.get('already_closed')), (0, True), c0)
        self.assertTrue(pgid_alive(herdr_pgid))
        self.assertEqual(self.worker(run_dir, 'HA1-1'), ha_entry)
        self.assertEqual(self.worker(run_dir, 'HB1-1'), hb_entry)

        # close --all closes hc workers, leaves live Herdr workers alive and unchanged, and reports them (exit 1).
        rc, call = self.run_script('close', '--run', str(run_dir), '--all', conductor=cond, timeout=60)
        self.assertEqual((rc, call['error']['code']), (1, 'herdr_worker'), call)
        cby = {w['id']: w for w in call['workers']}
        self.assertEqual((cby['HC1-1']['state'], cby['HC1-1']['pane_closed']), ('closed', True), cby['HC1-1'])
        self.assertEqual((cby['HC0-1']['state'], cby['HC0-1'].get('already_closed')), ('closed', True), cby['HC0-1'])
        self.assertNotIn('error', cby['HC0-1'])
        self.assertEqual((cby['HA1-1']['state'], cby['HA1-1']['route'], cby['HA1-1']['pane_closed'],
                          cby['HA1-1']['worker'], cby['HA1-1']['error']['code']),
                         ('running', 'herdr', False, 'herdr_worker', 'herdr_worker'), cby['HA1-1'])
        self.assertEqual((cby['HB1-1']['state'], cby['HB1-1']['route'], cby['HB1-1']['pane_closed'],
                          cby['HB1-1']['worker'], cby['HB1-1']['error']['code']),
                         ('working', 'herdr', False, 'herdr_worker', 'herdr_worker'), cby['HB1-1'])
        self.assertTrue(pgid_alive(herdr_pgid))
        self.assertEqual(self.worker(run_dir, 'HA1-1'), ha_entry)
        self.assertEqual(self.worker(run_dir, 'HB1-1'), hb_entry)
        self.assertEqual(self.worker(run_dir, 'HC0-1'), hc0_entry)
        self.assertEqual(self.worker(run_dir, 'HC1-1')['state'], 'closed')
        self.assertNotEqual(self.hc('get', '--json', hc_pane, check=False).returncode, 0)

        # Once all Herdr entries in a mixed registry are closed, close --all exits 0 cleanly.
        reg2 = json.loads(reg_path.read_text())
        for w in reg2['workers']:
            if w['id'] in ('HA1-1', 'HB1-1'):
                w['state'] = 'closed'
        reg_path.write_text(json.dumps(reg2))
        rc, call2 = self.run_script('close', '--run', str(run_dir), '--all', conductor=cond)
        self.assertEqual(rc, 0, call2)
        self.assertTrue(all(w.get('already_closed') is True for w in call2['workers']))


if __name__ == '__main__':
    unittest.main()
