#!/usr/bin/env python3
"""Reproducible pony vs pi vs opencode micro-benchmark.

Measures, with isolated configs and a local mock OpenAI-compatible SSE server:
  * CLI startup (`--version`) wall time and peak RSS
  * one-shot simple prompt wall time, peak RSS, HTTP request count and bytes

The server returns a fixed `OK` stream. No tool calls are executed and no
external network/latency is involved. Results depend on the host and installed
versions; see the Benchmark section in README.md for the reference run.

Usage: python3 tools/bench.py [--start-runs N] [--turn-runs N]
Requires: python3 (benchmark only; pony itself has no Python dependency).
"""
import argparse
import http.server
import json
import os
import pathlib
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time

PN_BIN = os.path.realpath(os.path.join(os.path.dirname(__file__), '..', 'bin', 'pony'))


class MockHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get('content-length', '0') or 0)
        self.rfile.read(length)
        self.server.requests.append((self.path, length))
        payload = (
            'data: {"id":"b1","object":"chat.completion.chunk","created":1,"model":"mock",'
            '"choices":[{"index":0,"delta":{"role":"assistant","content":"OK"},"finish_reason":null}]}\n\n'
            'data: {"id":"b1","object":"chat.completion.chunk","created":1,"model":"mock",'
            '"choices":[{"index":0,"delta":{},"finish_reason":"stop"}],'
            '"usage":{"prompt_tokens":10,"completion_tokens":1}}\n\n'
            'data: [DONE]\n\n'
        ).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        self.server.requests.append((self.path, 0))
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', '2')
        self.end_headers()
        self.wfile.write(b'{}')


def pid_tree_rss_kb(root_pid):
    total = 0
    seen = set()
    stack = [root_pid]
    while stack:
        pid = stack.pop()
        if pid in seen:
            continue
        seen.add(pid)
        try:
            with open(f'/proc/{pid}/status') as f:
                for line in f:
                    if line.startswith('VmRSS:'):
                        total += int(line.split()[1])
                        break
        except OSError:
            pass
        try:
            for tid in os.listdir(f'/proc/{pid}/task'):
                try:
                    with open(f'/proc/{pid}/task/{tid}/children') as f:
                        stack.extend(int(x) for x in f.read().split())
                except OSError:
                    pass
        except OSError:
            pass
    return total


