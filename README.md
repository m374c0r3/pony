# 🦄 pony

**A full-featured, modular, ultra-fast, ultra-portable general-purpose agent harness written in pure POSIX sh + AWK — about 100 KB as a self-extracting bundle.**

`pony` is a complete terminal agent in under 1 MB of source: an agent loop,
streaming OpenAI-compatible and Anthropic APIs, native tool calling, JSONL
sessions, a UTF-8-aware line-oriented TUI, build/plan/btw modes, context
compaction, `/goal`, background jobs, secrets, session search, and extensible
configuration written as ordinary shell. It is suitable for embedding in
initramfs and swarm deployments. No Node, Python, jq, or build step at runtime.

[![License: GPLv3 ∧ FAIWL](https://img.shields.io/badge/license-GPLv3%20%E2%88%A7%20FAIWL-blue)](https://github.com/m374c0r3/faiwl)
[![Runtime: POSIX sh + AWK](https://img.shields.io/badge/runtime-POSIX%20sh%20%2B%20AWK-brightgreen)](#requirements)
[![Tests: 1073](https://img.shields.io/badge/tests-1073%20passing-brightgreen)](#tests)
[![Awesome Pony](https://awesome.re/badge.svg)](https://github.com/m374c0r3/awesome-pony)

## 🎉 First harness on QR-codes 🎉

**Agent-as-QR** — distributing an agent is now done through QR codes. The full source is encoded in the QR codes below.

<img src="pony.gif" alt="Pony QR codes — full source" width="60%" style="max-width:100%;height:auto;" />

## Benchmark

Local mock-server benchmark (`python3 tools/bench.py`; 12 cold starts, 7
one-shot turns, medians, no external network). Linux 7.3.4 x86_64, AMD Ryzen
AI 9 H 365, Node v26.13.0, pony 0.68.37, pi 1.5.2, opencode v2.5.1:

| Metric | pony 0.68.37 | pi 1.5.2 | opencode v2.5.1 |
|---|---:|---:|---:|
| CLI startup median | **6.5 ms** | 851.6 ms | 291.5 ms |
| CLI startup RSS | **1.7 MB** | 100.5 MB | 90.5 MB |
| Harness footprint (approx.) | **~100 KB** | ~160 MB | ~1.1 GB |
| One-shot turn median | **379.2 ms** | 1285.2 ms | 5452.6 ms |
| One-shot turn RSS | **23.0 MB** | 115.0 MB | 615.7 MB |
| HTTP requests / turn | 1 | 1 | 1 |
| Request bytes | 8242 | 5477 | 20497 |

Pony is ~131× faster to start than pi and ~45× faster than opencode, with
~3.4× and ~14× faster mock turns respectively. Footprint is approximate:
pony's **~100 KB** is its self-extracting bundle with 5–10 model connectors;
pi (~160 MB) and opencode (~1.1 GB) are local installed package sizes. Latency
excludes real model time; pi runs offline without session/skills/context/MCP,
opencode runs standalone with `--title bench`, and pony runs
`--no-session-output -q`.

```text
🦄 build [high] > refactor the parser and run the tests
[reasoning] ...
[content] Done. All checks pass.
[end] 1280 ms | iter 2/off | calls 3/off | in 8200/off | out 420/off
[total] 12800 ms | iter 5/off | calls 7/off | in 16400/off | out 840/off | context 8200/262144
```

## Highlights

- **Pure POSIX runtime** — `dash`, `busybox ash`, `bash`, `ksh`, `mawk`,
  `gawk`, `busybox awk`, plus `curl` or `wget`. No other runtime
  dependencies.
- **Full-featured, modular, ultra-fast, ultra-portable** — a complete ~13.8k
  line sh/AWK harness in under 1 MB of source and a **~100 KB** self-extracting
  bundle with 5–10 model connectors; measured CLI startup ~2.4 ms and a
  one-shot mock turn ~62 ms / 21 MB RSS. Suitable for embedding in initramfs
  and swarm deployments.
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
  and per-directory lists, export/import, search/read, and state PID tracking.
- **TUI** — mascot prompt, history, model/variant/system-prompt switching,
  slash commands, external editor, Ctrl-V markdown preview, session
  refresh/follow, background-result wake-up.
- **Modes** — `build`, read-only `plan` (clarifies goals and asks questions
  before planning), and side-question `btw` without saving the answer; mode
  rules override conflicting base-prompt instructions.
- **Context management** — automatic/manual compaction, registered context
  limits, `AGENTS.md`/`AGENT.md` hierarchy injection, and switchable
  built-in/custom system prompts.
- **Portable bundles** — `--bundle` packages the runtime and current
  `$PONY_HOME` configuration, secrets, skills, extensions and systems into one
  self-extracting gzip/tar script with a lock-file id; with connectors and
  model definitions for 5–10 models the bundle is about **100 KB**. Bundles are
  ultra-compact and portable, easy to prepare and distribute, and support
  multiple independent instances via separate `PONY_HOME` paths.
- **Meta-harness and self-modification** — `pony` can orchestrate other
  harnesses (`pi`, `claude`, `codex`, `opencode`, `dsh`, `omp`, `bb`) through
  `exec`, background jobs and sessions, and can modify its own prompts, config,
  skills and extensions and hot-reload them without restarting.
- **Safe automation** — background jobs with deferred results, process-tree
  cancellation, scoped secrets with output scrubbing, atomic file/meta writes,
  and configurable byte/time/result caps.

## Use cases

- **Docker-isolated swarms** — ideal for coordinated agent swarms where each
  agent or container is isolated and controlled through sessions, messages, and
  background jobs.
- **Initramfs and boot repair** — embed the ~100 KB bundle in initramfs/rescue
  images to diagnose and repair boot-stage problems from a minimal POSIX
  environment.
- **Git hooks** — install pony as a commit/push hook for automated checks,
  review, or remediation.
- **OpenWrt routers** — lightweight agent for OpenWrt routers and other
  resource-constrained embedded systems with POSIX `sh`/`awk`.
- **Distributed anomaly and error monitoring** — organize a distributed control
  and analysis layer for detecting system anomalies and errors.
- **Intelligent CI/CD runners** — use pony as a context-aware CI/CD runner or
  orchestrator with explicit limits, hooks, and policy controls.
- **Cognitive layer for autonomous UAVs and robots** — embed it as the compact
  cognitive/decision layer in autonomous drones and robots.
- **Personal Android agent** — a portable personal assistant for Android POSIX
  environments.
- **Heterogeneous agent swarms** — build swarms that mix pony instances with
  different external harnesses (`pi`, `claude`, `codex`, `opencode`, `dsh`,
  `omp`, `bb`) and route subtasks by capability and cost.
- **Reflective execution environment** — construct a reflective execution loop
  where pony instruments, audits, and adjusts its own actions.
- **Semantic Unix pipelines** — pipe-friendly interaction (`|`) lets pony be
  embedded in shell scripts for Semantic Unix Pipelines and flexible agentic
  pipelines.
- **Voice-command micro-agent** — a tiny execution micro-agent for voice-command
  pipelines and tool orchestration.
- **Heavyweight harness orchestrator** — orchestrate heavier external harnesses
  and delegate tasks according to model, latency, context, and cost.
- **API mocker** — use the scripted mock provider for offline API mocking and
  reproducible agent tests.
- **Pre-install security scanner** — quickly triage installers and downloaded
  executables or libraries before running them, using read-only `plan` review,
  guarded `exec`, and isolated instances.
- **Authorized red teaming and remote operations** — deploy the bundle through an
  authenticated remote shell, keep agents bounded with reversible persistence,
  and operate through resilient reconnecting channels; see the
  [red-teaming cookbook](https://github.com/m374c0r3/awesome-pony/blob/main/cookbook/red-teaming.md).

## Requirements

```text
sh            POSIX sh: dash / busybox ash / bash / ksh
awk           mawk / gawk / busybox awk
curl or wget
```

Standard POSIX utilities (`sed`, `grep`, `find`, `sort`, `head`, `tail`, `wc`,
`ls`, `mkdir`, `mv`, `cp`, `rm`, `mktemp`, `date`, `stat`, `od`) are used where
available. `--bundle` and its first extraction also use `tar` and `gzip`
(BusyBox applets are accepted). The TUI line editor uses `stty` + `dd` and
falls back to plain `read`. Python 3 is needed only for the optional benchmark
driver.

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
`history`, and `$PONY_TMP/pony.*`) and stops running background jobs, while keeping configuration,
extensions, skills, systems, secrets and `AGENTS.md`. `--purge` removes the entire
`$PONY_HOME` layout as well as configured data/secrets directories and any
`pony` symlink in `PATH` pointing to this installation, returning to the
state from before `--init`.

Run without installing via `./bin/pony` or, on minimal systems, `busybox sh
./bin/pony`. `PONY_HOME` is the unified config/state directory (`~/.pony` by
default); `PONY_DATA_DIR` defaults to it. `PONY_TMP` defaults to `$PONY_HOME/tmp`;
agent sessions receive `PN_TMP=$PONY_TMP/pony.<session-id>` as their temporary
directory. Internal runtime scratch lives under `$PONY_HOME/cache/<session-id>`
and is removed on exit or by `--clean`.

## Bundles

```sh
pony --bundle [file]    # create self-extracting bundle (default ./pony)
```

The output is one executable POSIX shell script containing a minified stub and
a gzip-compressed tar payload. The payload includes the runtime (`bin/`, `lib/`,
`prompts/`) plus, when present, `$PONY_HOME`'s `pony.conf`, `providers.conf`,
`models.conf`, `AGENTS.md`, `secrets/`, `skills/`, `extensions/`, and `systems/`.
With runtime, provider connectors and model definitions for 5–10 configured
models, the resulting bundle is about **100 KB**; secrets, skills and other
assets increase the size accordingly. It is ultra-compact and portable: one
self-contained POSIX sh script, only `tar` and `gzip` (or BusyBox applets) at
extraction time, and no Node/Python/jq runtime. This makes it suitable for
initramfs embedding and swarm deployments with per-instance `PONY_HOME` paths.

Bundles make configuration easy to prepare and distribute: configure one
`$PONY_HOME` locally, build a bundle, copy the single file to another machine,
and run it to materialize the configured runtime and data. Running
`$PONY_HOME/bin/pony --bundle` inside an extracted bundle re-packages that same
runtime and `$PONY_HOME` payload after edits. A changed bundle id triggers
re-extraction on the target, overwriting/updating files from the new bundle.

`PONY_HOME` also provides isolated instances: set different paths
(`PONY_HOME=/srv/pony-a`, `PONY_HOME=/srv/pony-b`) to keep independent configs,
session logs, secrets, skills, extensions, systems, state, and extracted
bundles without interference. Passing `PONY_HOME` at launch selects where a
bundle is extracted; subsequent runs and re-bundling use that instance path.

Session logs, history, background jobs, exports, cache, and repository example
configs/extensions are not included. Bundles contain secrets compressed but not
encrypted; the output file is created with mode `700`.

On the first run, the stub selects `$PONY_HOME` (default `$HOME/.pony`), streams
the payload directly into it with verbose tar paths on stderr, and writes the
bundle id to `$PONY_HOME/.bundle-id`. Subsequent runs with the same id execute
`$PONY_HOME/bin/pony` directly without extraction. If the id differs (for example
after rebuilding the bundle), extraction runs again and overwrites/adds files.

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
`~/.pony/pony.conf` → `-c FILE` → extensions → `PONY_*` environment → CLI
options.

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

# Keyless/provider-specific headers and retry base pools:
# provider_register pool openai "@data/endpoints.txt" "-" 0 "keyless pool"
# provider_register custom openai "https://example.invalid/v1" "K" 0 "note" \
#   "User-Agent: Mozilla/5.0|Origin: https://example.invalid" 1

model_variant "qwen-coder" high '{"reasoningEffort":"high"}'
model_variant "qwen-coder" off  '{"reasoningEffort":"none"}'
model_variant_effort "qwen-coder"   # low/medium/high/xhigh/off
```

`API_KEY="-"` switches to keyless mode (`PONY_API_AUTH=none`); `HEADERS` are
pipe-separated extra HTTP headers; `TLS=1` disables certificate verification.
A `BASE_URL` beginning with `@` names a base pool file: each non-comment line
is a `host:port` endpoint or an `http(s)://` URL, normalized to a `/v1` base and
rotated across request retries. Relative pool paths resolve from the config
file; `PONY_API_AUTH`, `PONY_API_HEADERS` and `PONY_API_INSECURE` override them
globally.

Select with `--variant NAME`, `-m 'MODEL#VARIANT'`, `PONY_VARIANT`,
`/variant` in the TUI, or Ctrl-T to cycle. Explicit CLI options override
restored session metadata.

### System prompts

Built-in presets live in `prompts/`: `none` (0), `small` (1, default),
`medium` (2), `full` (3). Custom prompts live in `$PONY_HOME/systems/<id>.md`
(id = filename without `.md`); a custom prompt with a built-in id overrides that
built-in. List them with `--list-system-prompts` (`-lsp`) or `/systems`; select
with `--system-prompt` (`-sp`), `/system <index|id>`, or `PONY_SYSTEM_PROMPT`.
The active id is saved in `<id>.state` as `PONY_SYSTEM_PROMPT`. `plan`/`btw` keep
the selected base prompt and append the mode prompt after it as overriding rules;
`-b`/`--btw` always uses the btw context.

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
`${PN_TOOL_TMP:-$PN_CACHE}` scratch directories; results are stored in original
call order. `pony` runs inline so runtime switches persist.

## Modes

- **build** (default) — all tools enabled.
- **plan** — read-only planning; `write`, `edit`, and `patch` disabled. It first
  clarifies goals, constraints, and success criteria, asks focused questions
  when ambiguous, then researches options, predicts consequences, and overrides
  conflicting base-prompt rules.
- **btw** — side questions using the current session context; no tools and the
  answer is not persisted.

Switch with **Shift+Tab** (draft preserved), `/mode [build|plan|btw]`,
`--mode build|plan|btw`, or `PONY_MODE`. Use `-b`/`--btw` for a one-off btw
question. Tab inserts two spaces.

## Meta-harness and self-modification

`pony` can manage other agent harnesses — `pi`, `claude`, `codex`, `opencode`,
`dsh`, `omp`, `bb` — through `exec` and background jobs, choosing models and
variants by task and monitoring or redirecting their execution. It can also
modify its own system prompts, `$PONY_HOME/systems/*.md`, config, extensions and
skills, then reload them in place with the `pony` tool `action:"reload"` or
`/reload` in the TUI without restarting the session. The `full` system prompt
mode enables its meta-harness guidance.

## Sessions

Sessions live in `~/.pony/sessions/<id>.output.jsonl` with matching
`<id>.input.jsonl` event logs and `<id>.state` runtime state. One JSON object
per line in output/input logs; the first output line is session metadata.
`<id>.state` is sourced at startup (exported `PONY_*` globals, plain internal
state: active process PID, input cursor, runtime/model/variant, per-turn and
cumulative totals for iterations/tokens/tool calls, and idle/reasoning/tool/content/error phase) and saved only at key points (request/tool/turn boundaries,
runtime switches, input cursor updates). New sessions are listed and can be
resumed as `latest` immediately, even before the first message. `latest`
resolves to the newest session whose `meta.cwd` equals `$PWD`, not the newest
session globally.

```sh
pony -s latest                  # resume newest session in current directory
pony -s latest -p "continue"    # continue with a prompt
pony --list-sessions            # current directory
pony --list-sessions-all        # all sessions
pony --send <id> '{"event":"signal.int"}'
pony --rm <id>                  # delete session
pony --state <id/index/latest>  # print session runtime state
pony --export latest > session.json     # latest in current dir; includes state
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

`pony` enters the interactive TUI; `pony --help` prints the current compact
option list.

```text
TUI keys:
  Shift+Tab            switch build / plan / btw (draft preserved)
  Ctrl-C               interrupt / cancel input
  Ctrl-D               exit on empty line
  Ctrl-E               edit input in $PONY_EDITOR/$VISUAL/$EDITOR
  Ctrl-R               reload session from disk (/refresh)
  Ctrl-T               cycle variant
  Ctrl-U/Ctrl-K/Ctrl-W kill before cursor / after cursor / word
  Ctrl-V               preview last message in $PONY_PREVIEW/$VISUAL/$EDITOR
  Backspace/Delete     delete character left/right
  Home/End, Ctrl-A     beginning/end of line
  Left/Right           move cursor
  Up/Down              command history (multiline: move between lines)

TUI commands:
  /attach <file>        queue media attachment for next prompt
  /clear                clear history (session stays)
  /compact              compact history into a summary
  /editor [text]        edit text in $PONY_EDITOR/$VISUAL/$EDITOR and send
  /exit, /quit          exit
  /export [file]        export session to JSON
  /goal <objective>     autonomous rounds until reviewer says done
  /goal [pause|resume|clear|N]  manage/show goal status
  /help                 show help
  /import <file>        import session from JSON/JSONL
  /limit [field] [N|off] show/set limits
  /ls                   sessions in current directory
  /lsa                  all sessions (alias /sessions)
  /mode [build|plan|btw] show/switch mode
  /model [name|N|name#var] show/switch model or model#variant
  /models               list models
  /new                  new session
  /provider [name]      show/switch provider
  /providers            list providers
  /ps                   list pony process and subprocesses
  /refresh              reload session from disk
  /reload               reload configs and plugins (runtime selections preserved)
  /rename [title]       rename session (auto title without argument)
  /revert [N]           remove last N messages (default 1)
  /rm <id|index|latest> delete a session
  /send <session> <event_json> append JSONL event to session input
  /session [id|N|latest] switch to a session
  /sessions             all sessions (alias /lsa)
  /skill <id|N>         show skill instructions by id or index
  /skills               list available skills
  /state                session state snapshot
  /system [index|id]    show/select system prompt
  /systems              list available system prompts
  /title [title]        show/change session title
  /tools                list tools
  /variant [name|N|off] select/reset variant
  /variants             list current model variants
  /vars [NAME]          list PONY_* runtime variables
  !cmd                  run shell command
  !!cmd                 run command and insert output into input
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
pony --bundle [file]             create self-extracting bundle (default ./pony)
pony -ls / -lsa                  list current-directory / all sessions
```

All CLI flags from `pony --help`:

```text
  -ab, --api-base <url>            override provider API base URL (e.g. http://127.0.0.1:8080/v1)
  -a, --attach <file>              attach a file (repeatable; type auto-detected)
  -b, --btw <question>             side question using session context, not saved
  -c, --conf <file>                extra config file, sourced after the main configs
  -f, --follow [id]                follow a session and print new messages
  -g, --goal <objective>           run /goal: autonomous rounds until reviewer says done
  -gmr, --goal-max-rounds <n>      max /goal rounds for this run (positive integer)
  -h, --help                       this help
  -k, --key <key>                  API key (or PONY_API_KEY / OPENAI_API_KEY / ...)
  -lm, --list-models               list registered models and exit
  -lp, --list-providers            list registered providers and exit
  -ls, --list-sessions             list sessions started in current directory and exit
  -lsa, --list-sessions-all        list all sessions and exit
  -lk, --list-skills               list discovered skills and exit
  -lsp, --list-system-prompts      list available system prompts and exit
  -lv, --list-variants             list variants of the current model and exit
  -md, --mode <mode>               build (default, full tools) | plan (read-only) | btw
                                   (side question)
  -m, --model <name>               model name or alias from model_register
  -ni, --no-session-input          run without input file and polling
  -no, --no-session-output         run without output file; session in memory only
  -p, --prompt <text|->            one-shot prompt; use '-' to read stdin
  -pr, --provider <name>           openai | anthropic | mock | provider_register profile
  -q, --quiet                      only final assistant output (no stream/tools/notes/color)
  -r, --rm <id>                    delete a session (id/index/latest) and exit
  -sd, --send <id> [event_json]    append JSONL event to session input file
                                   (stdin if omitted or '-')
  -s, --session <id/index/latest>  resume session (use with -p to continue)
  -st, --state <id/index/latest>   print session runtime state and exit
  -sp, --system-prompt <...>       select system prompt by index or id for this run: index|id
                                   (none|small|medium|full|custom)
  -t, --title <id> <title>         set a session title ("" = auto title)
  -vr, --variant <name>            select a model variant (or -m MODEL#VARIANT)
  -v, --version                    print version and exit
  --bundle [file]                  create self-extracting executable bundle (default ./pony)
  --clean                          remove runtime files in $PONY_HOME
                                   (sessions, bg, exports, cache, history), then exit
  --directory <dir>                directory stored as meta.cwd by --import (default: cwd)
  --exec <cmd>                     run a shell command and exit (no session created)
  --export [id]                    export session as JSON to stdout (default: latest)
  --import <file>                  import exported JSON or JSONL session (new session)
  --init                           create the $PONY_HOME layout (~/.pony), then exit
  --install, --link                create a symlink to pony in a writable PATH directory, then exit
  --max-iter, --limit <n>          max tool-loop iterations per turn (0/off = unlimited)
  --max-tokens-in <n>              max input tokens per request (0/off = unlimited)
  --max-tokens-out <n>             max generated output tokens per request (0/off = unlimited)
  --max-tool-calls <n>             max tool calls per turn (0/off = unlimited)
  --max-total-iter <n>             max total iterations per session (0/off = unlimited)
  --max-total-tokens-in <n>        max total input tokens per session (0/off = unlimited)
  --max-total-tokens-out <n>       max total output tokens per session (0/off = unlimited)
  --max-total-tool-calls <n>       max total tool calls per session (0/off = unlimited)
  --mock-dir <dir>                 mock provider: scripted SSE turns (001.sse, 002.sse...)
  --purge                          remove $PONY_HOME completely (pre-init state), then exit
  --raw                            print raw provider response stream verbatim (non-interactive)
  --sanitize                       with --export: redact title and cwd
```

See **System prompts** above for presets, custom prompts and state persistence.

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
- **Scoped `latest`** — `-s latest`, `-f latest`, `--state latest`,
  `--rm latest`, `--export latest`, and the session tools resolve the newest
  session in the current directory; sessions from other directories are ignored.
- **Extensions** — drop `*.sh` files into `~/.pony/extensions/`; register
  custom tools (`tool_register` + `tool_NAME`),
  providers/models (`provider_register`, `model_register`), or use hooks:
  `hook_init`, `hook_tool_pre`, `hook_tool_post`, `hook_system_prompt`,
  `hook_model_request`, `hook_model_response`, `hook_model_error`,
  `hook_stream_phase`, `hook_stream_end`, `hook_session`, `hook_background`,
  `hook_shutdown`. `hook_system_prompt` may print text to append to the
  system prompt before AGENTS.md sections.
  Hooks are trusted synchronous shell functions; signatures and core APIs are
  documented in `config/pony.conf` and `extensions/example.sh`.
- **Skills** — progressive-disclosure `SKILL.md` packages with bounded
  `references/`, `assets/`, and `scripts/` access.

## Tests

```sh
dash test/run.sh
bash test/run.sh
busybox sh test/run.sh
```

The hermetic suite currently has **1073 checks** (same result on all three
shells) covering JSON/SSE parsing, UTF-8 including Cyrillic and emoji,
read/write/edit/patch/exec flows, hooks/extensions, sessions, resume/follow,
variants and model parameters, system prompts, plan/btw mode prompts, AGENTS.md,
compaction, streaming labels, background jobs, secrets, limits, skills, TUI line
editor, Ctrl-V preview, model retries, Web tools, and busybox portability. All
internal awk runs use `LC_ALL=C` with byte-safe UTF-8 handling.

## Architecture

```text
bin/pony            CLI entry point, state dir, traps, mode dispatch
lib/                shell modules: config, systems, registry, tools, llm, session,
                    compact, goal, tui, agent, skills, media, bundle, util, json
lib/awk/            JSON/SSE/request builders, parsers, patches, UTF-8 helpers
prompts/            none/small/medium/full system presets, plan, btw, goal, goal-judge, compact prompts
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
