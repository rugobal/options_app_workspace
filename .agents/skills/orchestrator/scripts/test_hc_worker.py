#!/usr/bin/env python3
"""CLI tests for hc-worker.sh (common parts and mode A) against an isolated hc session.

Run: python3 .agents/skills/orchestrator/scripts/test_hc_worker.py
"""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True

SCRIPT = Path(__file__).with_name('hc-worker.sh')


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

    def run_script(self, *args, conductor=None, timeout=30):
        env = self.base_env.copy()
        if conductor is not None:
            env['HC_TERMINAL_ID'] = conductor
        res = subprocess.run([str(SCRIPT), *args], env=env, capture_output=True, text=True, timeout=timeout)
        self.assertEqual(res.stderr, '', f'unexpected stderr for {args}: {res.stderr!r}')
        lines = [ln for ln in res.stdout.splitlines() if ln.strip()]
        self.assertEqual(len(lines), 1, f'expected one JSON line for {args}, got stdout={res.stdout!r}')
        data = json.loads(lines[0])
        self.assertEqual(data.get('ok'), res.returncode == 0, f'ok mismatch: rc={res.returncode} data={data}')
        return res.returncode, data

    def test_01_no_terminal_and_mode_b_not_built(self):
        rc, data = self.run_script('status', '--run', str(self.tmp), conductor=None)
        self.assertEqual(rc, 2)
        self.assertEqual(data['error']['code'], 'not_in_hc')
        self.assertIn('dispatch with background Bash instead', data['error']['message'])

        for sub in ('start', 'ready', 'keys', 'prompt', 'mcp'):
            with self.subTest(sub=sub):
                rc, data = self.run_script(sub, '--run', str(self.tmp), conductor='t1')
                self.assertEqual(rc, 64)
                self.assertEqual(data['error']['code'], 'not_built')

    def test_02_first_launch_conductor_in_space(self):
        cond = self.start_fake_terminal('cond-sp', {'herdr.space': 'sp-alpha'})
        run_dir = self.make_run('inspace')
        run_real = str(run_dir.resolve())
        run_tag = hashlib.sha1(run_real.encode()).hexdigest()[:4]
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
        self.assertEqual(data['space'], 'sp-alpha')
        self.assertEqual(data['tab_id'], f'orch-{run_tag}-T1-1')
        self.assertIs(data['tab_named'], False)
        self.assertEqual(data['state'], 'running')
        self.assertIs(data['reported'], True)
        self.assertNotIn('token', data)
        self.assertNotIn('hc_scope', data)

        pane = data['pane_id']
        tpid = data['terminal_pid']
        self.assertIsInstance(tpid, int)

        # Worker terminal carries run labels and conductor's space.
        term = self.hc_json('get', '--json', pane)
        self.assertEqual(term['state'], 'live')
        self.assertEqual(term['pid'], tpid)
        self.assertEqual(term['labels'].get('orch.run'), run_tag)
        self.assertEqual(term['labels'].get('orch.id'), 'T1-1')
        self.assertEqual(term['labels'].get('herdr.space'), 'sp-alpha')
        self.assertEqual(term['labels'].get('herdr.tab'), f'orch-{run_tag}-T1-1')
        self.assertEqual(term['status']['state'], 'working')
        self.assertEqual(term['status']['app'], 'claude-code')
        self.assertEqual(term['status']['msg'], 'T1 claude high')

        # Conductor got pinned.
        cond_term = self.hc_json('get', '--json', cond)
        self.assertEqual(cond_term['labels'].get('herdr.pinned'), '1')

        # Registry recorded space, conductor, and worker.
        reg = json.loads((run_dir / 'workers.json').read_text())
        self.assertEqual(reg['run'], run_real)
        self.assertEqual(reg['space'], 'sp-alpha')
        self.assertEqual(reg['conductor'], cond)
        self.assertEqual(len(reg['workers']), 1)
        self.assertIs(reg['workers'][0]['tab_named'], False)

        # status reports hc live fields + supervisor_alive + pane_present.
        rc, st = self.run_script('status', '--run', str(run_dir), conductor=cond)
        self.assertEqual(rc, 0)
        self.assertEqual(st['space'], 'sp-alpha')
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
        self.addCleanup(lambda: os.kill(det_pid, 9) if proc_alive(det_pid) else None)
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


if __name__ == '__main__':
    unittest.main()
