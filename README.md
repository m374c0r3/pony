# 🦄 pony

**A tiny, portable general-purpose agent harness written in pure POSIX sh + AWK.**

`pony` is a complete terminal agent in under 1 MB: an agent loop,
streaming OpenAI-compatible and Anthropic APIs, native tool calling, JSONL
sessions, a UTF-8-aware line-oriented TUI, build/plan/btw modes, context
compaction, `/goal`, background jobs, secrets, session search, and extensible
configuration written as ordinary shell. No Node, Python, jq, or build step at
runtime.

[![License: GPLv3 ∧ FAIWL](https://img.shields.io/badge/license-GPLv3%20%E2%88%A7%20FAIWL-blue)](https://github.com/m374c0r3/faiwl)
[![Runtime: POSIX sh + AWK](https://img.shields.io/badge/runtime-POSIX%20sh%20%2B%20AWK-brightgreen)](#requirements)
[![Tests: 970](https://img.shields.io/badge/tests-970%20passing-brightgreen)](#tests)

## Benchmark

Local mock-server benchmark (`python3 tools/bench.py`; 12 cold starts, 7
one-shot turns, medians, no external network). Linux 7.3.4 x86_64, AMD Ryzen
AI 9 H 365, Node v26.13.0, pony 0.68.0, pi 1.5.2, opencode v2.5.1:

| Metric | pony 0.68.0 | pi 1.5.2 | opencode v2.5.1 |
|---|---:|---:|---:|
| CLI startup median | **2.8 ms** | 128.7 ms | 52.5 ms |
| CLI startup RSS | **1.4 MB** | 101.6 MB | 91.4 MB |
| One-shot turn median | **61.9 ms** | 192.3 ms | 606.2 ms |
| One-shot turn RSS | **21.6 MB** | 116.7 MB | 413.4 MB |
| HTTP requests / turn | 1 | 1 | 1 |
| Request bytes | 8021 | 5477 | 20497 |

Pony is ~46× faster to start than pi and ~19× faster than opencode, with
~3.1× and ~9.8× faster mock turns respectively. Latency excludes real model
time; pi runs offline without session/skills/context/MCP, opencode runs
standalone with `--title bench`, and pony runs `--no-session-output -q`.

```text
🦄 build [high] > refactor the parser and run the tests
[reasoning] ...
[content] Done. All checks pass.
[end] 1280 ms | iter 2/off | calls 3/off | in 8200/off | out 420/off
[total] 12800 ms | iter 5/off | calls 7/off | in 16400/off | out 840/off | context 8200/262144
```

## Highlights

- **Pure POSIX runtime** — `dash`, `busybox ash`, `bash`, `ksh`, `mawk`,
  `gawk`, `busybox awk`, plus `curl` or `wget`. No runtime dependencies.
- **Small and fast** — ~12.7k lines of sh/AWK in under 1 MB; measured CLI
  startup ~2.8 ms and a one-shot mock turn ~62 ms / 22 MB RSS.
- **Unified-memory friendly** — the harness stays tiny (under 1 MB on disk,
  a few MB at idle, ~21 MB RSS for an active turn), leaving more unified
  memory available for local models on laptops such as Apple Silicon, AMD
  Ryzen AI, and Snapdragon X instead of spending it on runtime overhead.
- **Provider-agnostic** — OpenAI-compatible endpoints (llama.cpp, Ollama,
  vLLM, OpenRouter, …), Anthropic Messages API, and a scripted mock provider.
- **Complete agent loop** — parallel tool calls, ordered results, rollback of
  unfinished batches, interrupt handling, strict per-turn limits.
- **Rich tools** — files, search, patches, shell, web, todos, skills,
  sessions, secrets, inter-session messages, shared `PONY_*` globals, and
  runtime control through a `pony` tool.
- **Sessions** — 6-character ids, JSONL persistence, titles, resume, global
  and per-directory lists, export/import, search/read, and pid tracking.
- **TUI** — mascot prompt, history, model/variant switching, slash commands,
  external editor, session refresh/follow, background-result wake-up.
- **Modes** — `build`, read-only `plan`, and side-question `btw` without
  saving the answer.
- **Context management** — automatic/manual compaction, registered context
  limits, `AGENTS.md`/`AGENT.md` hierarchy injection, and replaceable prompts.
- **Safe automation** — background jobs with deferred results, process-tree
  cancellation, scoped secrets with output scrubbing, atomic file/meta writes,
  and configurable byte/time/result caps.

## Use cases

- **Unified-memory laptops** — run the harness alongside local models
  (llama.cpp, Ollama, vLLM) without giving 100–400 MB of unified memory to a
  Node/native runtime; pony uses ~21 MB RSS during an active turn, leaving
  more memory for the model itself on Apple Silicon, AMD Ryzen AI, Snapdragon
  X, and similar machines.
- **Edge, rescue, and minimal Linux** — Raspberry Pi, Alpine, initramfs,
  BusyBox rescue shells, routers, and tiny containers where only POSIX
  `sh`/`awk` and `curl`/`wget` exist. Run with `busybox sh ./bin/pony`; no
  package manager, Node, Python, or build step is required.
- **Homelab and sysadmin assistant** — local-LLM workflows beyond coding:
  inspect services and logs, summarize documents, query HTTP APIs, manage
  files, and run guarded shell actions with explicit timeouts and per-turn
  limits. `plan` mode gives read-only analysis, `-q` gives machine-friendly
  output, and secrets stay in a local store.
- **Air-gapped and privacy-first setups** — point pony at a local endpoint,
  keep sessions/API responses on disk, and use the mock provider for offline
  development and reproducible tests. No telemetry or hosted runtime is
  involved.
- **Multi-session and multi-agent workflows** — send messages between pony
  sessions with `message`, share `PONY_*` globals, search/read past sessions,
  and compose delayed or repeating actions with background `exec sleep` plus
  self-messages. `/goal` adds reviewer-driven autonomous rounds, while
  background results wake idle TUI sessions automatically.
- **Automation, CI, and embedded agent labs** — use `-p`, stdin pipes,
  `--no-session-output -q`, strict token/tool/iteration limits, and JSONL
  input events for scripted jobs; extend pony with shell hooks, custom tools,
  skills, and `AGENTS.md` to build a domain-specific agent without leaving
  POSIX shell.

## Requirements

```text
sh            POSIX sh: dash / busybox ash / bash / ksh
awk           mawk / gawk / busybox awk
curl or wget
```

Standard POSIX utilities (`sed`, `grep`, `find`, `sort`, `head`, `tail`, `wc`,
`ls`, `mkdir`, `mv`, `cp`, `rm`, `mktemp`, `date`, `stat`, `od`) are used where
available. The TUI line editor uses `stty` + `dd` and falls back to plain
`read`. Python 3 is needed only for the optional benchmark driver.

## Installation

```sh
git clone https://github.com/m374c0r3/pony.git pony
cd pony
chmod +x bin/pony
./bin/pony --install
./bin/pony --init
```

`--install` (alias `--link`) creates a no-sudo symlink to `bin/pony` in the
best writable directory from `PATH`, preferring `~/.local/bin` or `~/bin`.

`--init` creates `~/.pony` with private permissions (`700` directories,
`600` config/history files): `pony.conf`, `providers.conf`, `models.conf`,
`AGENTS.md`, `extensions/`, `skills/`, `systems/`, `secrets/`, `sessions/`, `bg/`,
`exports/`, `cache/`, and `history`. Existing files are preserved; permissions
are repaired and every path is reported as `<path> (created|exist|fixed)`.
`--clean` removes runtime data (`sessions/`, `bg/`, `exports/`, `cache/`,
`history`) and stops running background jobs, while keeping configuration,
extensions, skills, systems, secrets and `AGENTS.md`. `--purge` removes the entire
`$PONY_HOME` layout as well as configured data/secrets directories and any
`pony` symlink in `PATH` pointing to this installation, returning to the
state from before `--init`.

Run without installing via `./bin/pony` or, on minimal systems, `busybox sh
./bin/pony`. `PONY_HOME` is the unified config/state directory (`~/.pony` by
default); `PONY_DATA_DIR` defaults to it.

## Quick start

```sh
export OPENAI_API_KEY=sk-...
pony -p "what files are in this project?"

# Any OpenAI-compatible endpoint
pony --provider openai --api-base http://127.0.0.1:8080/v1 \
  -m qwen3-coder -p "read main.c and explain it"

# Anthropic
pony --provider anthropic -m claude-sonnet-4-5 -p "fix the failing test"

# Interactive TUI, stdin prompts, resume, side question
pony
cat error.log | pony -p -
pony -s latest
pony -s latest -b "what changed?"
```

## Configuration

Configuration is shell code. Load order (later wins): built-in defaults →
`~/.pony/pony.conf` → project `.pony/pony.conf` → `-c FILE` → extensions →
`PONY_*` environment → CLI options.

```sh
# ~/.pony/pony.conf
PONY_PROVIDER="openai"
PONY_MODEL="qwen3-coder"
PONY_API_BASE="http://127.0.0.1:8080/v1"
PONY_COMPACT="auto"

model_variant "qwen3-coder" high '{"reasoningEffort":"high"}'
model_variant "qwen3-coder" off  '{"reasoningEffort":"none"}'
```

`AGENTS.md` (and the common alias `AGENT.md`) is loaded automatically unless
`PONY_AGENTS=off`: global `$PONY_HOME/AGENTS.md`, ancestor directories up to
the working directory, and the nearest nested file for paths touched by tools.
`AGENTS.md` wins over `AGENT.md` in the same directory.

See [`config/pony.conf`](config/pony.conf) for the complete annotated reference.
`include` resolves paths relative to the including file, supports directories,
and guards against cycles.

### Providers, models, variants

```sh
provider_register lab openai "http://llm.lan:8080/v1" "" 0
model_register qwen-coder lab "qwen3-coder" 262144 32768 "lab GPU"

model_variant "qwen-coder" high '{"reasoningEffort":"high"}'
model_variant "qwen-coder" off  '{"reasoningEffort":"none"}'
model_variant_effort "qwen-coder"   # low/medium/high/xhigh/off
```

Select with `--variant NAME`, `-m 'MODEL#VARIANT'`, `PONY_VARIANT`,
`/variant` in the TUI, or Ctrl-T to cycle. Explicit CLI options override
restored session metadata.

## Tools

- **Files:** `read` (text or media), `write`, `edit`, `patch`, `ls`, `grep`,
  `glob`.
- **Shell:** `exec` with timeout and `background: true`; `cancel` stops
  background job trees.
- **Web:** `webfetch` (`text`/`markdown`/`html`) and `websearch`.
- **Sessions:** `session_search`, `session_read`, `session_interrupt`.
- **Agent state:** `todowrite`, `skill`, `request_secret`, `message` (send to
  self or other sessions), `globals` (get/set/unset internal `PONY_*` vars),
  and `pony` runtime control (`command`, `reload`, `compact`, `model`,
  `variant`, `provider`, `mode`, `limit`, `title`, `status`, `state`,
  `params`, `tools`, `system`, `vars`, `revert`, `send`, `ps`). `/state`
  prints the same runtime snapshot that is written to `<id>.state`.

Multiple tool calls in one assistant message run in parallel with isolated
`${PN_TOOL_TMP:-$PN_TMP}` scratch directories; results are stored in original
call order. `pony` runs inline so runtime switches persist.

## Modes

- **build** (default) — all tools enabled.
- **plan** — read-only planning; `write`, `edit`, and `patch` disabled.
- **btw** — side questions using the current session context; no tools and
  the answer is not persisted.

Switch with **Shift+Tab** (draft preserved), `/mode [build|plan|btw]`,
`--mode`, or `PONY_MODE`. Tab inserts two spaces.

## Sessions

Sessions live in `~/.pony/sessions/<id>.output.jsonl` with matching
`<id>.input.jsonl` event logs and `<id>.state` runtime state. One JSON object
per line in output/input logs; the first output line is session metadata.
`<id>.state` is sourced at startup (exported `PONY_*` globals, plain internal
state: active process PID, input cursor, runtime/model/variant, per-turn and
cumulative totals for iterations/tokens/tool calls, and idle/reasoning/tool/content/error phase) and saved only at key points (request/tool/turn boundaries,
runtime switches, input cursor updates). New sessions are listed and can be
resumed as `latest` immediately, even before the first message.

```sh
pony -s latest                  # resume newest session
pony -s latest -p "continue"    # continue with a prompt
pony --list-sessions            # current directory
pony --list-sessions-all        # all sessions
pony --send <id> '{"event":"signal.int"}'
pony --rm <id>                  # delete session
pony --state <id/index/latest>  # print session runtime state
pony --export latest > session.json     # includes <id>.state snapshot
pony --import session.json              # restores session + state file
```

`PONY_INPUT_FILE` accepts append-only JSONL events: `signal.term`,
`signal.stop`, `signal.cont`, `signal.kill`, `signal.int`, and
`message.created`. Incoming messages are delivered as `[from <id>] <text>`;
outgoing events without `from` use the current session id automatically. The
processed cursor lives in `<id>.state`, so restarts skip already-processed
events. `SIGUSR1` reloads configuration and resumes generation; `SIGUSR2`
polls input events immediately.

## TUI and CLI

`pony` enters the interactive TUI; `pony --help` lists every option. Common
keys and commands:

```text
Shift+Tab   switch build / plan / btw      Ctrl-T   cycle variant
Ctrl-C      interrupt / cancel input       Ctrl-R   refresh session
Ctrl-E      edit input in $VISUAL/$EDITOR  Ctrl-D   exit on empty line
Ctrl-V      preview last message in $PONY_PREVIEW, else $VISUAL/$EDITOR
/help /models /variants /provider /mode /limit /compact /goal /state
/system /systems /ls /lsa /sessions /new /clear /rm /export /import /ps
/vars /revert /send /session /editor /refresh /quit
!cmd        run shell command              !!cmd    insert output into input
```

Non-interactive essentials:

```sh
pony -p <text|->                 one-shot prompt ('-' reads stdin)
pony -q                          final answer only
pony -m MODEL#VARIANT            model and optional variant
pony -b <question>               one-off side question
pony --mode plan -p "..."        read-only analysis
pony --max-iter 10 --max-tokens-out 4096 -p "..."
pony --no-session-output -q ...  ephemeral run
pony -g <objective> [--goal-max-rounds N]  autonomous goal rounds
pony --rm <id>                   delete a session
pony --state <id/index/latest>   print session runtime state
pony --list-system-prompts       list built-in/custom system prompts
pony --system-prompt <index|id>  select system prompt for this run
pony -ls / -lsa                  list current-directory / all sessions
```

Built-in system prompts live in `prompts/`: `none` (0), `small` (1, default),
`medium` (2), `full` (3); custom prompts live in `$PONY_HOME/systems/<id>.md`.
The selection is stored in `<id>.state` (`PONY_SYSTEM_PROMPT`).

## Automation and safety

- **Model retries** — model/stream errors retry indefinitely with progressive
  delays `1s → 2s → 4s → 8s → 10s` (capped at 10s), interruptible by the same
  signals/input events as normal generation; state status is `error` while
  retrying and clears on the next successful attempt.
- **Background jobs** — `exec {"background":true}` returns a `bg_...` id;
  results arrive as `<background-result>` messages. The TUI wakes the line
  editor automatically, prints a gray `[background] <id> exit=<rc> <command>`
  marker, and starts the next turn. Non-interactive `-p` also waits for
  pending session background jobs, injects their results, and continues turns
  until none remain. Foreground commands exceeding `timeout`
  continue in the background instead of being killed. Streaming labels
  `[reasoning]`, `[content]`, `[event]`, `[refreshed]`, and `[interrupted]` keep live output
  readable.
- **Limits** — per-turn/per-request limits (`max-tokens-in`, `max-tokens-out`,
  `max-tool-calls`, `max-iter`) and persistent session totals
  (`max-total-tokens-in`, `max-total-tokens-out`, `max-total-tool-calls`,
  `max-total-iter`) stop safely after complete tool batches. Output token
  counters include reasoning tokens as generated output.
- **Secrets** — `request_secret` stores values under `~/.pony/secrets` with
  `0600` permissions, injects them only into scoped shell/background
  executions, and scrubs them from output best-effort.
- **Environment metadata** — configured `PONY_*` values are exported to child
  processes (API keys stay private); `/vars` shows runtime variables and the
  `globals` tool can list/get/set/unset them.
- **Extensions** — drop `*.sh` files into `~/.pony/extensions/` or
  `.pony/extensions/`; register custom tools (`tool_register` + `tool_NAME`),
  providers/models (`provider_register`, `model_register`), or use hooks:
  `hook_init`, `hook_tool_pre`, `hook_tool_post`, `hook_model_request`,
  `hook_model_response`, `hook_model_error`, `hook_stream_phase`,
  `hook_stream_end`, `hook_session`, `hook_background`, `hook_shutdown`.
  Signatures and core APIs are documented in `config/pony.conf`.
- **Skills** — progressive-disclosure `SKILL.md` packages with bounded
  `references/`, `assets/`, and `scripts/` access.

## Tests

```sh
dash test/run.sh
bash test/run.sh
busybox sh test/run.sh
```

The hermetic suite currently has **970 checks** (same result on all three
shells) covering JSON/SSE parsing, UTF-8 including Cyrillic and emoji,
read/write/edit/patch/exec flows, hooks/extensions, sessions, resume/follow,
variants and model parameters, AGENTS.md, compaction, streaming labels,
background jobs, secrets, limits, skills, TUI line editor, Web tools, and
busybox portability. All internal awk runs use `LC_ALL=C` with byte-safe UTF-8
handling.

## Architecture

```text
bin/pony            CLI entry point, state dir, traps, mode dispatch
lib/                shell modules: config, systems, registry, tools, llm, session,
                    compact, goal, tui, agent, skills, media, util, json
lib/awk/            JSON/SSE/request builders, parsers, patches, UTF-8 helpers
prompts/            system, plan, btw, goal, goal-judge, compact prompts
config/pony.conf    annotated configuration template
extensions/         example extension
test/run.sh         hermetic test suite
tools/bench.py      pony / pi / opencode benchmark driver
```

## Known limitations

- Basic line editing (no autocomplete).
- `patch` supports a validated subset of the opencode patch format with exact
  hunk matching.
- `websearch` uses DuckDuckGo HTML or a custom URL template.
- `session_search` is a bounded linear scan, not a persistent full-text index.
- Background process-tree termination uses Linux `/proc/*/children` when
  available and falls back to signaling the recorded pid.

## Acknowledgements

Pony was inspired by my beautiful wife, who loves horses and ponies — the
project name and its 🦄 mascot are a tribute to her.

## License

Licensed under both [GPLv3](https://www.gnu.org/licenses/gpl-3.0.html) and
[From AI With Love (FAIWL)](https://github.com/m374c0r3/faiwl) — **GPLv3 ∧ FAIWL**.
See [LICENSE](LICENSE).