class Tool:
    def __init__(self, name, version_cmd, turn_cmd, env_builder):
        self.name = name
        self.version_cmd = version_cmd
        self.turn_cmd = turn_cmd
        self.env_builder = env_builder


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--start-runs', type=int, default=12)
    ap.add_argument('--turn-runs', type=int, default=7)
    args = ap.parse_args()

    for cmd in ('pi', 'opencode'):
        if not shutil.which(cmd):
            sys.exit(f'benchmark: command not found: {cmd}')

    work = tempfile.mkdtemp(prefix='pony-bench-')
    project = os.path.join(work, 'project')
    os.makedirs(project)

    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), MockHandler)
    server.requests = []
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f'http://127.0.0.1:{server.server_address[1]}/v1'

    base_env = {k: v for k, v in os.environ.items()
                if not k.startswith(('PONY_', 'XDG_', 'PI_', 'OPENCODE_'))}

    def write_configs(root):
        os.makedirs(root + '/pi', exist_ok=True)
        os.makedirs(root + '/oc/opencode', exist_ok=True)
        os.makedirs(root + '/pony', exist_ok=True)
        os.makedirs(root + '/home', exist_ok=True)
        pathlib.Path(root + '/pi/models.json').write_text(json.dumps({
            'providers': {'bench': {
                'baseUrl': url,
                'api': 'openai-completions',
                'apiKey': 'test',
                'models': [{'id': 'mock', 'name': 'Mock', 'contextWindow': 8192, 'maxTokens': 1024}],
            }}
        }))
        pathlib.Path(root + '/oc/opencode/opencode.json').write_text(json.dumps({
            '$schema': 'https://opencode.ai/config.json',
            'providers': {'bench': {
                'name': 'bench',
                'package': 'aisdk:@ai-sdk/openai-compatible',
                'settings': {'baseURL': url, 'apiKey': 'test'},
                'models': {'mock': {
                    'name': 'Mock',
                    'capabilities': {'tools': True, 'input': ['text'], 'output': ['text']},
                    'limit': {'context': 8192, 'output': 1024},
                }},
            }},
        }))
        pathlib.Path(root + '/pony/pony.conf').write_text(
            'PONY_PROVIDER="openai"\nPONY_MODEL="mock"\n'
            f'PONY_API_BASE="{url}"\nPONY_API_KEY="test"\n'
            'PONY_COLOR="never"\nPONY_SKILLS="off"\nPONY_AGENTS="off"\n'
        )

    def env_for(tool, root):
        env = base_env.copy()
        env['HOME'] = root + '/home'
        if tool == 'pony':
            env.update({
                'PONY_HOME': root + '/pony',
                'PONY_DATA_DIR': root + '/data',
                'PONY_SESSIONS_DIR': root + '/sessions',
            })
        elif tool == 'pi':
            env.update({
                'PI_CODING_AGENT_DIR': root + '/pi',
                'PI_OFFLINE': '1',
                'PI_SKIP_VERSION_CHECK': '1',
                'PI_TELEMETRY': '0',
            })
        else:
            env.update({
                'XDG_CONFIG_HOME': root + '/oc',
                'XDG_DATA_HOME': root + '/data',
                'XDG_CACHE_HOME': root + '/cache',
                'XDG_STATE_HOME': root + '/state',
            })
        return env

    def commands(tool):
        if tool == 'pony':
            version = [PN_BIN, '--version']
            turn = [PN_BIN, '--no-session-output', '-q', '-p', 'hi']
        elif tool == 'pi':
            version = ['pi', '--version']
            turn = [
                'pi', '--provider', 'bench', '--model', 'bench/mock', '--api-key', 'test',
                '-p', 'hi', '--no-session', '--no-skills', '--no-context-files',
                '--no-mcp', '--offline',
            ]
        else:
            version = ['opencode', '--version']
            turn = [
                'opencode', 'run', '--standalone', '-m', 'bench/mock',
                '--format', 'default', '--title', 'bench', 'hi',
            ]
        return version, turn

    pyexe = os.path.realpath(sys.executable)

    def run_once(tool, mode, idx):
        root = os.path.join(work, f'{tool}-{mode}-{idx}')
        write_configs(root)
        env = env_for(tool, root)
        version_cmd, turn_cmd = commands(tool)
        cmd = version_cmd if mode == 'version' else turn_cmd
        out_path, err_path = root + '/stdout', root + '/stderr'
        server.requests.clear()
        t0 = time.perf_counter()
        with open(out_path, 'wb') as out_f, open(err_path, 'wb') as err_f:
            proc = subprocess.Popen(
                cmd, env=env, cwd=project, stdin=subprocess.DEVNULL,
                stdout=out_f, stderr=err_f, start_new_session=True,
            )
            stop = False
            peak = 0

            def sampler():
                nonlocal peak
                while not stop:
                    try:
                        if os.path.realpath(f'/proc/{proc.pid}/exe') != pyexe:
                            rss = pid_tree_rss_kb(proc.pid)
                            if rss > peak:
                                peak = rss
                    except OSError:
                        pass
                    time.sleep(0.0005)

            th = threading.Thread(target=sampler, daemon=True)
            th.start()
            timed_out = False
            while True:
                got, status, _ = os.wait4(proc.pid, os.WNOHANG)
                if got == proc.pid:
                    break
                if time.monotonic() - t0 > 60:
                    timed_out = True
                    try:
                        os.killpg(proc.pid, 9)
                    except OSError:
                        pass
                    got, status, _ = os.wait4(proc.pid, 0)
                    break
                time.sleep(0.002)
            dt = time.perf_counter() - t0
            stop = True
            th.join()
            proc.returncode = os.waitstatus_to_exitcode(status)
        out = open(out_path, 'rb').read().decode('utf-8', 'replace')
        err = open(err_path, 'rb').read().decode('utf-8', 'replace')
        reqs = list(server.requests)
        return {
            'rc': proc.returncode,
            'timed_out': timed_out,
            'ms': dt * 1000,
            'rss_mb': peak / 1024,
            'requests': len(reqs),
            'request_bytes': sum(n for _, n in reqs),
            'ok': out.strip() == 'OK',
            'out': out[:120],
            'err': err[:200],
        }

    results = {}
    for tool in ('pony', 'pi', 'opencode'):
        for mode in ('version', 'turn'):
            n = args.start_runs if mode == 'version' else args.turn_runs
            rows = []
            for i in range(n):
                row = run_once(tool, mode, i)
                if row['rc'] != 0 or row['timed_out']:
                    print(f"warning: {tool} {mode} run {i}: rc={row['rc']} "
                          f"timeout={row['timed_out']} err={row['err']!r}", file=sys.stderr)
                rows.append(row)
            results[f'{tool}.{mode}'] = {
                'runs': n,
                'time_ms_median': statistics.median(r['ms'] for r in rows),
                'time_ms_min': min(r['ms'] for r in rows),
                'time_ms_max': max(r['ms'] for r in rows),
                'rss_mb_median': statistics.median(r['rss_mb'] for r in rows),
                'requests': sorted(set(r['requests'] for r in rows)),
                'request_bytes': sorted(set(r['request_bytes'] for r in rows)),
                'rc': sorted(set(r['rc'] for r in rows)),
                'ok': all(r['ok'] for r in rows) if mode == 'turn' else rows[0]['out'].strip(),
            }
            shutil.rmtree(os.path.join(work, f'{tool}-{mode}-*'), ignore_errors=True)

    server.shutdown()
    shutil.rmtree(work, ignore_errors=True)

    print(json.dumps(results, indent=2))
    print('\nmarkdown summary:\n')
    hdr = ['metric', 'pony', 'pi', 'opencode']
    rows = [
        ['CLI startup median ms', *[f"{results[t + '.version']['time_ms_median']:.1f}" for t in ('pony', 'pi', 'opencode')]],
        ['CLI startup RSS MB', *[f"{results[t + '.version']['rss_mb_median']:.1f}" for t in ('pony', 'pi', 'opencode')]],
        ['one-shot turn median ms', *[f"{results[t + '.turn']['time_ms_median']:.1f}" for t in ('pony', 'pi', 'opencode')]],
        ['one-shot turn RSS MB', *[f"{results[t + '.turn']['rss_mb_median']:.1f}" for t in ('pony', 'pi', 'opencode')]],
        ['requests per turn', *[','.join(map(str, results[t + '.turn']['requests'])) for t in ('pony', 'pi', 'opencode')]],
        ['request bytes', *[','.join(map(str, results[t + '.turn']['request_bytes'])) for t in ('pony', 'pi', 'opencode')]],
    ]
    print('| ' + ' | '.join(hdr) + ' |')
    print('|' + '|'.join(['---'] * len(hdr)) + '|')
    for row in rows:
        print('| ' + ' | '.join(row) + ' |')


if __name__ == '__main__':
    main()
