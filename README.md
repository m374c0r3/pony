# 🦄 pony

**An ultra-lightweight, open-source, highly portable coding agent harness written in pure POSIX sh and AWK.**

`pony` is a complete terminal coding-agent harness with an agent loop, native
tool calling, JSONL sessions, a polished line-oriented TUI, build/plan/btw
modes, context compaction, `/goal` with a reviewer, background jobs, a local
secret store, session search/export/import, and extensible configuration
written in ordinary shell. It talks to OpenAI-compatible and Anthropic APIs,
including local llama.cpp/Ollama/vLLM endpoints, and needs no bash, jq, Node or
Python at runtime.

**Mascot:** 🦄 (U+1F984) — the pony that starts every input prompt:
`🦄 build >`, `🦄 plan >`, `🦄 btw >`.

[![License: GPLv3 + FAIWL](https://img.shields.io/badge/license-GPLv3%20%2B%20FAIWL-blue)](https://github.com/m374c0r3/faiwl)
[![Runtime: POSIX sh + AWK](https://img.shields.io/badge/runtime-POSIX%20sh%20%2B%20AWK-brightgreen)](#requirements)

## Contents

- [Features](#features)
- [Use cases](#use-cases)
- [Requirements](#requirements)
- [Installation](#installation)
- [Quick start](#quick-start)
- [Configuration](#configuration)
- [Context compaction](#context-compaction)
- [Modes](#modes)
- [Built-in tools](#built-in-tools)
- [Sessions](#sessions)
- [TUI](#tui)
- [CLI](#cli)
- [Configuration reference](#configuration-reference)
- [Hooks](#hooks)
- [Custom tools and extensions](#custom-tools-and-extensions)
- [Mock provider](#mock-provider)
- [Benchmark](#benchmark)
- [Tests](#tests)
- [Architecture](#architecture)
- [Known limitations](#known-limitations)
- [Acknowledgements](#acknowledgements)
- [License](#license)

## Features

- **Pure POSIX runtime** — works with `dash`, `busybox ash`, `bash`, `ksh`,
  `mawk`, `gawk`, `busybox awk`, and `curl` or `wget`. No Node, Python, jq or
  build step at runtime.
- **Tiny footprint and startup** — roughly 9k lines in a ~0.7 MB repository;
  startup in ~9 ms and one-shot mock-turn peak RSS around 16 MB in the
  reference benchmark.
- **Complete agent loop** — streaming OpenAI-compatible and Anthropic APIs,
  native tool calls, parallel tool execution, ordered tool results, interrupt
  handling, and rollback of unfinished tool batches.
- **Built-in tools** — `read`, `write`, `edit`, `exec`, `ls`, `grep`, `glob`,
  `patch`, `todowrite`, `webfetch`, `websearch`, `cancel`, `request_secret`,
  `session_search`, `session_read`, `session_interrupt`, `skill`, and `pony`.
- **Strict per-turn limits** — `max-tokens-in`, `max-tokens-out`,
  `max-tool-calls`, and `max-iter` with priority ordering and safe stop points
  after complete tool batches.
- **Providers and models** — OpenAI-compatible endpoints, native Anthropic
  Messages API, mock provider, registered profiles/models, wire-id aliases,
  context limits, variants, and model/variant request parameters.
- **Modes** — build, read-only plan, and side-question `btw` mode; switching
  preserves the draft and updates the active tool list.
- **TUI** — UTF-8-aware line editor with the 🦄 mascot, history, model/variant
  cycling, slash commands, `!!cmd`, `!cmd`, external editor, session
  refresh/follow, and background-result wake-up.
- **Sessions** — JSONL persistence, 6-character ids, auto titles, resume,
  list in current directory or globally, delete, export/import, and
  `session_interrupt` pid tracking.
- **Context compaction** — automatic summarization at configurable thresholds,
  preserved recent tail, live-streamed summaries, manual `/compact`, and a
  deferred `pony` action during tool batches.
- **Goal mode** — `/goal` rounds with a reviewer verdict, persistent goal
  metadata, pause/resume/clear, and pause on interrupt or limit.
- **Background jobs** — `exec` with `background: true`, timeout-to-background
  continuation, deferred `<background-result>` messages, persistent job
  records, process-tree cancellation, and bounded output.
- **Secrets** — masked terminal prompt or headless input, scoped local store,
  automatic injection into shell commands, and best-effort output scrubbing.
- **Local session search** — bounded search and time-windowed session reading
  without an external index or service.
- **Extensible configuration** — sourced sh config files with `include`,
  project overrides, custom tools, hooks, `AGENTS.md`, skills, model/model
  variant metadata, and replace/append system prompt controls.
- **Portability and safety** — atomic file/meta updates, UTF-8-safe
  truncation, bounded network/file/session operations, and deterministic
  per-tool/per-turn limits with explicit command timeouts.

## Use cases

1. **Low-power edge device / Raspberry Pi / Alpine box** — copy the ~0.6 MB
   repository and run over SSH against a local LLM endpoint; no runtime or
   package manager is needed on the device beyond POSIX sh, awk and curl/wget.

   ```sh
   scp -r pony user@edge:/opt/pony
   ssh user@edge
   cd /opt/pony && chmod +x bin/pony
   PONY_API_BASE=http://192.168.1.20:8080/v1 \
     ./bin/pony --provider openai -m qwen3-coder --no-session-output -q \
     -p "summarize disk usage and list the largest directories"
   ```

2. **BusyBox rescue shell or minimal initramfs** — all agent logic runs on
   `busybox sh` + `busybox awk` (or mawk), so pony fits tiny rescue images and
   routers where Node/Python coding agents cannot be installed.

   ```sh
   busybox sh ./bin/pony --mode plan --no-session-output -q \
     --provider openai --api-base http://llm.lan:8080/v1 -m local \
     -p "inspect /etc and report unusual startup services"
   ```

3. **Homelab local-LLM workstation** — register llama.cpp, Ollama or vLLM as a
   provider/model once, then keep context under control with registered
   context limits and automatic compaction.

   ```sh
   # ~/.pony/pony.conf
   provider_register lab openai "http://llm.lan:8080/v1" "unused" 0
   model_register qwen-coder lab "qwen3-coder" 262144 32768 "lab GPU"

   pony --provider lab -m qwen-coder -p "refactor parser and run tests"
   ```

4. **Read-only CI review in a small container** — run the plan-mode agent in
   an Alpine image with explicit turn/token caps; no session file is written.

   ```sh
   docker run --rm -e OPENAI_API_KEY -v "$PWD":/src -w /src alpine:3.20 sh -c '
     apk add --no-cache curl mawk >/dev/null
     ./bin/pony --mode plan -q --no-session-output \
       --max-iter 6 --max-tool-calls 20 --max-tokens-in 100000 \
       -p "review this change for correctness and security risks"
   '
   ```

5. **Strict-budget cron assistant** — hard limits keep unattended runs cheap
   and prevent runaway tool loops; `-q` emits only the final answer.

   ```sh
   pony --no-session-output -q \
     --max-iter 4 --max-tool-calls 8 \
     --max-tokens-in 60000 --max-tokens-out 2048 \
     -p "summarize new alerts in logs/ and write reports/alerts.txt"
   ```

6. **Remote incident triage over SSH** — pipe logs directly into pony without
   uploading a runtime or installing dependencies on the server; use
   `request_secret` when a command needs a missing credential.

   ```sh
   ssh ops@prod 'journalctl -u api -n 500 --no-pager' |
     pony -q -p "identify the first root cause and suggest a minimal fix"
   ```

7. **Project-scoped persistent assistant** — put project settings in
   `.pony/pony.conf`, keep sessions on disk, and move them between machines as
   portable JSON.

   ```sh
   mkdir -p .pony
   cat > .pony/pony.conf <<'CONF'
   PONY_PROVIDER="lab"
   PONY_MODEL="qwen-coder"
   PONY_PLAN_DISABLE_TOOLS="write edit patch"
   CONF
   pony -s latest -p "continue the parser task"
   pony --export latest > session-backup.json
   pony --import session-backup.json --directory /path/to/project
   ```

8. **Custom internal tool in plain shell** — extensions are ordinary sh files:
   register the schema and define `tool_<name>`; hooks add audit logging without
   a plugin runtime.

   ```sh
   # ~/.pony/extensions/uptime.sh
   tool_register uptime "Show host uptime and load." \
     '{"type":"object","properties":{},"required":[]}'
   tool_uptime() { uptime 2>/dev/null || cat /proc/loadavg; }
   hook_tool_post() {
     printf '%s\t%s\t%s\n' "$(date +%s)" "$1" "$2" >> "$PONY_HOME/tool-calls.log"
   }
   ```

9. **Offline deterministic agent development** — script SSE turns with the mock
   provider, run the hermetic 764-check suite on three shells, and reproduce
   local benchmark numbers without API calls.

   ```sh
   pony --provider mock --mock-dir ./mock -p "read it"
   dash test/run.sh
   python3 tools/bench.py
   ```

10. **Autonomous multi-round task on a minimal terminal** — `/goal` runs
    agent rounds, asks a reviewer for `done|continue|blocked|paused`, and keeps
    state in the session so you can pause and resume later.

    ```sh
    pony --goal "add parser regression tests and make the suite pass"
    pony
    # TUI prompt: 🦄 build >  (Shift+Tab cycles build/plan/btw; Ctrl-C interrupts)
    ```

## Requirements

```
sh           POSIX sh: dash / busybox ash / bash / ksh
awk          mawk / gawk / busybox awk / traditional awk
curl or wget
```

No bash, jq, node or python is required at runtime. Basic utilities used where
needed: `sed`, `grep`, `find`, `sort`, `head`, `tail`, `wc`, `ls`, `mkdir`,
`mv`, `cp`, `rm`, `mktemp`, `date`, `stat`, `od`. The TUI line editor uses
`stty` + `dd` when available (it falls back to plain `read` otherwise). The
optional benchmark driver (`tools/bench.py`) is the only Python-dependent
helper; pony itself never calls Python.

## Installation

```sh
git clone <repository> pony && cd pony
chmod +x bin/pony
ln -s "$PWD/bin/pony" ~/.local/bin/pony
pony --init        # creates ~/.pony/{pony.conf,providers.conf,models.conf,extensions,skills,secrets,bg,exports,cache,history,sessions}
```

`PN_HOME` (the installation root) is derived from the script location, with
symlinks resolved, so pony can be started from any directory. `PONY_HOME`
is the unified state/config directory (`~/.pony` by default). The old XDG
split (`.config`, `.local/share`, `.cache`) is intentionally not used:
`PONY_DATA_DIR` defaults to `PONY_HOME`, so sessions, history, background jobs,
exports, cache, extensions, skills, secrets and `models.conf`/`providers.conf` all
live under `~/.pony` unless explicitly overridden. `--init` creates this layout
with private permissions: directories `700`, config/registry/history files `600`.
Existing files are preserved on rerun; their permissions are repaired.
`--init` prints one `<path> (status)` line per file/directory, where status is
`created`, `exist`, or `fixed` (permissions repaired).

For a zero-install run, keep the checkout anywhere and invoke
`./bin/pony`; on minimal systems use `busybox sh ./bin/pony` when `sh` is
BusyBox ash.

## Quick start

```sh
export OPENAI_API_KEY=sk-...
pony -p "what files are in this project?"
```

Any OpenAI-compatible endpoint (llama.cpp, Ollama, vLLM, OpenRouter, etc.):

```sh
pony --provider openai \
  --api-base http://127.0.0.1:8080/v1 \
  -m qwen3-coder \
  -p "read main.c and explain it"
```

Anthropic:

```sh
pony --provider anthropic -m claude-sonnet-4-5 -p "fix the failing test"
```

One-shot, stdin pipe, interactive TUI, resume:

```sh
pony -p "summarize README.md"
cat error.log | pony -p -
pony
pony -s latest
```

## Configuration

Configuration is just shell code.

Load order (later wins):

```
1. built-in defaults
2. $PONY_HOME/pony.conf       ~/.pony/pony.conf
3. .pony/pony.conf            project config (or .pony.conf)
4. -c FILE                    extra config file
5. extensions:                $PONY_HOME/extensions/*.sh
                              .pony/extensions/*.sh
                              $PONY_EXTENSIONS (extra directories)
6. PONY_* environment variables (override config files)
7. CLI options (--model, --provider, --api-base, -k, --max-iter/--limit, --max-tool-calls, --max-tokens-in/--max-tokens-out,
   --mock-dir, --mode, ...)
8. mode_init + config_resolve (validate mode, apply registered providers/models)
9. tools_finalize + hook_init (+ tools_finalize again)
```

Registering a provider, model or tool with an existing name replaces the
previous entry (last wins). A project config or extension can therefore
override a global profile or a built-in tool.

`AGENTS.md` (and the common alias `AGENT.md`) is the repository AI-agent
instruction standard. Pony loads it automatically unless `PONY_AGENTS=off`:
lowest priority is `$PONY_HOME/AGENTS.md` (or `AGENT.md`), then ancestor
directories from the filesystem root down to the working directory, then the
nearest nested `AGENTS.md`/`AGENT.md` for paths touched by tools (injected on
the next model request). `AGENTS.md` wins over `AGENT.md` in the same
directory; the current user prompt remains the highest priority.
`--init` creates a minimal English `$PONY_HOME/AGENTS.md` (`You are pony ...`).

Configured `PONY_*` variables are exported to child processes and refreshed
after runtime switches (`/model`, `/provider`, `/variant`, `/mode`, `/limit`,
session resume/reload). The banner prints the active runtime variables in
shell `export` form, e.g. `export PONY_PROVIDER='metacore'`; `/vars` (alias
`/env`) lists all exported PONY_* runtime variables, and `/vars NAME` focuses
one key (with or without the `PONY_` prefix). Runtime switch reports print only
changed variables in the same `export PONY_*='value'` format. The banner also
exports `PONY_OUTPUT_FILE` (`<id>.output.jsonl`, the session log) and
`PONY_INPUT_FILE` (`<id>.input.jsonl`, the input event log). `PONY_TITLE`
holds the session title (empty until a title is set or derived from the first
prompt; it is not printed in the startup banner). Both live next to
each other in `$PONY_SESSIONS_DIR` (`~/.pony/sessions` by default); ephemeral
runs use `$PN_TMP/input.jsonl`. Input events are JSONL objects (no legacy
plain-text events):

```jsonl
{"event":"signal.term"}
{"event":"signal.stop"}
{"event":"signal.cont"}
{"event":"signal.kill"}
{"event":"signal.int"}
{"event":"message.created","from":"user","data":"..."}
```

- `signal.term` — stop execution gracefully, clean up subprocesses and exit
- `signal.stop` — stop generation and subprocesses, wait for `signal.cont`
- `signal.cont` — resume stopped subprocesses and generation
- `signal.kill` — immediately kill subprocesses and self-terminate (`kill -s 9`)
- `signal.int` — interrupt generation and return to input
- `message.created` — new message; `from` is an arbitrary source id and `data`
  is arbitrary JSON (strings are decoded, objects/arrays/scalars are kept as
  compact JSON). The partial assistant output is preserved, `data` is appended
  as user input and generation continues.

Unknown/malformed lines are ignored. Polling is incremental and append-only:
the reader tracks file metadata (size/inode/mtime) plus a byte offset, reads
only newly appended bytes from the offset, never truncates the input file, and
consumes one complete event per poll so queued messages are processed
progressively in order. The default interval is `PONY_INPUT_POLL_INTERVAL=10`
seconds. `--no-session-input` disables creating the input file and all input
polling (`PONY_INPUT_FILE` is empty). During interactive input the line-editor watcher only checks metadata
versus the consumed offset, so idle typing is never interrupted; it interrupts
the editor only when unread input bytes actually exist (or SIGUSR1/SIGUSR2
arrives) and then handles the event immediately.

System signals are handled by the pony process too:

- `SIGUSR1` — stop current generation (if active), reload configuration, then
  resume generation if it was running
- `SIGUSR2` — immediately poll `PONY_INPUT_FILE` (bypassing the timer wait)

`PONY_API_KEY` and stored secrets are intentionally
kept out of the exported environment; API keys are passed to curl via a
private config file and stored secrets are injected only into the scoped
`exec`/background/`skill_run` shell unless already present in the environment.

### Include and source

`include` resolves paths **relative to the including file's directory**,
supports directories (all `*.sh` in alphabetical order), and guards against
cycles:

```sh
# ~/.pony/pony.conf
PONY_PROVIDER="openai"
PONY_MODEL="qwen3-coder"

include "profiles/llamacpp.conf"     # ./profiles/llamacpp.conf
include "profiles.d"                 # all *.sh from profiles.d/
include "../shared/team.conf"

# plain source also works (relative to cwd):
. ./extra.conf
```

### Providers and models

```sh
provider_register NAME KIND BASE_URL [API_KEY] [TIMEOUT_SEC] [COMMENT]
model_register NAME PROVIDER WIRE_ID CONTEXT_LIMIT OUTPUT_LIMIT [COMMENT]
```

- `KIND`: `openai` (OpenAI-compatible), `anthropic` (native Messages API), or
  `mock` (scripted SSE turns from `$PONY_MOCK_DIR`).
- `WIRE_ID`: API model id; empty means `NAME` (useful for several context
  aliases sharing one wire model).
- `CONTEXT_LIMIT` drives auto-compaction; `OUTPUT_LIMIT` is metadata.
- `COMMENT` is an optional non-secret description shown in lists and to the
  model through the `pony` tool (provider features, model role, etc.).
- If a model is not registered, its name is sent to the API as-is; use
  `PONY_MODEL_CONTEXT` / `PONY_MODEL_OUTPUT` for limits.

List the registries (pipe format, never includes API keys):

```sh
pony --list-models      # index | alias | provider | ctx | out | wire | comment
pony --list-providers   # index | name | kind | base | timeout | comment
```

### Model parameters and variants

```sh
model_settings MODEL 'JSON'          # request settings
model_body MODEL 'JSON'              # raw request body (as-is)
model_variant MODEL VAR 'JSON'       # variant settings
model_variant_body MODEL VAR 'JSON'  # variant body
```

Merge order: model settings -> model body -> variant settings -> variant body.
Common keys are mapped to wire names (`reasoningEffort` -> `reasoning_effort`,
`topP` -> `top_p`, `thinking.budgetTokens` -> `budget_tokens`, etc.); Anthropic
`max_completion_tokens` is normalized to `max_tokens`. Unknown keys pass
through.

Variants are declared **per model** and may differ between models:

```sh
model_variant "deepseek-256k" off  '{"reasoningEffort":"none"}'
model_variant "deepseek-256k" high '{"reasoningEffort":"high"}'
model_variant_effort "deepseek-256k"   # standard low/medium/high/xhigh/off set
```

Selection: `--variant VAR`, `-m 'MODEL#VARIANT'`, `PONY_VARIANT`, `/variant
NAME|N|off` in the TUI, or Ctrl+T to cycle to the next variant. The active
variant is shown as `export PONY_VARIANT='...'` in the banner and as `[variant]`
in the input prompt. Session metadata (`model`, `provider`, `variant`) is persisted
and restored on resume; explicit CLI options (`-m`, `--provider`, `--variant`)
override restored metadata, including with `-q` and `-b`, and unknown variants
are rejected; a new session takes the first registered model (when
no explicit model is configured) and the first variant of its model, or
`(none)` when the model defines no variants. `--list-variants` lists variants
of the current model.

### Modalities and attachments

Models can declare their input/output modalities (`text`, `image`, `audio`,
`video`, `pdf`, or concrete MIME types), mirroring opencode capabilities:

```sh
model_modalities "gpt-4o" "text,image,audio,video" "text"
# opencode-style capabilities object is accepted too:
model_capabilities "gpt-4o" '{"input":["text","image"],"output":["text"]}'
# model_register also accepts optional 7th/8th arguments for
# input/output modalities.
```

Models without an explicit entry use `PONY_MODEL_INPUT_MODALITIES`
(default `text,image`) and `PONY_MODEL_OUTPUT_MODALITIES` (default `text`).
The bundled `config/pony.conf` configures image input for the common
`deepseek` and `qwen4` model aliases:

```sh
model_modalities "deepseek" "text,image" "text"
model_modalities "qwen4"   "text,image" "text"
```

Adjust the alias names to match your registered/local models; explicit
per-model entries always override the global fallback.

Attach local files to a prompt with the repeatable `-a` / `--attach` flag;
the media type is detected from content/name automatically:

```sh
pony -a diagram.png -a clip.mp3 -a demo.mp4 -a report.pdf -a notes.txt \
  -p "describe all attachments"
```

In the TUI use `/attach <file>` before the next prompt. The built-in `read`
tool also recognizes image/audio/video/PDF files and attaches them to its
tool result.

Attachments are stored as paths in message JSON (`"media":[...]`) and encoded
to Base64 only when the request is built. OpenAI-compatible requests use
`image_url`, `input_audio`, `video_url` and `file` content parts; Anthropic
requests use `image`/`document`/media base64 source blocks. Unsupported types
are replaced by a short note instead of failing the request.

Limits: `PONY_MEDIA_MAX_BYTES` (20 MiB decoded per item),
`PONY_IMAGE_AUTO_RESIZE` (`1`), `PONY_IMAGE_MAX_WIDTH` / `PONY_IMAGE_MAX_HEIGHT`
(`2000`), `PONY_IMAGE_MAX_BASE64_BYTES` (`5242880`). Image metadata is read
from PNG/JPEG/GIF/WebP/BMP/TIFF headers; when ImageMagick (`magick`/`convert`)
is available and auto-resize is enabled, oversized images are resized. If the
resizer is unavailable the original image is passed through, matching
opencode; with auto-resize disabled oversized images are omitted with a
`media omitted (toolarge)` note in the request.

## Context compaction

When the estimated context size (provider usage or `chars/4` estimate) exceeds
`CONTEXT_LIMIT - PONY_COMPACT_RESERVE`, pony makes a separate no-tools request
to the same model for a structured summary (`prompts/compact-create.md`),
replaces the older history with one user message wrapped in `<summary>` tags,
and keeps the recent tail (~`PONY_COMPACT_KEEP_TOKENS`). The session file is
rewritten (header preserved); the cut never splits a `tool_call`/`tool_result`
pair.

`/compact` in the TUI performs manual compaction. The summary streams to the
screen like a normal assistant response, under the opencode-style heading
`Compaction` and status `compacting session` (or `Nothing to compact yet` /
`Compaction failed`). Quiet and raw modes suppress this output. The model can
also call `pony` with `{"action":"compact"}`; during a turn the compaction is
queued until the current tool batch finishes.

Disable auto-compaction with `PONY_COMPACT="off"`.

## Modes

- **build** (default): all tools enabled.
- **plan**: planning only. `write`, `edit` and `patch` are disabled
  (`PONY_PLAN_DISABLE_TOOLS`), and `prompts/plan.md` is appended to the system
  prompt. `exec` remains available for read-only inspection.
- **btw**: side questions about the session context. No tools are sent, the
  answer is printed but not saved to the session (TUI status shows gray `[bwt]`); `prompts/btw.md` is appended.

Switch in the TUI with **Shift+Tab** (cycle build -> plan -> btw -> build; draft
text is preserved); plain Tab inserts two spaces. Also available as `/plan`,
`/build`, `/btw`, `/mode [build|plan|btw]`, `--mode`, or `PONY_MODE`.

## Built-in tools

| Tool | Purpose |
|---|---|
| `read` | Read a text file (line-numbered), or attach image/audio/video/PDF media. |
| `write` | Write a whole file atomically (creates parent directories). |
| `edit` | Replace an exact text span (`replace_all` optional, boolean). |
| `exec` | Run a shell command. Supports `timeout` (seconds, 0 = none) and `background: true`. |
| `ls` | List directory entries. |
| `grep` | Content search; respects `PONY_IGNORE`. |
| `glob` | Find files by glob (`**`, `?`, `[...]`), `hidden`, `limit`. |
| `patch` | Multi-file `*** Begin Patch ... *** End Patch` add/delete/update/move. |
| `todowrite` | Update the task list (shown in the system prompt and persisted in the session). |
| `webfetch` | Fetch an HTTP(S) URL as `text`, `markdown` (default) or `html`. |
| `websearch` | Web search via DuckDuckGo HTML or `PONY_WEBSEARCH_URL`. |
| `cancel` | Cancel background jobs by `ids`. |
| `request_secret` | Request a named environment secret and store it locally. |
| `session_interrupt` | Send SIGINT to another running pony session by id. |
| `session_search` | Search past sessions (title/messages) or list recent sessions. |
| `session_read` | Read a bounded message window from one session. |
| `skill` | Progressive-disclosure skills: load `SKILL.md` by id, or list/read/run bundled resources (`references/`, `assets/`, `scripts/`) on demand. |
| `pony` | Control runtime: `reload`, `compact`, `command`, `model`, `variant`, `provider`, `mode`, `title`, `status`, `stats`, `models`, `providers`, `variants`, `skills`, `params`, `tools`, `system`, `vars`, `revert`. |

### Parallel tool calls

Multiple `tool_calls` in one assistant message run **in parallel** (ordinary
tools in background subshells). Each call gets a private work directory
exported as `PN_TOOL_TMP` (arguments, result/stderr, exit code, timing);
built-in tools use `${PN_TOOL_TMP:-$PN_TMP}` for scratch files so concurrent
`write`/`edit`/`exec`/`grep` do not collide. Tool results are appended to the
history in the original `tool_calls` order.

Extension tools that write temporary files should also use
`${PN_TOOL_TMP:-$PN_TMP}`. The built-in `pony` tool runs inline in the main
shell so runtime switches persist; its `compact` action is deferred until the
batch finishes.

### Background jobs and deferred results (opencode-style)

- `exec` with `"background": true` starts a command immediately in the
  background and returns a job id `bg_...`.
- If a foreground `exec` exceeds its `timeout`, the command is **not killed**:
  it continues in the background and the immediate result includes its id and
  current output.
- When a background command finishes, its output (up to `PONY_BG_OUTPUT_MAX`)
  is delivered to the session as:

  ```text
  <background-result kind="shell" id="bg_..." exit="0">
  ...output...
  </background-result>
  ```

- The agent loop picks up completed results on the next iteration/turn; the
  TUI checks before showing the next prompt and automatically resumes the
  turn when a result is waiting.
- Background job records live under `PONY_BG_DIR` (`$PONY_HOME/bg`), so a
  job can finish while pony is not running and be delivered when the session
  is resumed. Output is capped while writing (`PONY_EXEC_MAX`), and completed
  jobs are pruned to `PONY_BG_KEEP`.
- `cancel` (`{"ids":["bg_..."]}`) stops the process tree (Linux
  `/proc/*/children` recursion with single-kill fallback) and suppresses its
  notification. Missing/already-finished jobs are reported in opencode style.

### Secrets (`request_secret`)

- Validates uppercase POSIX variable names and scope `project` (default) or
  `global`.
- If the secret is already in the environment or the local store, reports that
  it is already set (env/global/project scope).
- Otherwise prompts on `/dev/tty` with echo disabled (or reads a line from
  `PONY_SECRET_INPUT` in headless runs), stores it under
  `PONY_SECRETS_DIR` (`$PONY_HOME/secrets` by default, i.e. `~/.pony/secrets`;
  legacy `$PONY_DATA_DIR/secrets` is auto-detected when overridden; files `global.env` /
  `project-<cwd-slug>.env`, mode 0600) and returns confirmation only.
- Stored secrets are injected only into the scoped shell/background job (or
  `skill action=run`) unless the variable is already set in the environment;
  they are not added to the global exported environment. Command output and
  background results are scrubbed (`***`) for stored secret values best-effort.

### Local session search and read

- `session_search`: with `query` searches session titles, user/assistant
  messages and compaction summaries (space-separated words: any match; ranked
  by match count); without `query` lists recent sessions. Filters: `scope`
  (`project` default, `all`), `directory`, `sessionID` prefix, `limit`.
- `session_read`: reads a window of messages from a session by `sessionID`
  (id/index/`latest`), with optional 1-based `messageID` (from
  session_search), `direction` (`around`/`before`/`after`), `limit` (default 7,
  max 50), and `full` (show raw tool input/output). Message ids are 1-based
  message indexes within the session file (as printed by session_search).

### `patch` format

```text
*** Begin Patch
*** Update File: path/to/file.txt
@@
-old line
+new line
*** Add File: new/file.txt
+content
*** Delete File: obsolete.txt
*** Update File: old/name.txt
*** Move to: new/name.txt
@@
-a
+b
*** End Patch
```

Hunks use exact context matching (space = context, `-` = removed, `+` =
added). The whole patch is validated in memory before any file is written; a
failure leaves the project unchanged. `PONY_PATCH_MAX` and `PONY_PATCH_FILE_MAX`
bound patch text and target file sizes.

### `patch` / `glob` / web tool limits

| Setting | Default | Meaning |
|---|---|---|
| `PONY_GLOB_LIMIT` / `PONY_GLOB_MAX` | `100` / `1000` | Default and hard cap for `glob` results |
| `PONY_GLOB_SCAN_MAX` | `50000` | Max filesystem entries scanned by `glob` |
| `PONY_PATCH_MAX` / `PONY_PATCH_FILE_MAX` | `262144` / `4194304` | Max patch text / target file bytes |
| `PONY_WEBFETCH_MAX` / `PONY_WEBFETCH_TIMEOUT` | `131072` / `30` | `webfetch` response cap (bytes) / timeout (seconds, max 120) |
| `PONY_WEBSEARCH_MAX` / `PONY_WEBSEARCH_URL` | `5` / DuckDuckGo HTML | Result count / search URL template with `{query}` |
| `PONY_WEBSEARCH_TIMEOUT` / `PONY_WEBSEARCH_MAX_BYTES` | `30` / `1048576` | Search timeout / raw HTML cap |
| `PONY_TODO_MAX` | `100` | Max todo items |
| `PONY_BG_OUTPUT_MAX` / `PONY_BG_KEEP` | `8192` / `50` | Output in `<background-result>` / completed jobs kept |
| `PONY_SESSION_SEARCH_LIMIT` | `5` | Max sessions in a `session_search` response |
| `PONY_SESSION_SEARCH_MAX_BYTES` / `PONY_SESSION_SEARCH_MAX_FILES` | `4194304` / `1000` | Session scan bounds |
| `PONY_SESSION_READ_LIMIT` / `PONY_SESSION_READ_MAX` / `PONY_SESSION_READ_MAX_BYTES` | `7` / `20000` / `16777216` | Default window / response cap / max session file |

Limits are configurable via config/env/CLI or the TUI:
- `max-tokens-in` — input token cap per request; checked before generation
  against the built request estimate and against provider usage; when exceeded
  generation stops (`max tokens in (N)`);
- `max-tokens-out` — output token cap per request; sent as `max_tokens` to the
  provider (overriding model `max_tokens`/`max_completion_tokens` parameters)
  and detected from usage/`finish_reason=length|max_tokens` (`max tokens out
  (N)`), so generation stops at the limit;
- `max-tool-calls` — max tool calls per turn;
- `max-iter` — max LLM+tool iterations per turn.

All default to `off` (unlimited). Priority when several limits are reached:
`max-tokens-in` > `max-tokens-out` > `max-tool-calls` > `max-iter`. Limits
stop after a complete tool batch, keeping every `tool_call` paired with its
`tool_result`.

The TUI stats line shows all counters and limits:
`— 123 ms | iter CUR/LIMIT | calls CUR/LIMIT | in TOK/LIMIT | out TOK/LIMIT`.

Resource notes: pi defaults to `DEFAULT_MAX_BYTES=51200` and
`DEFAULT_MAX_LINES=2000` for tool-output truncation; opencode exposes
configurable tool-output limits and a `webfetch` timeout up to 120 s. Pony
keeps configurable caps for every new network/file/session tool, caps
background output while writing, uses adaptive polling for foreground jobs,
and cleans per-call temp files and atomic meta rewrites. Plain `exec`/tool
results are capped at `PONY_EXEC_MAX` / `PONY_TOOL_RESULT_MAX` (256 KiB by
default, matching earlier behavior; lower them if you want tighter limits).

## Sessions

Sessions are JSONL files in `$PONY_SESSIONS_DIR`
(`~/.pony/sessions/<id>.output.jsonl`; 6-character random `a-z0-9` ids). The
matching event log is `<id>.input.jsonl`; there is no separate `.output`
sidecar:

```jsonl
{"type":"meta","version":1,"model":"...","provider":"...","cwd":"...","created":"...","title":"...","goal":"...","goal_status":"active","goal_rounds":0,"goal_reason":"","todos":"..."}
{"role":"user","content":"..."}
{"role":"assistant","content":"...","tool_calls":[{"id":"...","name":"read","arguments":"{\"path\":\"...\"}"}]}
{"role":"tool","tool_call_id":"...","content":"..."}
```

- One JSON message per line; appended incrementally. On Ctrl-C/stream error,
  unfinished messages from the current tool batch are rolled back.
- Session meta (`title`, goal fields, `todos`) is rewritten atomically with a
  unique temp file.
- `--list-sessions` and `/ls` show sessions whose `meta.cwd == $PWD`;
  `--list-sessions-all`, `/lsa` and `/sessions` show all sessions. Both use
  global newest-first indexes:

  ```
  index | id | title(15) | created | updated | msg_count | dir
  ```

  `created` is from meta, `updated` from file mtime (UTC), `title` is fixed
  width 15 characters, and `dir` shortens `$HOME` to `~`.
- Resume switches to `meta.cwd` when it exists and prints the last
  `PONY_RESUME_TAIL` messages in readable form for interactive resume
  (suppressed by `--quiet` and when `-p`/`-b` is supplied, so only the new
  answer is shown).
- Export produces `type: "pony-session"` JSON; import accepts any `*-session`
  type (JSON or JSONL), either into a new session or via `--import`.
- While a session is active, the process writes a pid file
  `<id>.output.jsonl.pid` (removed on exit) used by `session_interrupt`.

## TUI

`/help` lists all commands and keys. Summary:

- `/help`, `/plan`, `/build`, `/btw`, `/mode [build|plan|btw]`,
  `/limit [max-tokens-in|max-tokens-out|max-tool-calls|max-iter] [N|off]`
  (show/set limits; default/off = unlimited; priority max-tokens-in >
  max-tokens-out > max-tool-calls > max-iter)
- `/model [name|N|name#var]`, `/models`, `/variants`, `/variant [name|N|off]`
- `/provider [name|N]`, `/providers`
- `/compact`, `/reload`, `/title [title]`, `/rename [title]`
- `/vars [NAME]` (alias `/env`) — list PONY_* runtime variables in `export`
  form, or show one key (with or without the `PONY_` prefix)
- `/revert [N]` — remove the last N messages (default 1) from the active
  session and its JSONL file, clear the screen, and redraw the remaining
  transcript; external `kill -INT "$PONY_PID"` aborts an in-progress stream
  and rolls back partial output
- `/goal <objective>`, `/goal [pause|resume|clear]`, `/btw <question>`
- `/attach <file>` (queue an attachment; type auto-detected), `/refresh` (Ctrl-R), `/skills`, `/skill <id|N>`, `/tools`, `/system`, `/stats` (session/context summary plus tokens in/out, steps and tool calls)
- `/send <session_id/index> <event_json>` — append a JSONL event to a session input log (`-` reads stdin)
- `/ps` — list the current pony process and its subprocesses/PIDs
- `/ls`, `/lsa`, `/sessions`, `/new`, `/clear`
- `/delete [N|id]`, `/rm [N|id]` (without argument: list current-dir sessions
  and prompt for a choice), `/export [file]`, `/import <file>`
- `/editor [text]` (Ctrl-E), `/quit`, `/exit`
- `!cmd` — run a shell command; `!!cmd` — run a command, show its output on
  the screen and insert it into the editable input line for editing/sending.
- **Shift+Tab** switches build/plan/btw and preserves the draft; plain Tab
  inserts two spaces. Ctrl-C interrupts a stream/turn or cancels the input
  line. Ctrl-T cycles the model variant.
- The editable prompt starts with the pony mascot `🦄` (U+1F984):
  `🦄 build/plan/btw [variant] >` (or `[(none)]` when the model has no variants).
  The line editor accounts for the emoji's two-column terminal width.

The line editor (`lib/awk/lineedit.awk`, `stty` + POSIX awk, no readline) is
UTF-8-aware and supports arrows, Home/End, Ctrl-A/U/K/W, Ctrl-E, Ctrl-R,
Ctrl-T, Alt+Enter for multiline input, Ctrl-C cancel, Ctrl-D EOF. Up/Down
navigate command history (`PONY_HISTORY_FILE`, up to `PONY_HISTORY_MAX`
entries); in multiline input they move vertically between lines.

## CLI

`[ ]` marks optional parameters, `< >` required parameters.

```
pony [options]
pony --send <session_id/index> [event_json]

  --api-base <url>                  override provider API base URL (e.g. http://127.0.0.1:8080/v1)
  -a, --attach <file>               attach a file (repeatable; type auto-detected)
  -b, --btw <question>              side question using session context, not saved
  -c, --conf <file>                 extra config file, sourced after the main configs
  --delete-session <id>             delete a session (id/index/latest) and exit
  --directory <dir>                 directory stored as meta.cwd by --import (default: cwd)
  -e, --exec <cmd>                  run a shell command and exit (no session created)
  --export [id]                     export session as JSON to stdout (default: latest)
  -f, --follow [id]                 follow a session and print new messages
  --goal <objective>                run /goal: autonomous rounds until reviewer says done
  -h, --help                        this help
  --import <file>                   import exported JSON or JSONL session (new session)
  --init                            create the $PONY_HOME layout (~/.pony), then exit
  -k, --key <key>                   API key (or PONY_API_KEY / OPENAI_API_KEY / ...)
  --list-models                     list registered models and exit
  --list-providers                  list registered providers and exit
  --list-sessions                   list sessions started in current directory and exit
  --list-sessions-all               list all sessions and exit
  --list-skills                     list discovered skills and exit
  --list-variants                   list variants of the current model and exit
  --max-iter, --limit <n>           max tool-loop iterations per turn (0/off = unlimited)
  --max-tokens <n>                  alias for --max-tokens-out
  --max-tokens-in <n>               max input tokens per request (0/off = unlimited)
  --max-tokens-out <n>              max generated output tokens per request (0/off = unlimited)
  --max-tool-calls <n>              max tool calls per turn (0/off = unlimited)
  --mock-dir <dir>                  mock provider: scripted SSE turns (001.sse, 002.sse...)
  --mode <mode>                     build (default, full tools) | plan (read-only planning)
  -m, --model <name>                model name or alias from model_register
  --no-session-input                run without input file and polling
  -n, --no-session-output           run without output file; session in memory only
  -p, --prompt <text|->             one-shot prompt; use '-' to read stdin
  --provider <name>                 openai | anthropic | mock | provider_register profile
  -q, --quiet                       only final assistant output (no stream/tools/notes/color)
  --raw                             print raw provider response stream verbatim (non-interactive)
  --sanitize                        with --export: redact title and cwd
  --send <session_id/index> [event_json]
                                    append JSONL event to session input file (stdin if omitted or '-')
  -s, --session <id/index/latest>   resume session (use with -p to continue)
  --title <session_id/index/latest> <title>
                                    set a session title ("" = auto title)
  --variant <name>                  select a model variant (or -m MODEL#VARIANT)
  --version                         print version and exit

examples:
  pony -s latest -p "continue the task"   resume session and run a prompt in its context
  pony -s latest -b "what changed?"       resume session and ask a one-off side question (no history output)
```

## Configuration reference

All knobs can be set in config or exported as `PONY_*` environment variables.
See `config/pony.conf` for the complete annotated template.

The default system prompt is minimal: a short preamble followed by dynamic
`<tools>` and `<rules>` sections generated only for active tools. Tool
contracts stay in the JSON schemas. Use `PONY_SYSTEM_PROMPT` /
`PONY_SYSTEM_PROMPT_FILE` to replace the base prompt, or
`PONY_APPEND_SYSTEM_PROMPT` / `PONY_APPEND_SYSTEM_PROMPT_FILE` to add
instructions without replacing it; the `system_prompt()` hook takes precedence
over both.

| Variable | Default | Meaning |
|---|---|---|
| `PONY_HOME` | `~/.pony` | Unified config/state directory |
| `PONY_DATA_DIR` | `$PONY_HOME` (`~/.pony`) | Data/sessions directory (merged into `PONY_HOME`) |
| `PONY_SESSIONS_DIR` | `$PONY_DATA_DIR/sessions` | Sessions |
| `PONY_OUTPUT_FILE` | `$PONY_SESSIONS_DIR/<id>.output.jsonl` | Active session log (derived) |
| `PONY_INPUT_FILE` | `<id>.input.jsonl` (ephemeral `$PN_TMP/input.jsonl`) | JSONL input events (derived) |
| `PONY_INPUT_POLL_INTERVAL` | `10` | Input poll interval seconds |
| `PONY_PROVIDER` | `openai` | Provider profile/protocol |
| `PONY_MODEL` | `gpt-4o-mini` | Model alias |
| `PONY_VARIANT` | — | Default variant |
| `PONY_API_BASE` / `PONY_API_KEY` | — | Endpoint/key overrides |
| `PONY_MAX_TOKENS_IN` | `off` | Max input tokens per request (`off`/`0` = unlimited); checked against the built request estimate and provider usage |
| `PONY_MAX_TOKENS_OUT` | `off` | Max generated output tokens per request (`off`/`0` = unlimited); sent as `max_tokens`; Anthropic falls back to `8192` when off because the API requires it |
| `PONY_MAX_TOOL_CALLS` / `PONY_MAX_ITER` | `off` / `off` | Max tool calls / LLM iterations per turn (`off`/`0` = unlimited) |
| `PONY_REQUEST_TIMEOUT` | `0` | Request timeout seconds (0 = per-profile/none) |
| `PONY_MODE` / `PONY_PLAN_DISABLE_TOOLS` | `build` / `write edit patch` | Mode and disabled tools in plan |
| `PONY_GOAL_MAX_ROUNDS` / `PONY_GOAL_MAX_CHARS` | `50` / `4000` | Goal round/objective limits |
| `PONY_GOAL_JUDGE_MAX_TOKENS` / `PONY_GOAL_TOOL_MAX` | `1024` / `8192` | Reviewer limits |
| `PONY_EDITOR` | — | Editor for `/editor` (else `$VISUAL`, `$EDITOR`) |
| `PONY_SANITIZE` | `0` | `--export`: redact title/cwd |
| `PONY_READ_MAX` | `262144` | `read` output cap (bytes) |
| `PONY_EXEC_MAX` | `262144` | `exec`/background output cap (bytes) |
| `PONY_TOOL_RESULT_MAX` | `262144` | Any tool result cap (bytes) |
| `PONY_EXEC_TIMEOUT` | `120` | Foreground `exec` timeout seconds (0 = none) |
| `PONY_EXEC_SHELL` | `/bin/sh` | Shell used by `exec` |
| `PONY_GLOB_LIMIT` / `PONY_GLOB_MAX` | `100` / `1000` | `glob` result limits |
| `PONY_GLOB_SCAN_MAX` | `50000` | `glob` max entries scanned |
| `PONY_PATCH_MAX` / `PONY_PATCH_FILE_MAX` | `262144` / `4194304` | `patch` text/file limits |
| `PONY_WEBFETCH_MAX` / `PONY_WEBFETCH_TIMEOUT` | `131072` / `30` | `webfetch` byte/timeout limits |
| `PONY_WEBSEARCH_MAX` / `PONY_WEBSEARCH_URL` | `5` / DuckDuckGo HTML | Search results/URL template |
| `PONY_WEBSEARCH_TIMEOUT` / `PONY_WEBSEARCH_MAX_BYTES` | `30` / `1048576` | Search timeout/raw HTML cap |
| `PONY_TODO_MAX` | `100` | `todowrite` item limit |
| `PONY_BG_DIR` / `PONY_BG_OUTPUT_MAX` / `PONY_BG_KEEP` | `$PONY_HOME/bg` / `8192` / `50` | Background jobs |
| `PONY_SECRETS_DIR` | `$PONY_HOME/secrets` | Local secret store (`~/.pony/secrets`) |
| `PONY_SESSION_SEARCH_LIMIT` / `..._MAX_BYTES` / `..._MAX_FILES` | `5` / `4194304` / `1000` | `session_search` limits |
| `PONY_SESSION_READ_LIMIT` / `..._MAX` / `..._MAX_BYTES` | `7` / `20000` / `16777216` | `session_read` limits |
| `PONY_TOOLS_ENABLE` / `PONY_TOOLS_DISABLE` | — | Tool allowlist/denylist |
| `PONY_SKILLS` / `PONY_SKILLS_DIRS` | `auto` / — | Skill discovery |
| `PONY_SKILL_RESOURCE_LIST_MAX` / `PONY_SKILL_RESOURCE_MAX` | `200` / `262144` | Skill resource list/read limits |
| `PONY_SYSTEM_PROMPT` / `PONY_SYSTEM_PROMPT_FILE` | — / `prompts/system.md` | System prompt (replace base) |
| `PONY_APPEND_SYSTEM_PROMPT` / `PONY_APPEND_SYSTEM_PROMPT_FILE` | — | Extra system instructions appended after the base prompt |
| `PONY_AGENTS` / `PONY_AGENTS_MAX` | `auto` / `32768` | `AGENTS.md`/`AGENT.md` hierarchy injection and per-file cap |
| `PONY_COMPACT` / `..._RESERVE` / `..._KEEP_TOKENS` / `..._MAX_TOKENS` / `..._TOOL_MAX` | `auto` / `16384` / `20000` / `8192` / `16384` | Compaction |
| `PONY_MODEL_CONTEXT` / `PONY_MODEL_OUTPUT` | `0` / `0` | Limits for unregistered models |
| `PONY_MODEL_INPUT_MODALITIES` / `PONY_MODEL_OUTPUT_MODALITIES` | `text,image` / `text` | Modalities for models without explicit `model_modalities` |
| `PONY_MEDIA_MAX_BYTES` | `20971520` | Max decoded bytes per attachment |
| `PONY_IMAGE_AUTO_RESIZE` / `PONY_IMAGE_MAX_WIDTH` / `PONY_IMAGE_MAX_HEIGHT` | `1` / `2000` / `2000` | Image processing limits |
| `PONY_IMAGE_MAX_BASE64_BYTES` | `5242880` | Max Base64 bytes for an image |
| `PONY_CONNECT_TIMEOUT` / `PONY_STREAM_IDLE_TIMEOUT` | `30` / `300` | Connection and idle-stream timeout seconds |
| `PONY_IGNORE` | — | Ignore globs (`dir/**`, files) |
| `PONY_SESSION_PREVIEW` / `..._TITLE_MAX` | `60` / `120` | Session list preview/title |
| `PONY_RESUME_TAIL` / `..._MSG_MAX` / `..._TOOL_MAX` | `6` / `400` / `400` | Resume view |
| `PONY_HISTORY_FILE` / `PONY_HISTORY_MAX` | `$PONY_HOME/history` / `500` | TUI history |
| `PONY_FOLLOW_INTERVAL` | `0.5` | `--follow` poll seconds |
| `PONY_COLOR` / `PONY_NO_COLOR` / `PONY_QUIET` / `PONY_RAW` | `auto` / `0` / `0` / `0` | Output modes |
| `PONY_MOCK_DIR` | — | Mock provider turns |
| `PONY_DEBUG` / `PONY_KEEP_TMP` | — | Debug log / keep state dir |

## Hooks

Optional functions called when defined:

```sh
hook_init()              { ... }   # after config and extensions are loaded
hook_tool_pre  NAME      { ... }   # before a tool call
hook_tool_post NAME  RC  { ... }   # after a tool call (RC is the real code)
system_prompt()          { ... }   # replace the base system prompt
```

## Custom tools and extensions

```sh
# ~/.pony/extensions/now.sh
tool_register now "Print the current date and time in UTC." \
  '{"type":"object","properties":{},"required":[]}'

tool_now() {
  date -u '+%Y-%m-%d %H:%M:%S UTC'
}
```

The schema (`$3` to `tool_register`) is sent to the model as
`parameters`/`input_schema`. Dispatch is by function name `tool_<name>`, so an
extension can override a built-in. Extension tools that create temporary files
should use `${PN_TOOL_TMP:-$PN_TMP}` because tool calls run in parallel.

### Skills (progressive disclosure)

`pony --init` creates `$PONY_HOME/skills/`. A skill is a directory containing
`SKILL.md` with YAML frontmatter (`name`, `description`) plus optional
`references/`, `assets/`, and `scripts/` directories:

```
$PONY_HOME/skills/pdf/
├── SKILL.md
├── references/guide.md
├── assets/template.txt
└── scripts/check.sh
```

Loading is progressive:

1. **Catalog (level 1)** — the system prompt lists only each skill's
   `id`/`name` and `description`.
2. **Instructions (level 2)** — when a task matches, call `skill` with
   `{"id":"pdf"}` to load `SKILL.md`; the result includes names (not contents)
   of bundled files.
3. **Resources (level 3)** — load or run only what the current step needs:
   - `skill {"id":"pdf","action":"list"}` — list bundled paths
   - `skill {"id":"pdf","action":"read","path":"references/guide.md"}` — read one file
   - `skill {"id":"pdf","action":"run","script":"scripts/check.sh","args":"arg1 arg2"}` — run one script

Relative resource paths are resolved inside the skill directory with traversal
and symlink-escape checks. Resource reads and runs are bounded by
`PONY_SKILL_RESOURCE_MAX` / `PONY_EXEC_MAX`; script output is secret-scrubbed.
`/skills` (descriptions shortened to 30 characters) and `/skill <id>` remain available in the TUI.

## Mock provider

`PONY_MOCK_DIR` contains scripted turns `001.sse`, `002.sse`, ... in normal
OpenAI SSE format (or `.txt` raw payloads). Each LLM call consumes the next
turn:

```sh
mkdir -p mock
cat > mock/001.sse <<'EOF'
data: {"choices":[{"index":0,"delta":{"content":"reading"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"read","arguments":"{\"path\":\"README.md\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
EOF
cat > mock/002.sse <<'EOF'
data: {"choices":[{"index":0,"delta":{"content":"It is a README."},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
EOF

pony --provider mock --mock-dir mock -p "read it"
```

## Benchmark

`tools/bench.py` compares pony, pi and opencode against a local mock
OpenAI-compatible SSE server with isolated configurations (12 cold-start and 7
one-shot runs, medians; no tools are executed). Reference run on Linux 7.3.4
x86_64, AMD Ryzen AI 9 H 365 (20 threads), 29 GiB RAM, Node v26.13.0
(2026-12-24), with pony 0.55.9, pi 1.5.2 and opencode v2.5.1:

| Metric | pony 0.55.9 | pi 1.5.2 | opencode v2.5.1 |
|---|---|---|---|
| Runtime | POSIX sh + awk + curl/wget | Node.js | native binary (bundled) |
| Installed footprint | ~0.7 MB repo (~9k LOC) | ~160 MB npm package | ~1.1 GB npm package (262 MB active Linux binary) |
| CLI startup (`--version`), median | 2.5 ms | 900.6 ms | 332.1 ms |
| CLI startup peak RSS | 0.6 MB | 100.2 MB | 89.7 MB |
| One-shot mock turn, median | 56.2 ms | 1380.3 ms | 5981.3 ms |
| One-shot mock turn peak RSS | 21.4 MB | 114.7 MB | 610.9 MB |
| HTTP requests per turn | 1 | 1 | 1 (`--title` set) |
| Request bytes | 9724 | 5477 | 20497 |

On the same host, pony 0.31.7 measured about 8.1 ms CLI startup / 3.7 MB RSS and 226.5 ms one-shot mock turn / 21.5 MB RSS (same prompt/config; 8940 request bytes); pony 0.41.1 measured 13.0 ms / 5.9 MB and 181.3 ms / 28.9 MB. The 0.55.9 release is faster and lighter on startup than 0.31.7 and ~4.1× faster on the one-shot turn, with essentially the same turn RSS.

Commands: `python3 tools/bench.py`. The mock server returns a fixed `OK`
stream; latency excludes external API/model time. pi runs with `--offline
--no-session --no-skills --no-context-files --no-mcp`; opencode runs with
`--standalone --title bench` (private server, title-model request skipped);
pony runs with `--no-session-output -q`. The benchmark driver requires Python 3 only
for the local HTTP server and RSS sampling; pony itself has no Python
dependency.

## Tests

```sh
dash test/run.sh
bash test/run.sh
busybox sh test/run.sh
```

The suite is hermetic (fake `PONY_HOME` with include chain/extensions, isolated
project/data dirs, mock SSE turns) and currently has **764 checks** covering:
JSON/SSE parsing, UTF-8 (Cyrillic, `\u` escapes, surrogate pairs, truncation),
e2e read/write/edit/exec flows, hooks and extension tools, resume and session
ids, provider/model registry and overrides, AGENTS.md, grep ignore, compaction
(including live-streamed summary output), stream errors/rollback, live
streaming (`[reasoning]` / `[content]` live labels), thinking deltas, skills, colors, exec limits/rc, modes and prompt
consistency with built-in tools, dynamic prompt sections/active-tool lists, line editor keys (including Shift+Tab vs
Tab), export/import, goal rounds/reviewer, btw, index selection, `!!cmd`,
quiet/raw modes, 6-char session ids, refresh/follow, compact session list,
cwd transitions, model parameters/variants, session delete, `/reload`,
`/title`, tool `pony`, glob/patch/todowrite/webfetch/websearch/secrets/session
search/session read/session interrupt, background jobs (background start,
timeout -> background, cancel, deferred `<background-result>`), token limits
(including provider-usage and `finish_reason` paths), UTF-8 boundary truncation
for exec output/transcript/preview, JSON paths with spaces, secret scrubbing
and precedence, import role validation, btw submit routing, and busybox
portability.

UTF-8: all internal awk invocations use `LC_ALL=C`; byte-oriented processing
preserves UTF-8 bytes and `\uXXXX` decoding emits valid UTF-8 on mawk, gawk and
busybox awk.

## Architecture

```
bin/pony            entry point: CLI parsing, state dir, traps, modes
lib/
  util.sh           portability: timestamps, truncation, process-tree kill, cleanup
  json.sh           wrappers over jsonlib.awk / json-field.awk
  config.sh         defaults, include/source, reload, environment snapshot
  registry.sh       providers/models/params/variants + runtime switches
  tools.sh          tool registry + built-in tools + background/secrets helpers
  skills.sh         SKILL.md discovery + progressive-disclosure loader/resources
  mode.sh           build/plan/btw modes
  llm.sh            OpenAI/Anthropic/mock streaming, request builder
  session.sh        JSONL sessions: new/resume/append/list/rename/export/import/pid
  compact.sh        context threshold, summary replacement, live output
  goal.sh           /goal objective, rounds, reviewer, pause/resume/clear
  tui.sh            colors, banner, prompt loop, slash commands, btw/editor/export
  agent.sh          agent loop, parallel tool execution, deferred results
  awk/
    jsonlib.awk, json-field.awk          JSON parsing/escaping/arrays
    session-meta.awk, session-preview.awk, utf8-trunc.awk
    session-export.awk, session-import.awk
    session-search.awk, session-read.awk
    glob-match.awk, patch-apply.awk, todos.awk
    html2text.awk, urlencode.awk, websearch-parse.awk
    secrets-scrub.awk, json-array-strings.awk
    model-params.awk, tools-schemas.awk, build-request.awk
    sse-openai.awk, sse-anthropic.awk, transcript.awk, compact-cut.awk
    goal-verdict.awk, skill-parse.awk, skills-list.awk, lineedit.awk
prompts/            system, plan, btw, goal, goal-judge, compact-*
config/pony.conf    annotated configuration template (English)
extensions/         example extension
test/run.sh         hermetic test suite
tools/bench.py      pony/pi/opencode local benchmark
```

## Known limitations

- TUI background results wake the session before the next prompt/read, not
  while the line editor is blocked waiting for a keypress.
- No autocomplete in the TUI; line editing is basic (history is single-line
  only; long wrapped lines are positioned approximately).
- `/editor` and Ctrl-E send the saved text immediately without returning to
  the one-line composer.
- `patch` implements a validated subset of the opencode `*** Begin Patch`
  format with exact hunk matching (no fuzzy context matching).
- `websearch` parses DuckDuckGo HTML (or a custom `PONY_WEBSEARCH_URL`
  template) and is bounded by the configured limits; it does not provide a
  full search-provider abstraction.
- `session_search` is a linear scan over session files (bounded by file size,
  file count and message count), not a persistent full-text index.
- `request_secret` prompts only when a terminal/`PONY_SECRET_INPUT` is
  available; otherwise set the variable in the environment first.
- Background jobs are local child processes; process-tree termination uses
  Linux `/proc/*/children` when available and falls back to killing the
  recorded pid.

## Acknowledgements

Pony was inspired by my beautiful wife, who loves horses and ponies — the
project name and its 🦄 mascot are a tribute to her.

## License

Dual-licensed, at your option, under:

- [GNU General Public License v3.0 (GPLv3)](https://www.gnu.org/licenses/gpl-3.0.html)
- [From AI With Love (FAIWL)](https://github.com/m374c0r3/faiwl)

See [LICENSE](LICENSE) for details.
