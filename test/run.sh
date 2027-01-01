#!/bin/sh
# test/run.sh — pony test suite.
#
# Usage: test/run.sh [sh-interpreter]
#   e.g. test/run.sh busybox sh   (runs the suite under busybox ash)
#
# Everything is hermetic: fake PONY_HOME, fake data dir, mock provider
# (scripted SSE turns), isolated project dir.

PN_TEST_SRC=$(cd "$(dirname "$0")/.." && pwd)
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_SH="$*"
[ -n "$PN_SH" ] || PN_SH=sh
PASS=0
FAIL=0
T=$(mktemp -d "${TMPDIR:-/tmp}/pony-test.XXXXXX")

cleanup() { rm -rf "$T"; }
trap cleanup EXIT

ok()   { PASS=$((PASS + 1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
ko()   { FAIL=$((FAIL + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }

assert_eq() { # DESC EXPECTED ACTUAL
	if [ "$2" = "$3" ]; then ok "$1"; else
		ko "$1 (expected [$2] got [$3])"
	fi
}

assert_contains() { # DESC FILE STRING (basic regex, like grep)
	if grep -q "$3" "$2" 2>/dev/null; then ok "$1"; else ko "$1 (no [$3] in $2)"; fi
}

assert_contains_fixed() { # DESC FILE LITERAL STRING
	if grep -Fq -- "$3" "$2" 2>/dev/null; then ok "$1"; else ko "$1 (no literal [$3] in $2)"; fi
}

section() { printf '\n== %s\n' "$1"; }

# ---------------------------------------------------------------------------
# fixture: project + mock turns + fake config home
#
mkdir -p "$T/proj" "$T/confhome/extensions" "$T/data" "$T/mock" "$T/mock2"

printf '# Mock Project\n\nhello from readme\n' > "$T/proj/README.md"

# scenario A: model calls read(README.md), then answers
cat > "$T/mock/001.sse" <<'SSE'
data: {"id":"1","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}

data: {"choices":[{"index":0,"delta":{"content":"Let me read it."},"finish_reason":null}]}

data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"read","arguments":""}}]}}]}

data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"path\": \"README.md\"}"}}]}}]}

data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}

data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls","usage":{"prompt_tokens":11,"completion_tokens":7}}]}

data: [DONE]
SSE

cat > "$T/mock/002.sse" <<'SSE'
data: {"id":"2","choices":[{"index":0,"delta":{"role":"assistant","content":"The README says: hello from readme."},"finish_reason":null}]}

data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop","usage":{"prompt_tokens":21,"completion_tokens":12}}]}

data: [DONE]
SSE

# scenario B: custom tool `now` (from extension) + edit flow
cat > "$T/mock2/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"checking clock"},"finish_reason":null}]}

data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"c_now","function":{"name":"now","arguments":"{}"}}]}}]}

data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"c_edit","function":{"name":"edit","arguments":""}}]}}]}

data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"function":{"arguments":"{\"path\": \"README.md\", \"old_text\": \"hello from readme\", \"new_text\": \"hello from pony\"}"}}]}}]}

data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]
SSE

cat > "$T/mock2/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Done: clock checked, file edited."},"finish_reason":null}]}

data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

data: [DONE]
SSE

# nested include chain: confhome/pony.conf -> sub/a.conf -> sub/b.conf,
# then back to confhome for extra.conf (verifies directory stack restore)
mkdir -p "$T/confhome/sub"
cat > "$T/confhome/sub/b.conf" <<'EOF'
# deepest included fragment
NESTED_INCLUDE_MARKER=1
EOF
cat > "$T/confhome/sub/a.conf" <<'EOF'
include "b.conf"
EOF

# fake global config: include-chain + extension
cat > "$T/confhome/pony.conf" <<EOF
# global config — sourced
PONY_PROVIDER="mock"
PONY_MODEL="from-global-conf"
PONY_MAX_ITER="9"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF

cat > "$T/confhome/extra.conf" <<'EOF'
# included fragment — sets the marker model name
PONY_MODEL="from-include"

# named provider/model registry entry (wire id differs from the alias)
provider_register p_openai openai "http://example.invalid/v1" "K" 900
model_register m_alias p_openai "wire-model-xyz" 400 32
EOF

# include it from the global config (after the nested include!)
cat >> "$T/confhome/pony.conf" <<'EOF'
include "sub/a.conf"
include "extra.conf"
EOF

# extension with the `now` tool
cat > "$T/confhome/extensions/t_now.sh" <<'EOF'
tool_register now "Print the current date and time in UTC." \
	'{"type":"object","properties":{},"required":[]}'
tool_now() { date -u '+%Y-%m-%d %H:%M:%S UTC'; }
hook_tool_post() {
	printf '%s\t%s\t%s\n' "$(date +%s)" "$1" "$2" \
		>> "$PONY_DATA_DIR/tool-calls.log"
}
EOF

# ---------------------------------------------------------------------------
# helpers: run the harness hermetically

run_pony() { # args... (prompt via -p)
	(
		cd "$T/proj" || exit 1
		PONY_HOME="$T/confhome" \
		PONY_DATA_DIR="$T/data" \
		PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" \
			--mock-dir "$T/mock" \
			"$@"
	)
}

# ---------------------------------------------------------------------------
section "unit: json roundtrip"

# shellcheck disable=SC1090
. "$PN_TEST_SRC/lib/util.sh"
# shellcheck disable=SC1090
. "$PN_TEST_SRC/lib/json.sh"
PN_CACHE="$T/unit-tmp"
mkdir -p "$PN_CACHE"

_in='a"b\c
d	e'
_rt=$(printf '%s' "$_in" | json_esc | json_unesc)
assert_eq "esc/unesc roundtrip" "$_in" "$_rt"

_rt_nl=$(printf 'abc\n\n' | json_esc)
assert_eq "json: esc keeps one of two trailing newlines" 'abc\n' "$_rt_nl"

_n=$(printf '{"usage":{"prompt_tokens":42}}' | json_get_num prompt_tokens)
assert_eq "json_get_num" "42" "$_n"

_s=$(printf '{"a":{"x":1},"b":2}' | json_get_sub a)
assert_eq "json_get_sub" '{"x":1}' "$_s"

# paths with spaces and glob characters must survive -v OUT/INFILE passing
mkdir -p "$T/unit-tmp/json space"
printf '%s' '{"path":"a b/c"}' > "$T/unit-tmp/json space/args file.json"
json_get path "$T/unit-tmp/json space/out file.json" "$T/unit-tmp/json space/args file.json"
assert_eq "json: OUT/INFILE keep spaces" "a b/c" "$(cat "$T/unit-tmp/json space/out file.json")"

printf '%s' '{"enabled":true}' > "$T/unit-tmp/flag-true.json"
printf '%s' '{"enabled":"yes"}' > "$T/unit-tmp/flag-yes.json"
printf '%s' '{"enabled":false}' > "$T/unit-tmp/flag-false.json"
if json_flag enabled "$T/unit-tmp/flag-true.json"; then ok "json_flag: JSON true"; else ko "json_flag: JSON true"; fi
if json_flag enabled "$T/unit-tmp/flag-yes.json"; then ok "json_flag: string yes"; else ko "json_flag: string yes"; fi
if json_flag enabled "$T/unit-tmp/flag-false.json"; then ko "json_flag: false is false"; else ok "json_flag: false is false"; fi
_bad_json=$(printf 'A\243B\320\277C' | LC_ALL=C awk -f "$PN_TEST_SRC/lib/awk/jsonlib.awk" -f "$PN_TEST_SRC/lib/awk/json-field.awk" -v MODE=esc)
assert_eq "json_esc: invalid UTF-8 replaced, valid UTF-8 preserved" "$(printf 'A\357\277\275B\320\277C')" "$_bad_json"
: > "$T/unit-tmp/req-tools.jsonl"
: > "$T/unit-tmp/req-sys.txt"
printf '{"role":"user","content":"A\243B"}\n' > "$T/unit-tmp/req-bad.jsonl"
LC_ALL=C awk -f "$PN_TEST_SRC/lib/awk/jsonlib.awk" -f "$PN_TEST_SRC/lib/awk/build-request.awk" \
	-v MODEL=m -v FORMAT=openai -v MAX_TOKENS=0 -v FORCE_MAX=0 \
	-v TOOLS_FILE="$T/unit-tmp/req-tools.jsonl" -v SYS_FILE="$T/unit-tmp/req-sys.txt" \
	-v PARAMS_FILE="$T/unit-tmp/req-empty.json" "$T/unit-tmp/req-bad.jsonl" > "$T/unit-tmp/req-bad.out" 2>/dev/null || :
if LC_ALL=C grep -qF "$(printf 'A\357\277\275B')" "$T/unit-tmp/req-bad.out" 2>/dev/null; then
	ok "request: invalid UTF-8 in stored message sanitized"
else
	ko "request: invalid UTF-8 in stored message sanitized"
fi

# ---------------------------------------------------------------------------
section "unit: utf-8 (cyrillic escapes, raw roundtrip, surrogate pairs)"

cat > "$T/unit-tmp/ru.json" <<'EOF'
{"content":"\u041f\u0440\u0438\u0432\u0435\u0442, \u043c\u0438\u0440 \ud83d\ude00"}
EOF
_ru=$(json_get content "" "$T/unit-tmp/ru.json")
assert_eq "utf8: \\u escapes (a-f hex digits + surrogate)" "Привет, мир 😀" "$_ru"

_rt_ru=$(printf 'Привет, мир!' | json_esc | json_unesc)
assert_eq "utf8: raw cyrillic roundtrip" "Привет, мир!" "$_rt_ru"

# ---------------------------------------------------------------------------
section "unit: sse parser"

_awk="$PN_TEST_SRC/lib/awk"
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/content.txt" \
	-v OUT_TOOLS="$T/unit-tmp/tools.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/finish.txt" \
	-v LIVE=0 < "$T/mock/001.sse" > "$T/unit-tmp/live.txt"
assert_eq "sse: content" "Let me read it." "$(cat "$T/unit-tmp/content.txt")"
assert_eq "sse: finish" "tool_calls" "$(cat "$T/unit-tmp/finish.txt")"
assert_eq "sse: tool count" "1" "$(wc -l < "$T/unit-tmp/tools.jsonl" | tr -d ' ')"
_tpath=$(sed -n '1p' "$T/unit-tmp/tools.jsonl" | json_get arguments | json_get path)
assert_eq "sse: tool args path" "README.md" "$_tpath"

# cyrillic stream: both \u-escaped and raw UTF-8 deltas must survive intact
cat > "$T/unit-tmp/ru.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"content":"\u041f\u0440\u0438\u0432\u0435\u0442 "},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"content":"мир"},"finish_reason":"stop"}]}
data: [DONE]
SSE
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/c-ru.txt" \
	-v OUT_TOOLS="$T/unit-tmp/t-ru.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/f-ru.txt" \
	-v LIVE=0 < "$T/unit-tmp/ru.sse"
assert_eq "sse utf8: escaped+raw deltas" "Привет мир" "$(cat "$T/unit-tmp/c-ru.txt")"

# [DONE] without finish_reason is a complete stream -> FINISH=stop
cat > "$T/unit-tmp/done-only.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"content":"done"},"finish_reason":null}]}
data: [DONE]
SSE
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/c-done.txt" \
	-v OUT_TOOLS="$T/unit-tmp/t-done.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/f-done.txt" \
	-v LIVE=0 < "$T/unit-tmp/done-only.sse"
assert_eq "sse: [DONE] implies stop" "stop" "$(cat "$T/unit-tmp/f-done.txt")"

# tool call id arriving in a later delta must not duplicate the call, and
# interleaved indices must be emitted in index order
cat > "$T/unit-tmp/lateid.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"name":"exec"}}]},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_late","function":{"arguments":"{}"}}]},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"ls","arguments":"{}"}}]},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":2,"id":"call_a","function":{"name":"exec","arguments":"{}"}}]},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/c-late.txt" \
	-v OUT_TOOLS="$T/unit-tmp/t-late.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/f-late.txt" \
	-v LIVE=0 < "$T/unit-tmp/lateid.sse"
assert_eq "sse: late tool id not duplicated" "1" \
	"$(grep -cF '"id":"call_late"' "$T/unit-tmp/t-late.jsonl" 2>/dev/null)"
assert_eq "sse: tool calls kept in index order" "call_late,call_b,call_a" \
	"$(sed -n 's/.*"id":"\([^"]*\)".*/\1/p' "$T/unit-tmp/t-late.jsonl" | paste -sd, -)"

# Anthropic usage counts cached input tokens as input
cat > "$T/unit-tmp/anth-usage.sse" <<'SSE'
event: message_start
data: {"type":"message_start","message":{"usage":{"input_tokens":10,"cache_creation_input_tokens":5,"cache_read_input_tokens":2}}}
event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hi"}}
event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":3}}
event: message_stop
data: {"type":"message_stop"}
SSE
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-anthropic.awk" \
	-v OUT_CONTENT="$T/unit-tmp/c-au.txt" \
	-v OUT_TOOLS="$T/unit-tmp/t-au.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/f-au.txt" \
	-v OUT_USAGE="$T/unit-tmp/u-au.txt" \
	-v LIVE=0 < "$T/unit-tmp/anth-usage.sse"
assert_eq "sse anthropic: usage sums cache input tokens" \
	'{"prompt_tokens":17,"completion_tokens":3}' "$(cat "$T/unit-tmp/u-au.txt")"
assert_eq "sse anthropic: message_stop finishes stream" "end_turn" "$(cat "$T/unit-tmp/f-au.txt")"

# non-SSE body (e.g. HTTP error JSON) is preserved in sse.raw for diagnostics
printf '%s\n' '{"error":{"message":"bad request"}}' > "$T/unit-tmp/err-body.sse"
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/c-errbody.txt" \
	-v OUT_TOOLS="$T/unit-tmp/t-errbody.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/f-errbody.txt" \
	-v OUT_RAW="$T/unit-tmp/raw-errbody.txt" \
	-v LIVE=0 < "$T/unit-tmp/err-body.sse"
if grep -qF 'bad request' "$T/unit-tmp/raw-errbody.txt" 2>/dev/null; then
	ok "sse: non-SSE error body kept in raw"
else
	ko "sse: non-SSE error body kept in raw"
fi

# non-stream chat.completion fallback: compact and pretty-printed JSON
printf '%s\n' '{"choices":[{"message":{"content":"NONSTREAM-OK"},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":2}}' > "$T/unit-tmp/nonstream.sse"
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/c-ns.txt" \
	-v OUT_TOOLS="$T/unit-tmp/t-ns.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/f-ns.txt" \
	-v OUT_USAGE="$T/unit-tmp/u-ns.txt" \
	-v LIVE=0 < "$T/unit-tmp/nonstream.sse"
assert_eq "sse: non-stream JSON content" "NONSTREAM-OK" "$(cat "$T/unit-tmp/c-ns.txt" 2>/dev/null)"
assert_eq "sse: non-stream JSON finish" "stop" "$(cat "$T/unit-tmp/f-ns.txt" 2>/dev/null)"
assert_eq "sse: non-stream JSON usage" '{"prompt_tokens":3,"completion_tokens":2}' "$(cat "$T/unit-tmp/u-ns.txt" 2>/dev/null)"
cat > "$T/unit-tmp/nonstream-pretty.sse" <<'EOF'
{
  "choices": [
    {
      "message": {
        "content": "PRETTY-OK"
      },
      "finish_reason": "stop"
    }
  ]
}
EOF
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/c-nsp.txt" \
	-v OUT_TOOLS="$T/unit-tmp/t-nsp.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/f-nsp.txt" \
	-v LIVE=0 < "$T/unit-tmp/nonstream-pretty.sse"
assert_eq "sse: multiline non-stream JSON content" "PRETTY-OK" "$(cat "$T/unit-tmp/c-nsp.txt" 2>/dev/null)"
assert_eq "sse: multiline non-stream JSON finish" "stop" "$(cat "$T/unit-tmp/f-nsp.txt" 2>/dev/null)"

# ---------------------------------------------------------------------------
section "unit: thinking deltas (openai + anthropic)"

cat > "$T/unit-tmp/think.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"step 1 "},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"reasoning_content":"step 2"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"content":"ANSWER"},"finish_reason":"stop"}]}
data: [DONE]
SSE
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/th-c.txt" \
	-v OUT_THINK="$T/unit-tmp/th-t.txt" \
	-v OUT_TOOLS="$T/unit-tmp/th-tools.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/th-f.txt" \
	-v LIVE=1 -v FLUSH=1 -v THINK_OPEN='<GR>' -v THINK_CLOSE='<R>' \
	< "$T/unit-tmp/think.sse" > "$T/unit-tmp/th-live.txt" 2>&1
assert_eq "thinking: openai reasoning_content accumulated" "step 1 step 2" "$(cat "$T/unit-tmp/th-t.txt")"
assert_eq "thinking: content separate" "ANSWER" "$(cat "$T/unit-tmp/th-c.txt")"
assert_contains_fixed "thinking: live gray label rendered" "$T/unit-tmp/th-live.txt" "<GR>[reasoning] step 1 step 2<R>"
assert_contains "thinking: live answer rendered" "$T/unit-tmp/th-live.txt" "ANSWER"
assert_contains_fixed "thinking: content marker rendered" "$T/unit-tmp/th-live.txt" "[content] ANSWER"

cat > "$T/unit-tmp/think-a.sse" <<'SSE'
event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking"}}
event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}
event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}
event: message_stop
data: {"type":"message_stop"}
SSE
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-anthropic.awk" \
	-v OUT_CONTENT="$T/unit-tmp/tha-c.txt" \
	-v OUT_THINK="$T/unit-tmp/tha-t.txt" \
	-v OUT_TOOLS="$T/unit-tmp/tha-tools.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/tha-f.txt" \
	-v LIVE=1 -v FLUSH=1 < "$T/unit-tmp/think-a.sse" > "$T/unit-tmp/tha-live.txt" 2>&1
assert_eq "thinking: anthropic thinking_delta accumulated" "hmm" "$(cat "$T/unit-tmp/tha-t.txt")"
assert_eq "thinking: anthropic text separate" "ok" "$(cat "$T/unit-tmp/tha-c.txt")"
assert_contains "thinking: anthropic live reasoning label" "$T/unit-tmp/tha-live.txt" "\[reasoning\] hmm"
assert_contains_fixed "thinking: anthropic live content marker" "$T/unit-tmp/tha-live.txt" "[content] ok"

# ---------------------------------------------------------------------------
section "unit: reasoning tokens count toward output fallback"

mkdir -p "$T/outthink/tmp" "$T/outthink/mock"
cat > "$T/outthink/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"content":"OK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
cat > "$T/outthink/test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/mode.sh"
. "$PN_TEST_SRC/lib/llm.sh"
. "$PN_TEST_SRC/lib/tui.sh"
. "$PN_TEST_SRC/lib/agent.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/outthink/tmp"
PN_PROVIDER_KIND=mock
PONY_PROVIDER=mock
PONY_MODEL=m
PONY_SYSTEM_PROMPT=small
PONY_AGENTS=off
PONY_SKILLS=off
PONY_COMPACT=off
PONY_MOCK_DIR="$T/outthink/mock"
PONY_MAX_TOKENS_IN=off
PONY_MAX_TOKENS_OUT=off
PONY_MAX_TOOL_CALLS=off
PONY_MAX_ITER=off
export PN_AWK PN_CACHE PN_PROVIDER_KIND PONY_PROVIDER PONY_MODEL \
	PONY_SYSTEM_PROMPT PONY_AGENTS PONY_SKILLS PONY_COMPACT PONY_MOCK_DIR \
	PONY_MAX_TOKENS_IN PONY_MAX_TOKENS_OUT PONY_MAX_TOOL_CALLS PONY_MAX_ITER
model_params_write() { printf '{}\n' > "\$1"; }
compact_maybe() { return 1; }
bg_collect() { PN_BG_COLLECTED=0; return 0; }
compact_reset() { :; }
tui_note() { :; }
tui_turn_stats() { :; }
tui_stream_error() { :; }
msg_count() { wc -l < "\$PN_CACHE/messages.jsonl" | tr -d ' '; }
msg_append() { printf '%s\n' "\$1" >> "\$PN_CACHE/messages.jsonl"; }
agent_run_tools() { :; }
: > "\$PN_CACHE/messages.jsonl"
: > "\$PN_CACHE/tools.schemas.jsonl"
printf '%s\n' '{"role":"user","content":"hi"}' > "\$PN_CACHE/messages.jsonl"
agent_turn
printf 'OUT=%s\n' "\$PN_LAST_OUT_TOKENS"
printf '0\n' > "\$PN_CACHE/mock_turn"
tui_btw_stats() { printf 'BTW_OUT=%s\n' "\$3"; }
tui_btw "side" > "\$PN_CACHE/btw.log" 2>&1
cat "\$PN_CACHE/btw.log"
EOF
$PN_SH "$T/outthink/test.sh" > "$T/outthink/out.txt" 2>&1
assert_contains_fixed "stats: reasoning counted in output fallback" "$T/outthink/out.txt" "OUT=10"
assert_contains_fixed "stats: reasoning counted in btw output fallback" "$T/outthink/out.txt" "BTW_OUT=10"

# ---------------------------------------------------------------------------
section "unit: prompt text (build/plan/btw) and index selection"

cat > "$T/unit-tmp/prompt-test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/tui.sh"
PN_C_GREEN='<G>'; PN_C_YELLOW='<Y>'; PN_C_GRAY='<GR>'; PN_C_DIM='<D>'; PN_C_RESET='<R>'
PONY_MODE=build; printf 'build=[%s]\n' "\$(tui_prompt_text)"
PONY_MODE=plan;  printf 'plan=[%s]\n' "\$(tui_prompt_text)"
PONY_MODE=btw;   printf 'btw=[%s]\n' "\$(tui_prompt_text)"
PONY_MODEL=m PONY_VARIANT=off PONY_MODE=build
printf 'prompt-var=[%s]\n' "\$(tui_prompt_text)"
PN_VERSION=9.9.9 PONY_PROVIDER=openai PONY_MODEL=m PONY_VARIANT= PONY_MODE=build PONY_TITLE=Example PONY_OUTPUT_FILE=/tmp/sess.output.jsonl PONY_INPUT_FILE=/tmp/inp
PN_C_BLUE=""; PN_C_BOLD=""; PN_C_GREEN=""; PN_C_DIM=""; PN_C_YELLOW=""; PN_C_GRAY=""; PN_C_RESET=""
tui_banner > "$T/unit-tmp/banner.out" 2>&1
# color switches: never/off and PONY_NO_COLOR disable ANSI
PONY_COLOR=never; PONY_NO_COLOR=0; tui_color_init
printf 'never=[%s]\n' "\$PN_C_GREEN"
PONY_COLOR=always; PONY_NO_COLOR=1; tui_color_init
printf 'nocolor=[%s]\n' "\$PN_C_GREEN"
PONY_NO_COLOR=0; PONY_COLOR=always; tui_color_init
printf 'color=[%s]\n' "\$PN_C_GREEN"
# /limit command and !! command output
tui_dispatch_line "/limit" > "$T/unit-tmp/limit-show.out" 2>&1
tui_dispatch_line "/limit max-iter 5" > "$T/unit-tmp/limit-set.out" 2>&1
tui_dispatch_line "/limit max-tool-calls 3" > "$T/unit-tmp/limit-tools.out" 2>&1
tui_dispatch_line "/limit max-tokens-in 11" > "$T/unit-tmp/limit-tin.out" 2>&1
tui_dispatch_line "/limit max-tokens-out 7" > "$T/unit-tmp/limit-tokens.out" 2>&1
tui_dispatch_line "/limit max-total-iter 5" > "$T/unit-tmp/limit-total-iter.out" 2>&1
tui_dispatch_line "/limit max-total-tool-calls 4" > "$T/unit-tmp/limit-total-tc.out" 2>&1
tui_dispatch_line "/limit max-total-tokens-in 100" > "$T/unit-tmp/limit-total-tin.out" 2>&1
tui_dispatch_line "/limit max-total-tokens-out 50" > "$T/unit-tmp/limit-total-tout.out" 2>&1
tui_dispatch_line "/limit" > "$T/unit-tmp/limit-show5.out" 2>&1
tui_dispatch_line "/limit off" > "$T/unit-tmp/limit-off.out" 2>&1
# /vars lists PONY_* runtime variables in export format
tui_dispatch_line "/vars" > "$T/unit-tmp/vars-all.out" 2>&1
tui_dispatch_line "/vars PONY_MODEL" > "$T/unit-tmp/vars-key.out" 2>&1
tui_dispatch_line "/vars model" > "$T/unit-tmp/vars-alias.out" 2>&1
# /state prints the runtime state snapshot (same format as <id>.state)
PONY_MODE=build; PONY_PROVIDER=mock; PN_PROVIDER_KIND=mock; PONY_MODEL=state-model
PN_MODEL_WIRE=state-model; PN_SESSION_NAME=s; PN_COMPACT=auto
PN_ITER=3; PN_TOOL_CALLS_TOTAL=2; PN_LAST_IN_TOKENS=123; PN_LAST_OUT_TOKENS=45
PN_STATE_STATUS=idle; PN_STATE_IDLE=1
tui_dispatch_line /state > "$T/unit-tmp/state.out" 2>&1
# !! captures command output for the prompt buffer
out=\$(tui_capture_command 'printf hello')
printf 'bang=[%s]\n' "\$out"
_tui_draft=""
tui_bang_command '!!printf bangok' > "$T/unit-tmp/bang-dispatch.out" 2>&1
printf 'bang_draft=[%s]\n' "\$_draft"
tui_help > "$T/unit-tmp/help.out" 2>&1
session_list() { printf 'LIST:%s\n' "\$1"; }
session_resume() { printf 'SWITCH:%s\n' "\$1"; }
session_print_recent() { printf 'RECENT_HISTORY\n'; }
tui_dispatch_line /ls > "$T/unit-tmp/disp-ls.out" 2>&1
tui_dispatch_line /lsa > "$T/unit-tmp/disp-lsa.out" 2>&1
tui_dispatch_line /sessions > "$T/unit-tmp/disp-sessions.out" 2>&1
tui_dispatch_line "/session abc123" > "$T/unit-tmp/disp-session.out" 2>&1
session_delete() { printf 'DEL:%s\n' "\$1"; }
tui_dispatch_line "/rm abc123" > "$T/unit-tmp/disp-rm.out" 2>&1
tui_dispatch_line "/rm" > "$T/unit-tmp/disp-rm-usage.out" 2>&1
printf 'USAGE_RC=%s\n' "\$?" >> "$T/unit-tmp/disp-rm-usage.out"
session_delete() { printf 'abc123'; }
PN_SESSION_FILE=/tmp/current/abc123.output.jsonl
tui_dispatch_line "/rm abc123" > "$T/unit-tmp/disp-rm-current.out" 2>&1
printf 'RM_CURRENT_RC=%s\n' "\$?" >> "$T/unit-tmp/disp-rm-current.out"
PN_SESSION_FILE=/tmp/current/other.output.jsonl
tui_dispatch_line "/rm abc123" > "$T/unit-tmp/disp-rm-other.out" 2>&1
printf 'RM_OTHER_RC=%s\n' "\$?" >> "$T/unit-tmp/disp-rm-other.out"
PN_SESSION_FILE=""
session_send_event() { printf 'SEND:%s:%s\n' "\$1" "\$2"; }
tui_dispatch_line '/send abc123 {"event":"signal.int"}' > "$T/unit-tmp/disp-send.out" 2>&1
sleep 0.3 &
_ps_child=\$!
tui_dispatch_line /ps > "$T/unit-tmp/disp-ps.out" 2>&1
printf 'PSCHILD=%s\n' "\$_ps_child" >> "$T/unit-tmp/disp-ps.out"
wait "\$_ps_child" 2>/dev/null
printf '%s' '{"command":"printf LONG-TOOL-CALL-VISIBILITY-MARKER-0123456789-ABCDEFGHIJKLMNOPQRSTUVWXYZ-abcdefghijklmnopqrstuvwxyz"}' > "$T/unit-tmp/toolcall-long.json"
tui_tool_call exec "$T/unit-tmp/toolcall-long.json" > "$T/unit-tmp/toolcall-long.out" 2>&1
PONY_HISTORY_FILE="$T/unit-tmp/tui-hist" PONY_HISTORY_MAX=2
tui_history_add hello
tui_history_add hello
tui_history_add world
tui_history_add again
EOF
$PN_SH "$T/unit-tmp/prompt-test.sh" > "$T/unit-tmp/prompt-test.out" 2>&1
assert_contains_fixed "prompt: build has unicorn mascot" "$T/unit-tmp/prompt-test.out" "build=[🦄 <G>build<R> [(none)] > ]"
assert_contains_fixed "prompt: plan has unicorn mascot" "$T/unit-tmp/prompt-test.out" "plan=[🦄 <Y>plan<R> [(none)] > ]"
assert_contains_fixed "prompt: btw has unicorn mascot" "$T/unit-tmp/prompt-test.out" "btw=[🦄 <GR>btw<R> [(none)] > ]"
assert_contains_fixed "colors: PONY_COLOR=never disables ANSI" "$T/unit-tmp/prompt-test.out" "never=[]"
assert_contains_fixed "colors: PONY_NO_COLOR=1 disables ANSI" "$T/unit-tmp/prompt-test.out" "nocolor=[]"
_esc_ch=$(printf '\033')
if grep -qF "color=[${_esc_ch}" "$T/unit-tmp/prompt-test.out"; then
	ok "colors: always enables ANSI"
else
	ko "colors: always enables ANSI"
fi
assert_contains_fixed "/limit: default shows PONY_MAX_TOKENS_IN" "$T/unit-tmp/limit-show.out" "export PONY_MAX_TOKENS_IN='off'"
assert_contains_fixed "/limit: default shows PONY_MAX_TOKENS_OUT" "$T/unit-tmp/limit-show.out" "export PONY_MAX_TOKENS_OUT='off'"
assert_contains_fixed "/limit: default shows PONY_MAX_TOOL_CALLS" "$T/unit-tmp/limit-show.out" "export PONY_MAX_TOOL_CALLS='off'"
assert_contains_fixed "/limit: default shows PONY_MAX_ITER" "$T/unit-tmp/limit-show.out" "export PONY_MAX_ITER='off'"
assert_contains_fixed "/limit sets max-iter as PONY_MAX_ITER" "$T/unit-tmp/limit-set.out" "export PONY_MAX_ITER='5'"
assert_contains_fixed "/limit shows current PONY_MAX_ITER" "$T/unit-tmp/limit-show5.out" "export PONY_MAX_ITER='5'"
assert_contains_fixed "/limit sets tool calls as PONY_MAX_TOOL_CALLS" "$T/unit-tmp/limit-tools.out" "export PONY_MAX_TOOL_CALLS='3'"
assert_contains_fixed "/limit sets tokens-in as PONY_MAX_TOKENS_IN" "$T/unit-tmp/limit-tin.out" "export PONY_MAX_TOKENS_IN='11'"
assert_contains_fixed "/limit sets tokens-out as PONY_MAX_TOKENS_OUT" "$T/unit-tmp/limit-tokens.out" "export PONY_MAX_TOKENS_OUT='7'"
assert_contains_fixed "/limit sets max-total-iter" "$T/unit-tmp/limit-total-iter.out" "export PONY_MAX_TOTAL_ITER='5'"
assert_contains_fixed "/limit sets max-total-tool-calls" "$T/unit-tmp/limit-total-tc.out" "export PONY_MAX_TOTAL_TOOL_CALLS='4'"
assert_contains_fixed "/limit sets max-total-tokens-in" "$T/unit-tmp/limit-total-tin.out" "export PONY_MAX_TOTAL_TOKENS_IN='100'"
assert_contains_fixed "/limit sets max-total-tokens-out" "$T/unit-tmp/limit-total-tout.out" "export PONY_MAX_TOTAL_TOKENS_OUT='50'"
assert_contains_fixed "/limit shows current PONY_MAX_TOOL_CALLS" "$T/unit-tmp/limit-show5.out" "export PONY_MAX_TOOL_CALLS='3'"
assert_contains_fixed "/limit shows current PONY_MAX_TOKENS_IN" "$T/unit-tmp/limit-show5.out" "export PONY_MAX_TOKENS_IN='11'"
assert_contains_fixed "/limit shows current PONY_MAX_TOKENS_OUT" "$T/unit-tmp/limit-show5.out" "export PONY_MAX_TOKENS_OUT='7'"
assert_contains_fixed "/limit shows current total limits" "$T/unit-tmp/limit-show5.out" "export PONY_MAX_TOTAL_TOKENS_IN='100'"
assert_contains_fixed "/limit off resets PONY_MAX_TOKENS_IN" "$T/unit-tmp/limit-off.out" "export PONY_MAX_TOKENS_IN='off'"
assert_contains_fixed "/limit off resets PONY_MAX_TOKENS_OUT" "$T/unit-tmp/limit-off.out" "export PONY_MAX_TOKENS_OUT='off'"
assert_contains_fixed "/limit off resets PONY_MAX_TOOL_CALLS" "$T/unit-tmp/limit-off.out" "export PONY_MAX_TOOL_CALLS='off'"
assert_contains_fixed "/limit off resets PONY_MAX_ITER" "$T/unit-tmp/limit-off.out" "export PONY_MAX_ITER='off'"
assert_contains_fixed "/limit off resets total limits" "$T/unit-tmp/limit-off.out" "export PONY_MAX_TOTAL_TOKENS_OUT='off'"
assert_contains "prompt: shows variant only when set" "$T/unit-tmp/prompt-test.out" "prompt-var=.*\[off\]"
case "$(head -n 1 "$T/unit-tmp/banner.out")" in
	export\ PONY_*) ok "banner: starts with export PONY_ assignment" ;;
	*) ko "banner: starts with export PONY_ assignment" ;;
esac
assert_contains_fixed "banner: model exported in display" "$T/unit-tmp/banner.out" "export PONY_MODEL='m'"
assert_contains_fixed "banner: provider displayed as PONY_PROVIDER" "$T/unit-tmp/banner.out" "export PONY_PROVIDER='openai'"
assert_contains_fixed "banner: mode displayed as PONY_MODE" "$T/unit-tmp/banner.out" "export PONY_MODE='build'"
assert_contains_fixed "banner: version displayed as PONY_VERSION" "$T/unit-tmp/banner.out" "export PONY_VERSION='9.9.9'"
assert_contains_fixed "banner: session dir displayed as PONY_SESSION_DIR" "$T/unit-tmp/banner.out" "export PONY_SESSION_DIR='$PWD'"
assert_contains_fixed "banner: session displayed as PONY_SESSION" "$T/unit-tmp/banner.out" "export PONY_SESSION='"
if grep -q "export PONY_TITLE=" "$T/unit-tmp/banner.out"; then
	ko "banner: PONY_TITLE removed from startup banner"
else
	ok "banner: PONY_TITLE removed from startup banner"
fi
assert_contains "banner: pid displayed as PONY_PID" "$T/unit-tmp/banner.out" "export PONY_PID='[0-9]"
assert_contains_fixed "banner: session file displayed" "$T/unit-tmp/banner.out" "export PONY_OUTPUT_FILE='/tmp/sess.output.jsonl'"
assert_contains_fixed "banner: input file displayed" "$T/unit-tmp/banner.out" "export PONY_INPUT_FILE='/tmp/inp'"
if grep -q '/help — commands' "$T/unit-tmp/banner.out"; then
	ko "banner: /help hint line removed"
else
	ok "banner: /help hint line removed"
fi
assert_contains_fixed "/vars: lists PONY_ variables in export format" "$T/unit-tmp/vars-all.out" "export PONY_MODEL='m'"
assert_contains_fixed "/vars: accepts PONY_ prefixed key" "$T/unit-tmp/vars-key.out" "export PONY_MODEL='m'"
assert_contains_fixed "/vars: accepts short key (duplicate key form)" "$T/unit-tmp/vars-alias.out" "export PONY_MODEL='m'"
if grep -q '^+-- pony' "$T/unit-tmp/banner.out"; then
	ko "banner: title line removed"
else
	ok "banner: title line removed"
fi
assert_contains_fixed "bang: !! captures command output" "$T/unit-tmp/prompt-test.out" "bang=[hello]"
assert_contains_fixed "bang: !! fills draft" "$T/unit-tmp/prompt-test.out" "bang_draft=[bangok]"
if [ ! -s "$T/unit-tmp/bang-dispatch.out" ]; then
	ok "bang: output is not printed twice"
else
	ko "bang: output is not printed twice"
fi
assert_contains_fixed "/state: runtime model emitted" "$T/unit-tmp/state.out" "export PONY_MODEL='state-model'"
assert_contains_fixed "/state: runtime tokens-in emitted" "$T/unit-tmp/state.out" "PN_LAST_IN_TOKENS='123'"
assert_contains_fixed "/state: runtime tokens-out emitted" "$T/unit-tmp/state.out" "PN_LAST_OUT_TOKENS='45'"
assert_contains_fixed "/state: runtime steps emitted" "$T/unit-tmp/state.out" "PN_ITER='3'"
assert_contains_fixed "/state: runtime tool calls emitted" "$T/unit-tmp/state.out" "PN_TOOL_CALLS_TOTAL='2'"
assert_contains_fixed "/state: state header emitted" "$T/unit-tmp/state.out" "# pony session state v1"
assert_contains_fixed "help: separate keys paragraph" "$T/unit-tmp/help.out" "keys"
assert_contains_fixed "help: Ctrl-V preview uses literal env names" "$T/unit-tmp/help.out" 'Ctrl-V            preview last message in $PONY_PREVIEW/$VISUAL/$EDITOR'
awk '
	/keys/ { k = NR }
	/commands/ { c = NR }
	/Shift\+Tab/ { st = NR }
	/Ctrl-C/ { cc = NR }
	/Ctrl-D/ { cd = NR }
	END { exit !(c && k && st > k && cc > k && cd > k) }
' "$T/unit-tmp/help.out" && ok "help: hotkeys moved under keys paragraph at the end" || \
	ko "help: hotkeys moved under keys paragraph at the end"
assert_contains_fixed "/ls lists sessions in current directory" "$T/unit-tmp/disp-ls.out" "LIST:cwd"
assert_contains_fixed "/lsa lists all sessions" "$T/unit-tmp/disp-lsa.out" "LIST:all"
assert_contains_fixed "/sessions aliases full list" "$T/unit-tmp/disp-sessions.out" "LIST:all"
assert_contains_fixed "/session switches to requested session" "$T/unit-tmp/disp-session.out" "SWITCH:abc123"
assert_contains_fixed "/session prints recent session history" "$T/unit-tmp/disp-session.out" "RECENT_HISTORY"
assert_contains_fixed "/rm deletes a session" "$T/unit-tmp/disp-rm.out" "deleted: DEL:abc123"
assert_contains_fixed "/rm usage: non-interactive usage" "$T/unit-tmp/disp-rm-usage.out" "usage: /rm <id|index|latest>"
if grep -q 'DEL:' "$T/unit-tmp/disp-rm-usage.out"; then
	ko "/rm without argument does not list/prompt"
else
	ok "/rm without argument does not list/prompt"
fi
assert_contains_fixed "/rm current session returns exit marker" "$T/unit-tmp/disp-rm-current.out" "RM_CURRENT_RC=9"
assert_contains_fixed "/rm other session does not exit" "$T/unit-tmp/disp-rm-other.out" "RM_OTHER_RC=0"
assert_contains_fixed "/send slash command sends event" "$T/unit-tmp/disp-send.out" "SEND:abc123:{\"event\":\"signal.int\"}"
assert_contains_fixed "/ps lists child pids" "$T/unit-tmp/disp-ps.out" "PSCHILD="
if grep -q 'sleep' "$T/unit-tmp/disp-ps.out"; then
	ok "/ps shows child process command"
else
	ko "/ps shows child process command"
fi
assert_contains_fixed "tool call: long arguments are shown in full" "$T/unit-tmp/toolcall-long.out" "LONG-TOOL-CALL-VISIBILITY-MARKER-0123456789-ABCDEFGHIJKLMNOPQRSTUVWXYZ-abcdefghijklmnopqrstuvwxyz"
if grep -q '/resume' "$T/unit-tmp/help.out"; then
	ko "help: /resume command removed"
else
	ok "help: /resume command removed"
fi
if grep -q '/env' "$T/unit-tmp/help.out"; then
	ko "help: /env alias removed"
else
	ok "help: /env alias removed"
fi
if grep -q '/session ' "$T/unit-tmp/help.out" && grep -q '/sessions ' "$T/unit-tmp/help.out"; then
	ok "help: /session and /sessions documented"
else
	ko "help: /session and /sessions documented"
fi
if grep -q '/rm <id|index|latest>' "$T/unit-tmp/help.out"; then
	ok "help: /rm usage documented"
else
	ko "help: /rm usage documented"
fi
if grep -q '/delete' "$T/unit-tmp/help.out"; then
	ko "help: /delete command removed"
else
	ok "help: /delete command removed"
fi
if grep -q '/goal \[pause|resume|clear|N\]' "$T/unit-tmp/help.out"; then
	ok "help: /goal rounds parameter documented"
else
	ko "help: /goal rounds parameter documented"
fi
if grep -qE '^    /(btw|build|plan|stats)( |$)' "$T/unit-tmp/help.out"; then
	ko "help: removed /btw /build /plan /stats commands"
else
	ok "help: removed /btw /build /plan /stats commands"
fi
if grep -qE '^    /state ' "$T/unit-tmp/help.out"; then
	ok "help: /state documented"
else
	ko "help: /state documented"
fi
if grep -q '^    /model ' "$T/unit-tmp/help.out" && grep -q '^    /models ' "$T/unit-tmp/help.out"; then
	ok "help: /model and /models documented"
else
	ko "help: /model and /models documented"
fi
awk '
	/commands/ { sec = 1; next }
	/keys/ { sec = 0 }
	sec && /^    / {
		s = $0
		sub(/^    /, "", s)
		sub(/[ \t].*/, "", s)
		print s
	}
' "$T/unit-tmp/help.out" | LC_ALL=C sort -c -f && ok "help: commands sorted alphabetically" || ko "help: commands sorted alphabetically"
PONY_HOME="$T/confhome" $PN_SH "$PN_TEST_SRC/bin/pony" --help > "$T/unit-tmp/cli-help.out" 2>&1
if ! grep -qE '^$' "$T/unit-tmp/cli-help.out" && \
	! grep -qF 'pony --send <id> [event_json]' "$T/unit-tmp/cli-help.out" && \
	! grep -qF 'examples:' "$T/unit-tmp/cli-help.out" && \
	! grep -qF 'config files may call' "$T/unit-tmp/cli-help.out" && \
	! grep -qF '.pony/pony.conf' "$T/unit-tmp/cli-help.out" && \
	! grep -qF '.pony/extensions' "$T/unit-tmp/cli-help.out"; then
	ok "--help: compact help omits extra lines and .pony"
else
	ko "--help: compact help omits extra lines and .pony"
fi
if grep -q '^options:$' "$T/unit-tmp/cli-help.out" && \
	! grep -qE '^options (with|without) short aliases:$' "$T/unit-tmp/cli-help.out"; then
	ok "--help: single options heading without section headings"
else
	ko "--help: single options heading without section headings"
fi
awk '
	/^options:/ { on = 1; next }
	/^config:/ { on = 0 }
	on && /^  -[a-z0-9]+, --/ {
		s = $0
		sub(/^  -[a-z0-9]+, --/, "", s)
		sub(/[ <\[].*/, "", s)
		print s
	}
' "$T/unit-tmp/cli-help.out" | LC_ALL=C sort -c -f && \
awk '
	/^options:/ { on = 1; next }
	/^config:/ { on = 0 }
	on && /^  --[a-z0-9-]+/ {
		s = $0
		sub(/^  --/, "", s)
		sub(/[ <\[].*/, "", s)
		print s
	}
' "$T/unit-tmp/cli-help.out" | LC_ALL=C sort -c -f && \
	ok "--help: option groups sorted alphabetically" || \
	ko "--help: option groups sorted alphabetically"
awk '
	/^options:/ { on = 1; next }
	/^config:/ { on = 0 }
	on && /^  -/ {
		s = substr($0, 3)
		if (!match(s, /  +/)) { bad = 1; next }
		col = 2 + RSTART + RLENGTH
		if (!seen) { want = col; seen = 1 }
		else if (col != want) bad = 1
		next
	}
	on && /^ / {
		match($0, /^ */)
		if (!seen || RLENGTH != want - 1) bad = 1
	}
	END { exit !(seen && !bad) }
' "$T/unit-tmp/cli-help.out" && ok "--help: wrapped descriptions aligned" || ko "--help: wrapped descriptions aligned"
awk '
	/^options:/ { on = 1; next }
	/^config:/ { on = 0 }
	on && /^  -/ {
		if ($0 ~ /^  -[a-z0-9]+, --/) { if (seen_long) bad = 1 }
		else if ($0 ~ /^  --[a-z0-9-]+/) seen_long = 1
		else bad = 1
	}
	END { exit !(seen_long && !bad) }
' "$T/unit-tmp/cli-help.out" && ok "--help: short aliases precede long-only options" || ko "--help: short aliases before long-only options"
awk 'length($0) > 100 { bad = 1 } END { exit bad }' "$T/unit-tmp/cli-help.out" && \
	ok "--help: all lines fit within 100 columns" || ko "--help: all lines fit within 100 columns"
if grep -qF '(sessions, bg, exports, cache, history) and' "$T/unit-tmp/cli-help.out"; then
	ok "--help: parenthetical text is not split across lines"
else
	ko "--help: parenthetical text is not split across lines"
fi
if grep -qF 'remove runtime files in $PONY_HOME' "$T/unit-tmp/cli-help.out" && \
	grep -qF 'remove $PONY_HOME completely' "$T/unit-tmp/cli-help.out"; then
	ok "--help: PONY_HOME rendered literally in clean/purge"
else
	ko "--help: PONY_HOME rendered literally in clean/purge"
fi
if grep -qE '^  (-e,|-l,|-la,|-n,|--ls |--list-all-sessions )' "$T/unit-tmp/cli-help.out"; then
	ko "--help: removed short aliases absent"
else
	ok "--help: removed short aliases absent"
fi
PONY_HOME="$T/confhome" $PN_SH "$PN_TEST_SRC/bin/pony" -v > "$T/unit-tmp/cli-v.out" 2>&1
assert_contains "-v: prints version" "$T/unit-tmp/cli-v.out" "pony $($PN_SH "$PN_TEST_SRC/bin/pony" --version | awk '{print $2}')"
if grep -q '^  -ab, --api-base <url>' "$T/unit-tmp/cli-help.out" && \
	grep -q '^  -st, --state <id/index/latest>' "$T/unit-tmp/cli-help.out" && \
	grep -q '^  -lm, --list-models' "$T/unit-tmp/cli-help.out" && \
	grep -q '^  -lsp, --list-system-prompts' "$T/unit-tmp/cli-help.out" && \
	grep -q '^  -sp, --system-prompt <...>' "$T/unit-tmp/cli-help.out"; then
	ok "--help: new short aliases documented"
else
	ko "--help: new short aliases documented"
fi
assert_eq "history: dedupes consecutive + caps to max" "$(printf 'world\nagain')" "$(cat "$T/unit-tmp/tui-hist")"

cat > "$T/unit-tmp/idx-test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/unit-tmp"
PONY_MODEL_CONTEXT=0 PONY_MODEL_OUTPUT=0 PONY_REQUEST_TIMEOUT=0
export PN_AWK PN_CACHE
. "$PN_TEST_SRC/lib/registry.sh"
provider_register p1 openai "http://one.invalid/v1" "K" 0
provider_register p2 openai "http://two.invalid/v1" "K" 0
model_register m_z p1 "wire-z" 100 10
model_register m_a p2 "wire-a" 200 20
config_list_models
config_switch_model 1
printf 'model1=%s wire=%s\n' "\$PONY_MODEL" "\$PN_MODEL_WIRE"
config_switch_model 2
printf 'model2=%s wire=%s provider=%s\n' "\$PONY_MODEL" "\$PN_MODEL_WIRE" "\$PONY_PROVIDER"
config_switch_provider 1
printf 'provider=%s kind=%s base=%s\n' "\$PONY_PROVIDER" "\$PN_PROVIDER_KIND" "\$PONY_API_BASE"
EOF
$PN_SH "$T/unit-tmp/idx-test.sh" > "$T/unit-tmp/idx-test.out" 2>&1
assert_contains_fixed "index: models sorted by name (m_a before m_z)" "$T/unit-tmp/idx-test.out" "1 | m_a | p2 | 200 | 20 | wire-a"
if awk '/^1 \| m_a /{a=NR} /^2 \| m_z /{b=NR} END{exit !(a && b && a < b)}' "$T/unit-tmp/idx-test.out"; then
	ok "index: model list sorted alphabetically"
else
	ko "index: model list sorted alphabetically"
fi
assert_contains_fixed "index: /model 1 selects alphabetically first" "$T/unit-tmp/idx-test.out" "model1=m_a wire=wire-a"
assert_contains_fixed "index: /model 2 selects alphabetically second" "$T/unit-tmp/idx-test.out" "model2=m_z wire=wire-z provider=p1"
assert_contains_fixed "index: /provider 1 selects first provider" "$T/unit-tmp/idx-test.out" "provider=p1 kind=openai base=http://one.invalid/v1"

# ---------------------------------------------------------------------------
section "unit: registry lookup/dedupe, base pools and provider options"
mkdir -p "$T/regtest/cache" "$T/regtest/conf"
cat > "$T/regtest/cache/testreg.tsv" <<'EOF'
dup	old	1	0	0	old
dup	new	2	0	0	new
other	o	3	0	0	other
EOF
cat > "$T/regtest/pool.txt" <<'EOF'
# endpoints
192.0.2.1:3000
192.0.2.2:443
https://example.invalid/v1
http://example.invalid:8080/v1
EOF
cp "$T/regtest/pool.txt" "$T/regtest/conf/pool.txt"
cat > "$T/regtest/test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_CACHE="$T/regtest/cache"
PONY_CONF_DIR="$T/regtest/conf"
export PN_CACHE PONY_CONF_DIR
. "$PN_TEST_SRC/lib/registry.sh"
pn_reg_row "$T/regtest/cache/testreg.tsv" dup
printf 'ROW=%s\n' "\$PN_REG_ROW"
pn_reg_row "$T/regtest/cache/testreg.tsv" missing; printf 'MISS=%s\n' "\$?"
pn_reg_dedupe "$T/regtest/cache/testreg.tsv"
printf 'DEDUP=%s\n' "\$(grep -c '^dup' "$T/regtest/cache/testreg.tsv")"
grep '^dup' "$T/regtest/cache/testreg.tsv"
printf 'BASES=%s\n' "\$(pool_bases "$T/regtest/pool.txt" | paste -sd, -)"
printf 'COUNT=%s\n' "\$(pool_count "$T/regtest/pool.txt")"
printf 'FIRST=%s\n' "\$(pool_first_base "$T/regtest/pool.txt")"
printf 'PICK=%s,%s\n' "\$(pool_pick_base "$T/regtest/pool.txt" 1 0)" "\$(pool_pick_base "$T/regtest/pool.txt" 2 0)"
provider_register p_pool openai "@pool.txt" "-" 0 "pool note" "X-Test: 1|X-Two: 2" 1
config_apply_provider p_pool; printf 'POOL_RC=%s\n' "\$?"
printf 'POOL_PATH=%s\n' "\$PONY_API_POOL"
printf 'POOL_BASE=%s\n' "\$PONY_API_BASE"
printf 'POOL_AUTH=%s KEY=%s HDRS=%s TLS=%s\n' "\$PONY_API_AUTH" "\$PONY_API_KEY" "\$PONY_API_HEADERS" "\$PONY_API_INSECURE"
provider_register p_plain openai "http://plain.invalid/v1" "-" 0
config_apply_provider p_plain
printf 'PLAIN_HDRS=[%s]\n' "\$PONY_API_HEADERS"
provider_register p_missing openai "@missing.txt" "K" 0
config_apply_provider p_missing >/dev/null 2>&1; printf 'MISSING_RC=%s\n' "\$?"
PN_REG_BULK=1
provider_register p_bulk openai "http://one.invalid/v1" "K" 0
provider_register p_bulk openai "http://two.invalid/v1" "K2" 0
PN_REG_BULK=0
pn_reg_dedupe "$T/regtest/cache/provreg"
printf 'BULK=%s\n' "\$(grep -c '^p_bulk' "$T/regtest/cache/provreg")"
awk -F "\$PN_TAB" '\$1 == "p_bulk" { print "BULK_BASE=" \$3 }' "$T/regtest/cache/provreg"
. "$PN_TEST_SRC/lib/llm.sh"
llm_write_curl_cfg "$T/regtest/curl.cfg" openai "" "" none
if grep -q 'authorization:' "$T/regtest/curl.cfg"; then echo 'CURL_AUTH_NONE=no'; else echo 'CURL_AUTH_NONE=yes'; fi
llm_write_curl_cfg "$T/regtest/curl.cfg" openai "K" "X-Test: 1|X-Two: 2" bearer
if grep -qF 'header = "X-Test: 1"' "$T/regtest/curl.cfg" && \
	grep -qF 'header = "X-Two: 2"' "$T/regtest/curl.cfg" && \
	grep -qF 'authorization: Bearer K' "$T/regtest/curl.cfg"; then
	echo 'CURL_HDRS=yes'
else
	echo 'CURL_HDRS=no'
fi
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/regtest/test.sh" > "$T/regtest/out.txt" 2>&1
assert_contains_fixed "registry: pn_reg_row returns last match" "$T/regtest/out.txt" "ROW=dup	new	2	0	0	new"
assert_contains_fixed "registry: pn_reg_row miss returns 1" "$T/regtest/out.txt" "MISS=1"
assert_contains_fixed "registry: dedupe keeps single last row" "$T/regtest/out.txt" "DEDUP=1"
assert_contains_fixed "registry: pool normalization" "$T/regtest/out.txt" "BASES=http://192.0.2.1:3000/v1,https://192.0.2.2:443/v1,https://example.invalid/v1,http://example.invalid:8080/v1"
assert_contains_fixed "registry: pool count" "$T/regtest/out.txt" "COUNT=4"
assert_contains_fixed "registry: pool first base" "$T/regtest/out.txt" "FIRST=http://192.0.2.1:3000/v1"
assert_contains_fixed "registry: pool cyclic pick" "$T/regtest/out.txt" "PICK=http://192.0.2.1:3000/v1,https://192.0.2.2:443/v1"
assert_contains_fixed "registry: relative pool resolves from config dir" "$T/regtest/out.txt" "POOL_PATH=$T/regtest/conf/pool.txt"
assert_contains_fixed "registry: pool provider applies first base" "$T/regtest/out.txt" "POOL_BASE=http://192.0.2.1:3000/v1"
assert_contains_fixed "registry: keyless auth and provider options" "$T/regtest/out.txt" "POOL_AUTH=none KEY= HDRS=X-Test: 1|X-Two: 2 TLS=1"
assert_contains_fixed "registry: absent headers stay empty" "$T/regtest/out.txt" "PLAIN_HDRS=[]"
assert_contains_fixed "registry: missing pool fails" "$T/regtest/out.txt" "MISSING_RC=1"
assert_contains_fixed "registry: bulk duplicate single row" "$T/regtest/out.txt" "BULK=1"
assert_contains_fixed "registry: bulk dedupe keeps last" "$T/regtest/out.txt" "BULK_BASE=http://two.invalid/v1"
assert_contains_fixed "registry: curl config omits auth in none mode" "$T/regtest/out.txt" "CURL_AUTH_NONE=yes"
assert_contains_fixed "registry: curl config writes extra headers" "$T/regtest/out.txt" "CURL_HDRS=yes"

# ---------------------------------------------------------------------------
section "e2e: live output streaming (first chunk before EOF)"

mkdir -p "$T/streambin" "$T/stream/conf" "$T/stream/data/sessions" "$T/stream/proj" "$T/stream/tmp"
cat > "$T/stream/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://stream.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/streambin/curl" <<EOF
#!/bin/sh
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"FIRST-CHUNK"},"finish_reason":null}]}\n'
_i=0
while [ ! -f "$T/stream/go" ] && [ "\$_i" -lt 100 ]; do sleep 0.05; _i=\$((_i + 1)); done
printf 'data: {"choices":[{"index":0,"delta":{"content":"-SECOND"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
EOF
chmod +x "$T/streambin/curl"
(
	cd "$T/stream/proj" || exit 1
	PATH="$T/streambin:$PATH" PONY_HOME="$T/stream/conf" \
		PONY_DATA_DIR="$T/stream/data" \
		PONY_SESSIONS_DIR="$T/stream/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -p "stream test" \
		> "$T/stream/out" 2>&1
) &
_stream_pid=$!
_i=0
while [ "$_i" -lt 100 ]; do
	grep -q 'FIRST-CHUNK' "$T/stream/out" 2>/dev/null && break
	sleep 0.05
	_i=$((_i + 1))
done
if grep -q 'FIRST-CHUNK' "$T/stream/out" 2>/dev/null && \
	! grep -q 'SECOND' "$T/stream/out" 2>/dev/null; then
	ok "stream: first chunk delivered before curl finished"
else
	ko "stream: first chunk delivered before curl finished"
fi
: > "$T/stream/go"
wait "$_stream_pid"
assert_contains "stream: second chunk arrives" "$T/stream/out" "FIRST-CHUNK-SECOND"

# ---------------------------------------------------------------------------
section "e2e: external SIGINT via PONY_PID interrupts generation"
mkdir -p "$T/int2/conf" "$T/int2/data/sessions" "$T/int2/proj" "$T/int2/tmp" "$T/int2/bin"
cat > "$T/int2/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://int.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/int2/bin/curl" <<EOF
#!/bin/sh
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"FIRST-CHUNK"},"finish_reason":null}]}\n'
: > "$T/int2/started"
sleep 10
printf 'data: {"choices":[{"index":0,"delta":{"content":"SECOND"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
EOF
chmod +x "$T/int2/bin/curl"
(
	cd "$T/int2/proj" || exit 1
	exec env PATH="$T/int2/bin:$PATH" PONY_HOME="$T/int2/conf" \
		PONY_DATA_DIR="$T/int2/data" PONY_SESSIONS_DIR="$T/int2/data/sessions" \
		TMPDIR="$T/int2/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" -p "hi"
) > "$T/int2/out" 2>&1 &
_ipid=$!
_i=0
while [ ! -f "$T/int2/started" ] && [ "$_i" -lt 100 ]; do sleep 0.05; _i=$((_i + 1)); done
kill -INT "$_ipid" 2>/dev/null || :
wait "$_ipid"; _irc=$?
assert_eq "interrupt: external SIGINT exits 130" "130" "$_irc"
assert_contains "interrupt: partial output preserved" "$T/int2/out" "FIRST-CHUNK"
if grep -qF 'SECOND' "$T/int2/out"; then
	ko "interrupt: generation stopped without later chunks"
else
	ok "interrupt: generation stopped without later chunks"
fi
assert_contains "interrupt: interrupted note shown" "$T/int2/out" "interrupted"
if grep -qE '^\[interrupted\]$' "$T/int2/out" && \
	grep -qE '^\[end\] [0-9]+ ms' "$T/int2/out" && \
	grep -qE '^\[total\] [0-9]+ ms' "$T/int2/out"; then
	ok "interrupt: gray marker followed by end/total stats"
else
	ko "interrupt: gray marker followed by end/total stats"
fi
_intersess=$(ls "$T"/int2/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "interrupt: rollback keeps user message" "$_intersess" '"role":"user","content":"hi"'
if grep -qF '"role":"assistant"' "$_intersess" 2>/dev/null; then
	ko "interrupt: rollback drops partial assistant"
else
	ok "interrupt: rollback drops partial assistant"
fi

# ---------------------------------------------------------------------------
section "e2e: PONY_INPUT_FILE message.created stops generation and becomes user input"
mkdir -p "$T/inp/conf" "$T/inp/data/sessions" "$T/inp/proj" "$T/inp/tmp" "$T/inp/bin"
cat > "$T/inp/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://inp.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/inp/bin/curl" <<EOF
#!/bin/sh
n=\$(cat "$T/inp/cnt" 2>/dev/null || echo 0); n=\$((n+1)); printf '%s' "\$n" > "$T/inp/cnt"
if [ "\$n" -eq 1 ]; then
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"OLD-PART"},"finish_reason":null}]}\n'
: > "$T/inp/started"
sleep 10
printf 'data: {"choices":[{"index":0,"delta":{"content":"OLD-SECOND"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
else
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"NEW-ANSWER"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
fi
EOF
chmod +x "$T/inp/bin/curl"
(
	cd "$T/inp/proj" || exit 1
	exec env PATH="$T/inp/bin:$PATH" PONY_HOME="$T/inp/conf" PONY_DATA_DIR="$T/inp/data" \
		PONY_SESSIONS_DIR="$T/inp/data/sessions" PONY_INPUT_POLL_INTERVAL=0.05 \
		TMPDIR="$T/inp/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" -p "hi"
) > "$T/inp/out" 2>&1 &
_ipid=$!
_i=0
while [ ! -f "$T/inp/started" ] && [ "$_i" -lt 100 ]; do sleep 0.05; _i=$((_i + 1)); done
_inpsess=$(ls "$T"/inp/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_inpfile=${_inpsess%.output.jsonl}.input.jsonl
printf '{"event":"message.created","from":"user","data":"NEW-INPUT"}\n' > "${_inpfile:-$T/inp/input.jsonl}"
wait "$_ipid"; _irc=$?
assert_eq "input-file: exits 0 after processing input" "0" "$_irc"
assert_contains "input-file: new input answered" "$T/inp/out" "NEW-ANSWER"
if grep -qF 'OLD-SECOND' "$T/inp/out"; then
	ko "input-file: old generation stopped"
else
	ok "input-file: old generation stopped"
fi
_inpsess=$(ls "$T"/inp/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "input-file: content stored as user message" "$_inpsess" '"role":"user","content":"[from user] NEW-INPUT"'
if grep -qF 'OLD-PART' "$_inpsess" 2>/dev/null; then
	ok "input-file: partial assistant preserved"
else
	ko "input-file: partial assistant preserved"
fi
_inpbase=${_inpsess%.output.jsonl}
if [ -f "$_inpbase.input.jsonl" ] && [ -f "$_inpbase.output.jsonl" ]; then
	ok "session files: input/output jsonl live next to each other"
else
	ko "session files: input/output jsonl live next to each other"
fi
if [ ! -e "$_inpbase.output" ]; then
	ok "session files: legacy .output sidecar is not created"
else
	ko "session files: legacy .output sidecar is not created"
fi

# ---------------------------------------------------------------------------
section "e2e: progressive message.created queue (one event per poll)"
mkdir -p "$T/prog/conf" "$T/prog/data/sessions" "$T/prog/proj" "$T/prog/tmp" "$T/prog/bin"
cat > "$T/prog/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://prog.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/prog/bin/curl" <<EOF
#!/bin/sh
n=\$(cat "$T/prog/cnt" 2>/dev/null || echo 0); n=\$((n+1)); printf '%s' "\$n" > "$T/prog/cnt"
if [ "\$n" -eq 1 ]; then
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"PROG-OLD"},"finish_reason":null}]}\n'
: > "$T/prog/started"
sleep 20
elif [ "\$n" -eq 2 ]; then
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"PROG-PART2"},"finish_reason":null}]}\n'
sleep 20
else
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"PROG-FINAL"},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
fi
EOF
chmod +x "$T/prog/bin/curl"
(
	cd "$T/prog/proj" || exit 1
	exec env PATH="$T/prog/bin:$PATH" PONY_HOME="$T/prog/conf" PONY_DATA_DIR="$T/prog/data" \
		PONY_SESSIONS_DIR="$T/prog/data/sessions" PONY_INPUT_POLL_INTERVAL=0.05 \
		TMPDIR="$T/prog/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" -p "hi"
) > "$T/prog/out" 2>&1 &
_progpid=$!
_i=0
while [ ! -f "$T/prog/started" ] && [ "$_i" -lt 100 ]; do sleep 0.05; _i=$((_i + 1)); done
_progsess=$(ls "$T"/prog/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_proginp=${_progsess%.output.jsonl}.input.jsonl
printf '%s\n%s\n' \
	'{"event":"message.created","from":"a","data":"PROG-M1"}' \
	'{"event":"message.created","from":"b","data":"PROG-M2"}' >> "$_proginp"
wait "$_progpid"; _progrc=$?
assert_eq "progressive messages: exit 0" "0" "$_progrc"
assert_contains "progressive messages: final answer reached" "$T/prog/out" "PROG-FINAL"
assert_contains_fixed "progressive messages: first queued message stored" "$_progsess" '"role":"user","content":"[from a] PROG-M1"'
assert_contains_fixed "progressive messages: second queued message stored" "$_progsess" '"role":"user","content":"[from b] PROG-M2"'
_m1line=$(grep -nF '"role":"user","content":"[from a] PROG-M1"' "$_progsess" | head -1 | cut -d: -f1)
_m2line=$(grep -nF '"role":"user","content":"[from b] PROG-M2"' "$_progsess" | head -1 | cut -d: -f1)
if [ -n "$_m1line" ] && [ -n "$_m2line" ] && [ "$_m1line" -lt "$_m2line" ]; then
	ok "progressive messages: queue order preserved"
else
	ko "progressive messages: queue order preserved"
fi
assert_contains "progressive messages: both passes streamed" "$T/prog/out" "PROG-PART2"

# ---------------------------------------------------------------------------
section "e2e: signal.kill terminates children and pony with SIGKILL"
mkdir -p "$T/kill/conf" "$T/kill/data/sessions" "$T/kill/proj" "$T/kill/tmp" "$T/kill/bin"
cat > "$T/kill/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://kill.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/kill/bin/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$\$" > "$T/kill/childpid"
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"KILL-PART"},"finish_reason":null}]}\n'
: > "$T/kill/started"
sleep 20
printf 'data: {"choices":[{"index":0,"delta":{"content":"KILL-AFTER"},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
EOF
chmod +x "$T/kill/bin/curl"
(
	cd "$T/kill/proj" || exit 1
	exec env PATH="$T/kill/bin:$PATH" PONY_HOME="$T/kill/conf" PONY_DATA_DIR="$T/kill/data" \
		PONY_SESSIONS_DIR="$T/kill/data/sessions" PONY_INPUT_POLL_INTERVAL=0.05 \
		TMPDIR="$T/kill/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" -p "hi"
) > "$T/kill/out" 2>&1 &
_killpid=$!
_i=0
while [ ! -f "$T/kill/started" ] && [ "$_i" -lt 100 ]; do sleep 0.05; _i=$((_i + 1)); done
_killsess=$(ls "$T"/kill/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_killinp=${_killsess%.output.jsonl}.input.jsonl
printf '{"event":"signal.kill"}\n' > "$_killinp"
wait "$_killpid" 2>/dev/null; _killrc=$?
assert_eq "signal.kill: process exits by SIGKILL (137)" "137" "$_killrc"
_killcpid=$(cat "$T/kill/childpid" 2>/dev/null)
if [ -n "$_killcpid" ] && ! kill -0 "$_killcpid" 2>/dev/null; then
	ok "signal.kill: child subprocess terminated"
else
	ko "signal.kill: child subprocess terminated"
fi
_killstate="${_killsess%.output.jsonl}.state"
if grep -q "^PN_SESSION_PID=''$" "$_killstate" 2>/dev/null; then
	ok "signal.kill: session state pid cleared"
else
	ko "signal.kill: session state pid cleared"
fi
if grep -qF 'KILL-AFTER' "$T/kill/out"; then
	ko "signal.kill: later output suppressed"
else
	ok "signal.kill: later output suppressed"
fi

# ---------------------------------------------------------------------------
section "e2e: signal.stop pauses generation/subprocesses, signal.cont resumes"
mkdir -p "$T/st/conf" "$T/st/data/sessions" "$T/st/proj" "$T/st/tmp" "$T/st/bin"
cat > "$T/st/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://st.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/st/bin/curl" <<EOF
#!/bin/sh
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"STOP-PART"},"finish_reason":null}]}\n'
: > "$T/st/started"
i=0
while [ ! -f "$T/st/release" ] && [ "\$i" -lt 200 ]; do sleep 0.05; i=\$((i+1)); done
printf 'data: {"choices":[{"index":0,"delta":{"content":"STOP-CONT"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
EOF
chmod +x "$T/st/bin/curl"
(
	cd "$T/st/proj" || exit 1
	exec env PATH="$T/st/bin:$PATH" PONY_HOME="$T/st/conf" PONY_DATA_DIR="$T/st/data" \
		PONY_SESSIONS_DIR="$T/st/data/sessions" PONY_INPUT_POLL_INTERVAL=0.05 \
		TMPDIR="$T/st/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" -p "hi"
) > "$T/st/out" 2>&1 &
_stpid=$!
_i=0
while [ ! -f "$T/st/started" ] && [ "$_i" -lt 100 ]; do sleep 0.05; _i=$((_i + 1)); done
_stsess=$(ls "$T"/st/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_stinp=${_stsess%.output.jsonl}.input.jsonl
printf '{"event":"signal.stop"}\n' > "$_stinp"
sleep 0.3
: > "$T/st/release"
sleep 0.3
if grep -qF 'STOP-CONT' "$T/st/out"; then
	ko "signal.stop: subprocess paused until signal.cont"
else
	ok "signal.stop: subprocess paused until signal.cont"
fi
if kill -0 "$_stpid" 2>/dev/null; then
	ok "signal.stop: process stays alive while paused"
else
	ko "signal.stop: process stays alive while paused"
fi
printf '{"event":"signal.cont"}\n' > "$_stinp"
wait "$_stpid"; _strc=$?
assert_eq "signal.cont: exits 0 after resumed generation" "0" "$_strc"
assert_contains "signal.cont: resumed generation completed" "$T/st/out" "STOP-CONT"
assert_contains_fixed "signal.stop: event displayed" "$T/st/out" "[event] signal.stop"
assert_contains_fixed "signal.cont: event displayed" "$T/st/out" "[event] signal.cont"
if grep -qF 'message received' "$T/st/out"; then
	ko "signal: old message received note removed"
else
	ok "signal: old message received note removed"
fi

# ---------------------------------------------------------------------------
section "e2e: SIGUSR1 reloads config and resumes generation"
mkdir -p "$T/usr/conf" "$T/usr/data/sessions" "$T/usr/proj" "$T/usr/tmp" "$T/usr/bin"
cat > "$T/usr/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://usr.invalid/v1"
PONY_MODEL="before"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/usr/bin/curl" <<EOF
#!/bin/sh
n=\$(cat "$T/usr/cnt" 2>/dev/null || echo 0); n=\$((n+1)); printf '%s' "\$n" > "$T/usr/cnt"
prev=""
req=""
for a in "\$@"; do
	[ "\$prev" = "--data-binary" ] && req=\${a#@}
	prev=\$a
done
[ -n "\$req" ] && cp "\$req" "$T/usr/req\$n.json" 2>/dev/null
if [ "\$n" -eq 1 ]; then
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"BEFORE-PART"},"finish_reason":null}]}\n'
: > "$T/usr/started"
sleep 10
printf 'data: {"choices":[{"index":0,"delta":{"content":"SHOULD-NOT-APPEAR"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
else
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"AFTER-USR1"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
fi
EOF
chmod +x "$T/usr/bin/curl"
(
	cd "$T/usr/proj" || exit 1
	exec env PATH="$T/usr/bin:$PATH" PONY_HOME="$T/usr/conf" PONY_DATA_DIR="$T/usr/data" \
		PONY_SESSIONS_DIR="$T/usr/data/sessions" PONY_INPUT_POLL_INTERVAL=0.05 \
		TMPDIR="$T/usr/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" -p "hi"
) > "$T/usr/out" 2>&1 &
_usrpid=$!
_i=0
while [ ! -f "$T/usr/started" ] && [ "$_i" -lt 100 ]; do sleep 0.05; _i=$((_i + 1)); done
cat > "$T/usr/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://usr.invalid/v1"
PONY_MODEL="after"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
kill -USR1 "$_usrpid" 2>/dev/null || :
wait "$_usrpid"; _usrrc=$?
assert_eq "SIGUSR1: exits 0 after reload+continue" "0" "$_usrrc"
assert_contains "SIGUSR1: generation continued after reload" "$T/usr/out" "AFTER-USR1"
assert_contains_fixed "SIGUSR1: reloaded model used for retry" "$T/usr/req2.json" '"model":"after"'
assert_contains "SIGUSR1: reload note shown" "$T/usr/out" "configuration reloaded"

# ---------------------------------------------------------------------------
section "e2e: SIGUSR2 immediately polls input events"
mkdir -p "$T/u2/conf" "$T/u2/data/sessions" "$T/u2/proj" "$T/u2/tmp" "$T/u2/bin"
cat > "$T/u2/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://u2.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/u2/bin/curl" <<EOF
#!/bin/sh
n=\$(cat "$T/u2/cnt" 2>/dev/null || echo 0); n=\$((n+1)); printf '%s' "\$n" > "$T/u2/cnt"
if [ "\$n" -eq 1 ]; then
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"U2-PART"},"finish_reason":null}]}\n'
: > "$T/u2/started"
sleep 10
printf 'data: {"choices":[{"index":0,"delta":{"content":"U2-OLD"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
else
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"U2-NEW"},"finish_reason":null}]}\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
fi
EOF
chmod +x "$T/u2/bin/curl"
(
	cd "$T/u2/proj" || exit 1
	exec env PATH="$T/u2/bin:$PATH" PONY_HOME="$T/u2/conf" PONY_DATA_DIR="$T/u2/data" \
		PONY_SESSIONS_DIR="$T/u2/data/sessions" PONY_INPUT_POLL_INTERVAL=60 \
		TMPDIR="$T/u2/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" -p "hi"
) > "$T/u2/out" 2>&1 &
_u2pid=$!
_i=0
while [ ! -f "$T/u2/started" ] && [ "$_i" -lt 100 ]; do sleep 0.05; _i=$((_i + 1)); done
_u2sess=$(ls "$T"/u2/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_u2inp=${_u2sess%.output.jsonl}.input.jsonl
printf '{"event":"message.created","from":"agent","data":"FROM-USR2"}\n' > "$_u2inp"
kill -USR2 "$_u2pid" 2>/dev/null || :
wait "$_u2pid"; _u2rc=$?
assert_eq "SIGUSR2: exits 0 after immediate event poll" "0" "$_u2rc"
assert_contains "SIGUSR2: event processed promptly" "$T/u2/out" "U2-NEW"
assert_contains_fixed "SIGUSR2: message stored from input event" "$_u2sess" '"content":"[from agent] FROM-USR2"'

# ---------------------------------------------------------------------------
section "unit: PONY_OUTPUT_FILE export and PONY_TITLE startup"

mkdir -p "$T/pt/sessions" "$T/pt/tmp" "$T/pt/proj"
cat > "$T/pt/unit.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/pt/tmp"
PN_HOME="$PN_TEST_SRC"; PONY_HOME="$T/pt/home"; PONY_DATA_DIR="$T/pt/home"
PONY_SESSIONS_DIR="$T/pt/sessions"; PN_SESSION_FILE=""
_PN_ENV_VARS="PONY_MODEL PONY_PROVIDER"
PONY_MODEL=m; PONY_PROVIDER=mock; PONY_VARIANT=""
export PN_AWK PN_CACHE PN_HOME PONY_HOME PONY_DATA_DIR PONY_SESSIONS_DIR
. "$PN_TEST_SRC/lib/session.sh"
compact_reset() { :; }; goal_load() { :; }; todos_load() { :; }
session_new
if [ -z "$PONY_TITLE" ]; then
	printf 'NEW_TITLE=yes\n'
else
	printf 'NEW_TITLE=no (title=[%s] name=[%s])\n' "$PONY_TITLE" "$PN_SESSION_NAME"
fi
[ "$PONY_OUTPUT_FILE" = "$PN_SESSION_FILE" ] && printf 'OUT_MATCH=yes\n' || printf 'OUT_MATCH=no\n'
[ "$PONY_INPUT_FILE" = "${PN_SESSION_FILE%.output.jsonl}.input.jsonl" ] && printf 'IN_MATCH=yes\n' || printf 'IN_MATCH=no\n'
case "${PONY_SESSION_FILE+x}" in x) printf 'OLD=SET\n' ;; *) printf 'OLD=UNSET\n' ;; esac
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/pt/proj"'","created":"2026-01-01T00:00:00Z","title":"Resume Title"}' '{"role":"user","content":"hi"}' > "$T/pt/sessions/abc123.output.jsonl"
session_resume abc123
printf 'RESUMED=[%s]\n' "$PONY_TITLE"
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/pt/unit.sh" > "$T/pt/out.txt" 2>&1
assert_contains_fixed "title: new session PONY_TITLE starts empty" "$T/pt/out.txt" "NEW_TITLE=yes"
assert_contains_fixed "export: PONY_OUTPUT_FILE matches session log" "$T/pt/out.txt" "OUT_MATCH=yes"
assert_contains_fixed "export: PONY_INPUT_FILE derived next to output log" "$T/pt/out.txt" "IN_MATCH=yes"
assert_contains_fixed "export: PONY_SESSION_FILE removed" "$T/pt/out.txt" "OLD=UNSET"
assert_contains_fixed "title: resumed session restores PONY_TITLE" "$T/pt/out.txt" "RESUMED=[Resume Title]"

# ---------------------------------------------------------------------------
section "unit: PONY_INPUT_FILE JSONL event protocol"
mkdir -p "$T/ev/tmp" "$T/ev/out"
cat > "$T/ev/unit.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$EV_TMP"
PONY_INPUT_FILE="$EV_TMP/input.jsonl"
tui_note() { printf 'NOTE:%s\n' "$1"; }
ev_reset() {
	PN_EVENT_KILL=0; PN_EVENT_TERM=0; PN_EVENT_INT=0; PN_EVENT_MESSAGE=0
	PN_EVENT_CONT=0; PN_PAUSED=0; PN_INPUT_RECEIVED=0; PN_INPUT_TEXT=""
	PN_INPUT_FROM=""; PN_INTERRUPTED=0
}
for _ev_line in \
	'{"event":"signal.term"}' \
	'{"event":"signal.kill"}' \
	'{"event":"signal.stop"}' \
	'{"event":"signal.cont"}' \
	'{"event":"signal.int"}' \
	'{"event":"message.created","from":"user","data":"HELLO"}' \
	'{"event":"message.created","from":"user","data":"[from pre] PRE"}' \
	'{"event":"message.created","from":"agent","data":{"x":1}}' \
	'{"event":"bogus"}' \
	'{"event":"SIGKILL"}' \
	'MSG HELLO'; do
	ev_reset
	printf '%s\n' "$_ev_line" > "$PONY_INPUT_FILE"
	pn_event_poll
	printf 'EV=[%s]|K=%s|TERM=%s|INT=%s|MSG=%s|CONT=%s|P=%s|R=%s|I=%s|F=%s|T=%s|LEFT=[%s]\n' \
		"$_ev_line" "${PN_EVENT_KILL:-}" "${PN_EVENT_TERM:-}" "${PN_EVENT_INT:-}" \
		"${PN_EVENT_MESSAGE:-}" "${PN_EVENT_CONT:-}" "${PN_PAUSED:-}" \
		"${PN_INPUT_RECEIVED:-}" "${PN_INTERRUPTED:-}" "$PN_INPUT_FROM" "$PN_INPUT_TEXT" \
		"$(cat "$PONY_INPUT_FILE")"
done
# progressive append: consumed lines are never replayed; only new tail is read
ev_reset
printf '{"event":"message.created","from":"a","data":"ONE"}\n' > "$PONY_INPUT_FILE"
pn_event_poll
printf 'PROG1=[%s] OFF=[%s] SIZE=[%s]\n' "$PN_INPUT_TEXT" "$(cat "$PN_CACHE/input.offset")" "$(wc -c < "$PONY_INPUT_FILE" | tr -d ' ')"
printf '{"event":"message.created","from":"b","data":"TWO"}\n' >> "$PONY_INPUT_FILE"
ev_reset
pn_event_poll
printf 'PROG2=[%s:%s] OFF=[%s] SIZE=[%s]\n' "$PN_INPUT_FROM" "$PN_INPUT_TEXT" "$(cat "$PN_CACHE/input.offset")" "$(wc -c < "$PONY_INPUT_FILE" | tr -d ' ')"
ev_reset
pn_event_poll; printf 'PROG_NONE_RC=%s\n' "$?"
. "$PN_TEST_SRC/lib/tui.sh"
tui_note() { printf 'NOTE:%s\n' "$1"; }
tui_submit_line() { printf 'SUBMIT:[%s]\n' "$1"; }
pn_exit_kill() { printf 'EXIT_KILL\n'; }
ev_reset
printf '{"event":"message.created","from":"user","data":"IDLE-MSG"}\n' > "$PONY_INPUT_FILE"
tui_handle_idle_events; printf 'IDLE_MSG_RC=%s\n' "$?"
ev_reset
printf '{"event":"signal.kill"}\n' > "$PONY_INPUT_FILE"
tui_handle_idle_events; printf 'IDLE_KILL_RC=%s\n' "$?"
ev_reset
printf '{"event":"signal.term"}\n' > "$PONY_INPUT_FILE"
tui_handle_idle_events; printf 'IDLE_TERM_RC=%s\n' "$?"
ev_reset
printf '{"event":"signal.stop"}\n' > "$PONY_INPUT_FILE"
tui_handle_idle_events; printf 'IDLE_STOP_RC=%s P=%s\n' "$?" "${PN_PAUSED:-}"
ev_reset
printf '{"event":"signal.cont"}\n' > "$PONY_INPUT_FILE"
tui_handle_idle_events; printf 'IDLE_CONT_RC=%s P=%s\n' "$?" "${PN_PAUSED:-}"
ev_reset
printf '{"event":"signal.int"}\n' > "$PONY_INPUT_FILE"
tui_handle_idle_events; printf 'IDLE_INT_RC=%s\n' "$?"
EOF
(
	cd "$T/ev" || exit 1
	PN_TEST_SRC="$PN_TEST_SRC" EV_TMP="$T/ev/tmp" EV_OUT="$T/ev/out" \
	$PN_SH "$T/ev/unit.sh" > "$T/ev/out.txt" 2>&1
)
assert_eq "events: parser exit 0" "0" "$?"
assert_contains_fixed "events: signal.term sets term" "$T/ev/out.txt" 'EV=[{"event":"signal.term"}]|K=0|TERM=1|INT=0|MSG=0|CONT=0|P=0|R=0|I=1|F=|T=|LEFT=[{"event":"signal.term"}]'
assert_contains_fixed "events: signal.term display" "$T/ev/out.txt" "NOTE:[event] signal.term"
assert_contains_fixed "events: signal.kill sets kill" "$T/ev/out.txt" 'EV=[{"event":"signal.kill"}]|K=1|TERM=0|INT=0|MSG=0|CONT=0|P=0|R=0|I=1|F=|T=|LEFT=[{"event":"signal.kill"}]'
assert_contains_fixed "events: signal.stop pauses" "$T/ev/out.txt" 'EV=[{"event":"signal.stop"}]|K=0|TERM=0|INT=0|MSG=0|CONT=0|P=1|R=0|I=0|F=|T=|LEFT=[{"event":"signal.stop"}]'
assert_contains_fixed "events: signal.cont resumes" "$T/ev/out.txt" 'EV=[{"event":"signal.cont"}]|K=0|TERM=0|INT=0|MSG=0|CONT=1|P=0|R=0|I=0|F=|T=|LEFT=[{"event":"signal.cont"}]'
assert_contains_fixed "events: signal.int interrupts" "$T/ev/out.txt" 'EV=[{"event":"signal.int"}]|K=0|TERM=0|INT=1|MSG=0|CONT=0|P=0|R=0|I=1|F=|T=|LEFT=[{"event":"signal.int"}]'
assert_contains_fixed "events: message.created sets input/from" "$T/ev/out.txt" 'EV=[{"event":"message.created","from":"user","data":"HELLO"}]|K=0|TERM=0|INT=0|MSG=1|CONT=0|P=0|R=1|I=1|F=user|T=[from user] HELLO|LEFT=[{"event":"message.created","from":"user","data":"HELLO"}]'
assert_contains_fixed "events: message.created arbitrary object data" "$T/ev/out.txt" 'F=agent|T=[from agent] {"x":1}|'
assert_contains_fixed "events: message.created display" "$T/ev/out.txt" "NOTE:[event] message.created [from user] HELLO"
assert_contains_fixed "events: existing [from] prefix preserved" "$T/ev/out.txt" 'F=user|T=[from pre] PRE|'
assert_contains_fixed "events: unknown JSON event ignored" "$T/ev/out.txt" 'EV=[{"event":"bogus"}]|K=0|TERM=0|INT=0|MSG=0|CONT=0|P=0|R=0|I=0|F=|T=|LEFT=[{"event":"bogus"}]'
assert_contains_fixed "events: legacy line format ignored" "$T/ev/out.txt" 'EV=[MSG HELLO]|K=0|TERM=0|INT=0|MSG=0|CONT=0|P=0|R=0|I=0|F=|T=|LEFT=[MSG HELLO]'
assert_contains_fixed "events: progressive first append read" "$T/ev/out.txt" "PROG1=[[from a] ONE]"
assert_contains_fixed "events: progressive second append reads only new tail" "$T/ev/out.txt" "PROG2=[b:[from b] TWO]"
assert_contains_fixed "events: input file is append-only (not truncated)" "$T/ev/out.txt" "PROG1=[[from a] ONE] OFF=[52] SIZE=[52]"
assert_contains_fixed "events: second append offset grows" "$T/ev/out.txt" "PROG2=[b:[from b] TWO] OFF=[104] SIZE=[104]"
assert_contains_fixed "events: unchanged file yields no event" "$T/ev/out.txt" "PROG_NONE_RC=1"
assert_contains_fixed "events: idle message.created submits message immediately" "$T/ev/out.txt" "SUBMIT:[[from user] IDLE-MSG]"
assert_contains_fixed "events: idle signal.kill exits via kill helper" "$T/ev/out.txt" "EXIT_KILL"
assert_contains_fixed "events: idle signal.term exits loop gracefully" "$T/ev/out.txt" "IDLE_TERM_RC=9"
assert_contains_fixed "events: idle signal.stop stays in prompt paused" "$T/ev/out.txt" "IDLE_STOP_RC=0 P=1"
assert_contains_fixed "events: idle signal.cont clears pause" "$T/ev/out.txt" "IDLE_CONT_RC=0 P=0"
assert_contains_fixed "events: idle signal.int stays in prompt" "$T/ev/out.txt" "IDLE_INT_RC=0"

# ---------------------------------------------------------------------------
section "unit: session .state persists input cursor across restarts"
mkdir -p "$T/evp/tmp1" "$T/evp/tmp2" "$T/evp/sessions"
cat > "$T/evp/unit.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
tui_note() { printf 'NOTE:%s\n' "$1"; }
ev_reset() {
	PN_EVENT_KILL=0; PN_EVENT_TERM=0; PN_EVENT_INT=0; PN_EVENT_MESSAGE=0
	PN_EVENT_CONT=0; PN_PAUSED=0; PN_INPUT_RECEIVED=0; PN_INPUT_TEXT=""
	PN_INPUT_FROM=""; PN_INTERRUPTED=0
}
PN_SESSION_NAME=sess1
PN_SESSION_FILE="$EV_SESSIONS/sess1.output.jsonl"
PN_STATE_FILE="$EV_SESSIONS/sess1.state"
PONY_INPUT_FILE="$EV_SESSIONS/sess1.input.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"t"}' > "$PN_SESSION_FILE"
if [ "$EV_PHASE" = 1 ]; then
	PN_CACHE="$EV_TMP1"
	printf '%s\n' '{"event":"message.created","from":"a","data":"OLD"}' > "$PONY_INPUT_FILE"
	pn_event_poll
	printf 'A=[%s] OFF=[%s]\n' "$PN_INPUT_TEXT" "$(cat "$PN_CACHE/input.offset")"
else
	PN_CACHE="$EV_TMP2"
	. "$PN_STATE_FILE" || exit 1
	PN_INPUT_LAST_PATH="$PONY_INPUT_FILE"
	pn_input_state_load "$PONY_INPUT_FILE"
	printf 'LOADED_OFF=[%s]\n' "$(cat "$PN_CACHE/input.offset")"
	ev_reset
	pn_event_poll; printf 'B_NONE=%s TEXT=[%s]\n' "$?" "$PN_INPUT_TEXT"
	printf '%s\n' '{"event":"message.created","from":"b","data":"NEW"}' >> "$PONY_INPUT_FILE"
	ev_reset
	pn_event_poll; printf 'B_NEW=[%s:%s] RC=%s\n' "$PN_INPUT_FROM" "$PN_INPUT_TEXT" "$?"
fi
EOF
(
	cd "$T/evp" || exit 1
	PN_TEST_SRC="$PN_TEST_SRC" EV_PHASE=1 EV_SESSIONS="$T/evp/sessions" \
		EV_TMP1="$T/evp/tmp1" EV_TMP2="$T/evp/tmp2" \
		$PN_SH "$T/evp/unit.sh" > "$T/evp/out1.txt" 2>&1
)
assert_contains_fixed "input cursor: first process handles event" "$T/evp/out1.txt" "A=[[from a] OLD] OFF=[52]"
assert_contains_fixed "input cursor: state file written for session" "$T/evp/sessions/sess1.state" "PN_INPUT_OFFSET='52'"
assert_contains_fixed "input cursor: globals exported in state" "$T/evp/sessions/sess1.state" "export PONY_MODE='build'"
if [ ! -e "$T/evp/sessions/sess1.input.jsonl.state" ]; then
	ok "input cursor: legacy .input.jsonl.state not created"
else
	ko "input cursor: legacy .input.jsonl.state not created"
fi
(
	cd "$T/evp" || exit 1
	PN_TEST_SRC="$PN_TEST_SRC" EV_PHASE=2 EV_SESSIONS="$T/evp/sessions" \
		EV_TMP1="$T/evp/tmp1" EV_TMP2="$T/evp/tmp2" \
		$PN_SH "$T/evp/unit.sh" > "$T/evp/out2.txt" 2>&1
)
assert_contains_fixed "input cursor: restart loads saved offset" "$T/evp/out2.txt" "LOADED_OFF=[52]"
assert_contains_fixed "input cursor: restart does not replay processed event" "$T/evp/out2.txt" "B_NONE=1 TEXT=[]"
assert_contains_fixed "input cursor: only newly appended event is read" "$T/evp/out2.txt" "B_NEW=[b:[from b] NEW] RC=0"

# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
section "unit: sse parser (llama.cpp tool_call fragment)"

# llama.cpp puts "type":"function" in the first tool_call delta — a naive
# key lookup for "function" matches the VALUE of "type" first and loses the
# fragment's name + first argument piece.
mkdir -p "$T/mock3"
cat > "$T/mock3/001.sse" <<'SSE'
data: {"choices":[{"finish_reason":null,"index":0,"delta":{"role":"assistant","content":null}}]}
data: {"choices":[{"finish_reason":null,"index":0,"delta":{"tool_calls":[{"index":0,"id":"twX1","type":"function","function":{"name":"ls","arguments":"{"}}]}}]}
data: {"choices":[{"finish_reason":null,"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"path\":"}}]}}]}
data: {"choices":[{"finish_reason":null,"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"lib/awk\"}"}}]}}]}
data: {"choices":[{"finish_reason":"tool_calls","index":0,"delta":{}}]}
data: [DONE]
SSE

LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/sse-openai.awk" \
	-v OUT_CONTENT="$T/unit-tmp/c3.txt" \
	-v OUT_TOOLS="$T/unit-tmp/t3.jsonl" \
	-v OUT_FINISH="$T/unit-tmp/f3.txt" \
	-v LIVE=0 < "$T/mock3/001.sse"
_a3=$(sed -n '1p' "$T/unit-tmp/t3.jsonl" | json_get name)
assert_eq "sse3: name survives type:value" "ls" "$_a3"
sed -n '1p' "$T/unit-tmp/t3.jsonl" | json_get arguments "$T/unit-tmp/a3.json"
assert_eq "sse3: full args" '{"path":"lib/awk"}' "$(cat "$T/unit-tmp/a3.json")"

# ---------------------------------------------------------------------------
section "unit: openai request converts tool_calls"

# stored assistant messages use the shorthand {"id","name","arguments"} —
# the OpenAI wire format needs {"id","type":"function","function":{...}}
printf '%s\n' \
	'{"role":"user","content":"x"}' \
	'{"role":"assistant","content":"","tool_calls":[{"id":"c1","name":"ls","arguments":"{\"path\":\"lib/awk\"}"}]}' \
	'{"role":"tool","tool_call_id":"c1","content":"ok"}' > "$T/unit-tmp/msgs.jsonl"
PN_SYS="" LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/build-request.awk" \
	-v MODEL=m -v FORMAT=openai -v TOOLS_FILE="" \
	"$T/unit-tmp/msgs.jsonl" > "$T/unit-tmp/req.json"
if grep -qF '"tool_calls":[{"id":"c1","type":"function","function":{"name":"ls","arguments":"{\"path\":\"lib/awk\"}"}}]' "$T/unit-tmp/req.json"; then
	ok "openai req: tool_calls canonical form"
else
	ko "openai req: tool_calls canonical form"
fi

# ---------------------------------------------------------------------------
section "e2e: mock read-tool flow"

run_pony -p "read the readme" > "$T/out-a.txt" 2> "$T/err-a.txt"
_rc=$?
assert_eq "e2e: exit 0" "0" "$_rc"
assert_contains "e2e: live text streamed" "$T/out-a.txt" "Let me read it."
assert_contains "e2e: final answer" "$T/out-a.txt" "hello from readme"
assert_contains "e2e: tool call rendered" "$T/out-a.txt" "read"

_sess=$(ls "$T/data/sessions"/*.output.jsonl 2>/dev/null | head -1)
if [ -n "$_sess" ]; then
	assert_contains "e2e: session header model (include chain)" "$_sess" '"model":"from-include"'
	assert_contains "e2e: session user msg" "$_sess" '"role":"user","content":"read the readme"'
	assert_contains "e2e: session assistant+tool_calls" "$_sess" '"tool_calls":\[{"id":"call_1"'
	assert_contains "e2e: session tool result" "$_sess" '"role":"tool","tool_call_id":"call_1"'
	assert_contains "e2e: session meta title" "$_sess" '"title":"read the readme"'
	_nmsg=$(grep -c '"role"' "$_sess")
	assert_eq "e2e: session msg count" "4" "$_nmsg"
else
	ko "e2e: session file exists"
fi

# session list shows a prompt preview for new sessions (meta title)
(
	cd "$T/proj" || exit 1
	PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data" \
		PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --list-sessions
) > "$T/list-new.txt" 2>&1
assert_contains "session list: new session preview" "$T/list-new.txt" "read the readme"

# old session without meta.title: preview derived from first user message,
# file itself is not rewritten
_old="$T/data/sessions/old-preview-session.output.jsonl"
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z"}' \
	'{"role":"user","content":"Привет\nмир — это старый запрос, который должен обрезаться по ширине"}' \
	> "$_old"
(
	cd "$T/proj" || exit 1
	PONY_SESSION_PREVIEW=20 PONY_HOME="$T/confhome" \
		PONY_DATA_DIR="$T/data" PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --list-sessions-all
) > "$T/list-old.txt" 2>&1
assert_contains "session list: old session derived preview" "$T/list-old.txt" "Привет мир — эт"
if grep -q '"title"' "$_old"; then
	ko "session list: old session file untouched"
else
	ok "session list: old session file untouched"
fi

assert_contains "e2e: usage stats" "$T/out-a.txt" "iter 2/9 | calls 1/off | in 21/off | out 12/off"

# ---------------------------------------------------------------------------
section "e2e: cyrillic prompt/answer through the real pipeline"

mkdir -p "$T/mock4"
cat > "$T/mock4/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"\u041f\u0440\u0438\u0432\u0435\u0442, "},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"content":"мир!"},"finish_reason":"stop"}]}
data: [DONE]
SSE
run_pony --mock-dir "$T/mock4" -p "скажи привет" \
	> "$T/out-ru.txt" 2> "$T/err-ru.txt"
assert_eq "e2e utf8: exit 0" "0" "$?"
assert_contains "e2e utf8: streamed cyrillic" "$T/out-ru.txt" "Привет, мир!"
_rusess=$(grep -l 'скажи привет' "$T"/data/sessions/*.output.jsonl | head -1)
assert_contains "e2e utf8: session keeps cyrillic text" "$_rusess" '"content":"скажи привет"'
assert_contains "e2e utf8: session keeps cyrillic answer" "$_rusess" '"content":"Привет, мир!"'

# HTTP streaming parser must decode \uXXXX escapes identically to the mock path
mkdir -p "$T/uni/bin" "$T/uni/conf" "$T/uni/sessions" "$T/uni/proj" "$T/uni/tmp"
cat > "$T/uni/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://uni.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_AGENTS="off"
EOF
cat > "$T/uni/bin/curl" <<'EOF'
#!/bin/sh
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"\u041f\u0440\u0438\u0432\u0435\u0442 \ud83e\udd84"},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
EOF
chmod +x "$T/uni/bin/curl"
(
	cd "$T/uni/proj" || exit 1
	PATH="$T/uni/bin:$PATH" PONY_HOME="$T/uni/conf" PONY_DATA_DIR="$T/uni/sessions" \
		PONY_SESSIONS_DIR="$T/uni/sessions" TMPDIR="$T/uni/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -q -p "hi"
) > "$T/uni/out.txt" 2>&1
assert_eq "utf8 http: exit 0" "0" "$?"
assert_contains_fixed "utf8 http: unicode escapes decoded without mojibake" "$T/uni/out.txt" "Привет 🦄"
if LC_ALL=C grep -q $'\xd0\xa4' "$T/uni/out.txt"; then
	ko "utf8 http: no double encoding"
else
	ok "utf8 http: no double encoding"
fi
_unisess=$(ls "$T"/uni/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "utf8 http: session keeps decoded unicode" "$_unisess" '"content":"Привет 🦄"'

# ---------------------------------------------------------------------------
section "unit: UTF-8 tool consistency"

mkdir -p "$T/u8/tmp" "$T/u8/sessions" "$T/u8/proj/подпапка" "$T/u8/conf/skills/скилл"
cat > "$T/u8/conf/skills/скилл/SKILL.md" <<'SK'
---
name: Навык
description: Описание 🦄
---
Тело навыка
SK
cat > "$T/u8/test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/session.sh"
. "$PN_TEST_SRC/lib/compact.sh"
. "$PN_TEST_SRC/lib/tools.sh"
. "$PN_TEST_SRC/lib/skills.sh"
. "$PN_TEST_SRC/lib/mode.sh"
. "$PN_TEST_SRC/lib/llm.sh"
. "$PN_TEST_SRC/lib/media.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/u8/tmp"; PN_HOME="$PN_TEST_SRC"
PONY_HOME="$T/u8/conf"; PONY_DATA_DIR="$T/u8/conf"; PONY_SESSIONS_DIR="$T/u8/sessions"
PONY_PROVIDER=mock; PN_PROVIDER_KIND=mock; PONY_MODEL=m; PN_MODEL_WIRE=m
PONY_SKILLS=auto; PONY_AGENTS=off; PONY_MEDIA_MAX_BYTES=20971520
export PN_AWK PN_CACHE PN_HOME PONY_HOME PONY_DATA_DIR PONY_SESSIONS_DIR
export PONY_PROVIDER PN_PROVIDER_KIND PONY_MODEL PN_MODEL_WIRE PONY_SKILLS PONY_AGENTS PONY_MEDIA_MAX_BYTES
: > "$PN_CACHE/toolreg"; : > "$PN_CACHE/modeltune.tsv"; : > "$PN_CACHE/modalities.tsv"
: > "$PN_CACHE/attachments.jsonl"; : > "$PN_CACHE/messages.jsonl"
printf '0\n' > "$PN_CACHE/context_tokens"
compact_reset() { :; }; goal_load() { :; }; todos_load() { :; }
cd "$T/u8/proj" || exit 1
run() { _n=$1; _j=$2; printf '%s' "$_j" > "$T/u8/tmp/args.json"; "$_n" "$T/u8/tmp/args.json"; }

run tool_write '{"path":"привет.txt","content":"Привет, мир! 🦄\nвторая строка"}' >/dev/null
python3 -c 'import sys; b=open(sys.argv[1],"rb").read(); sys.exit(0 if b == "Привет, мир! 🦄\nвторая строка".encode() else 1)' "привет.txt" && echo "WRITE=yes" || echo "WRITE=no"
run tool_read '{"path":"привет.txt"}' > "$T/u8/read.out"
grep -qF '1| Привет, мир! 🦄' "$T/u8/read.out" && echo "READ=yes" || echo "READ=no"
run tool_edit '{"path":"привет.txt","old_text":"вторая строка","new_text":"строка изменена 🚀"}' >/dev/null
python3 -c 'import sys; b=open(sys.argv[1],"rb").read(); sys.exit(0 if "строка изменена 🚀".encode() in b else 1)' "привет.txt" && echo "EDIT=yes" || echo "EDIT=no"
run tool_patch '{"patchText":"*** Begin Patch\n*** Add File: подпапка/файл.txt\n+Привет 🦄\n+строка\n*** Update File: подпапка/файл.txt\n@@\n Привет 🦄\n-строка\n+строка два\n*** End Patch"}' >/dev/null
python3 -c 'import sys; b=open(sys.argv[1],"rb").read(); sys.exit(0 if b == "Привет 🦄\nстрока два\n".encode() else 1)' "подпапка/файл.txt" && echo "PATCH=yes" || echo "PATCH=no"
run tool_grep '{"pattern":"строка","path":"."}' > "$T/u8/grep.out"
grep -qF 'строка изменена 🚀' "$T/u8/grep.out" && echo "GREP=yes" || echo "GREP=no"
printf 'x' > "🦄.txt"
run tool_glob '{"pattern":"?.txt"}' > "$T/u8/glob1.out"
grep -qF '🦄.txt' "$T/u8/glob1.out" && echo "GLOB_QMARK=yes" || echo "GLOB_QMARK=no"
run tool_glob '{"pattern":"[а-я]*.txt"}' > "$T/u8/glob2.out"
grep -qF 'привет.txt' "$T/u8/glob2.out" && echo "GLOB_CLASS=yes" || echo "GLOB_CLASS=no"
run tool_ls '{"path":"."}' > "$T/u8/ls.out"
grep -qF 'привет.txt' "$T/u8/ls.out" && echo "LS=yes" || echo "LS=no"
printf '%s' '<html><body>Привет &#1055;&#x440;ивет 🦄</body></html>' | \
	LC_ALL=C awk -f "$PN_AWK/html2text.awk" > "$T/u8/html.out"
grep -qF 'Привет Привет 🦄' "$T/u8/html.out" && echo "HTML2TEXT=yes" || echo "HTML2TEXT=no"
printf '%s' '<a rel="nofollow" class="result__a" href="https://x.test/?uddg=https%3A%2F%2Fx.test%2F%D0%BF%D1%80%D0%B8%D0%B2%D0%B5%D1%82">Привет</a><a class="result__snippet">сниппет 🦄</a>' | \
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/websearch-parse.awk" -v MAX=5 > "$T/u8/ws.out"
grep -qF 'https://x.test/привет' "$T/u8/ws.out" && echo "WEBSEARCH=yes" || echo "WEBSEARCH=no"
export PONY_EXEC_MAX=7
run tool_exec '{"command":"printf привет"}' > "$T/u8/exec.out"
unset PONY_EXEC_MAX
printf 'EXEC_BYTES=%s EXEC_OK=%s\n' "$(wc -c < "$T/u8/exec.out" | tr -d ' ')" "$(grep -qF 'при' "$T/u8/exec.out" && printf yes || printf no)"
run tool_todowrite '{"todos":[{"content":"сделать 🦄 задачу","status":"pending"}]}' >/dev/null
grep -qF 'сделать 🦄 задачу' "$PN_CACHE/todos.json" && echo "TODO=yes" || echo "TODO=no"
PN_SESSION_NAME=abc123; PN_SESSION_FILE="$T/u8/sessions/abc123.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/u8/proj"'","created":"2026-01-01T00:00:00Z","title":"Заголовок 🦄"}' '{"role":"user","content":"Привет мир"}' > "$PN_SESSION_FILE"
run tool_pony '{"action":"title","value":"Заголовок 🦄!"}' >/dev/null
grep -qF 'Заголовок 🦄!' "$PN_SESSION_FILE" && echo "TITLE=yes" || echo "TITLE=no"
printf '%s' '{"query":"ПРИВЕТ"}' > "$PN_CACHE/sa.json"
tool_session_search "$PN_CACHE/sa.json" > "$T/u8/search.out"
grep -qF 'Привет мир' "$T/u8/search.out" && echo "SEARCH=yes" || echo "SEARCH=no"
session_export "$T/u8/export.json"
session_import "$T/u8/export.json" "$T/u8/proj" >/dev/null
grep -qF 'Привет мир' "$T/u8/sessions/$PN_IMPORTED_NAME.output.jsonl" && echo "EXPORT_IMPORT=yes" || echo "EXPORT_IMPORT=no"
printf 'привет' > "заметка.txt"
media_attach_add auto "заметка.txt" "$T/u8/media.jsonl"
grep -qF 'заметка.txt' "$T/u8/media.jsonl" && echo "MEDIA=yes" || echo "MEDIA=no"
skills_scan
run tool_skill '{"id":"скилл"}' > "$T/u8/skill.out"
grep -qF 'Тело навыка' "$T/u8/skill.out" && echo "SKILL=yes" || echo "SKILL=no"
skills_prompt > "$T/u8/skillprompt.out"
grep -qF 'Описание 🦄' "$T/u8/skillprompt.out" && echo "SKILL_PROMPT=yes" || echo "SKILL_PROMPT=no"
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/u8/test.sh" > "$T/u8/out.txt" 2>&1
for _u8chk in WRITE READ EDIT PATCH GREP GLOB_QMARK GLOB_CLASS LS HTML2TEXT WEBSEARCH TODO TITLE SEARCH EXPORT_IMPORT MEDIA SKILL SKILL_PROMPT; do
	if grep -qF "${_u8chk}=yes" "$T/u8/out.txt"; then
		ok "utf8 tools: $_u8chk"
	else
		ko "utf8 tools: $_u8chk"
	fi
done
assert_contains_fixed "utf8 tools: exec cap keeps whole characters" "$T/u8/out.txt" "EXEC_BYTES=6 EXEC_OK=yes"

# ---------------------------------------------------------------------------
section "e2e: model retry after truncated stream + error status"

mkdir -p "$T/mocktrunc"
cat > "$T/mocktrunc/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"PARTIAL-ANSWER"},"finish_reason":null}]}
SSE
cat > "$T/mocktrunc/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"RETRY-OK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
run_pony --mock-dir "$T/mocktrunc" -p "trunc test" \
	> "$T/out-trunc.txt" 2> "$T/err-trunc.txt"
_trunc_rc=$?
assert_eq "retry: truncated stream then success exits 0" "0" "$_trunc_rc"
assert_contains "retry: second attempt answer delivered" "$T/out-trunc.txt" "RETRY-OK"
assert_contains "retry: error reason reported" "$T/err-trunc.txt" "without finish_reason"
assert_contains "retry: backoff note shown" "$T/out-trunc.txt" "model error: retrying in 1s"
_tsess=$(grep -l 'trunc test' "$T"/data/sessions/*.output.jsonl | head -1)
_tsstate="${_tsess%.output.jsonl}.state"
if grep -q 'PARTIAL-ANSWER' "$_tsess" 2>/dev/null; then
	ko "retry: failed partial answer rolled back"
else
	ok "retry: failed partial answer rolled back"
fi
assert_contains_fixed "retry: error cleared in this state after success" "$_tsstate" "PN_STATE_STATUS='idle'"
assert_contains_fixed "retry: error flag cleared after success" "$_tsstate" "PN_STATE_ERROR='0'"

# error status is visible while retrying and SIGINT interrupts the retry loop
mkdir -p "$T/retrierr/conf" "$T/retrierr/data/sessions" "$T/retrierr/proj" "$T/retrierr/tmp" "$T/retrierr/mock"
cat > "$T/retrierr/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/retrierr/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"FAIL-1"},"finish_reason":null}]}
SSE
cp "$T/retrierr/mock/001.sse" "$T/retrierr/mock/002.sse"
(
	cd "$T/retrierr/proj" || exit 1
	exec env PONY_HOME="$T/retrierr/conf" PONY_DATA_DIR="$T/retrierr/data" \
		PONY_SESSIONS_DIR="$T/retrierr/data/sessions" TMPDIR="$T/retrierr/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/retrierr/mock" -p "retry error"
) > "$T/retrierr/out.txt" 2>&1 &
_rpid=$!
_i=0; _saw_error=0
while [ "$_i" -lt 100 ]; do
	_rsess=$(ls "$T"/retrierr/data/sessions/*.output.jsonl 2>/dev/null | head -1)
	_rstate="${_rsess:-/nonexistent}"
	_rstate="${_rstate%.output.jsonl}.state"
	if [ -f "$_rstate" ] && grep -q "^PN_STATE_STATUS='error'$" "$_rstate" 2>/dev/null && \
		grep -q "^PN_STATE_ERROR='1'$" "$_rstate" 2>/dev/null; then
		_saw_error=1
		break
	fi
	sleep 0.05
	_i=$((_i + 1))
done
kill -INT "$_rpid" 2>/dev/null || :
wait "$_rpid"; _rrc=$?
if [ "$_saw_error" = 1 ]; then
	ok "retry: error status/flag persisted during backoff"
else
	ko "retry: error status/flag persisted during backoff"
fi
assert_eq "retry: SIGINT interrupts backoff with 130" "130" "$_rrc"
if [ -f "$_rstate" ] && grep -q "^PN_STATE_STATUS='idle'$" "$_rstate" 2>/dev/null; then
	ok "retry: interrupt leaves idle status"
else
	ko "retry: interrupt leaves idle status"
fi

# ---------------------------------------------------------------------------
section "e2e: extension hooks (model, stream, session, background, shutdown)"

mkdir -p "$T/hooks/conf/extensions" "$T/hooks/data/sessions" "$T/hooks/proj" "$T/hooks/tmp" "$T/hooks/mock"
cat > "$T/hooks/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/hooks/conf/extensions/hooks.sh" <<'EOF'
_log() { printf '%s\n' "$*" >> "${PONY_DATA_DIR:-${PONY_HOME:-$HOME/.pony}}/hooks.log"; }
hook_init() { _log "init"; }
hook_session() { _log "session $1 $2"; }
hook_model_request() { _log "request $1 $2 $3"; }
hook_model_response() { _log "response $1 $2 $3"; }
hook_model_error() { _log "model_error $1 $2 $3"; }
hook_stream_phase() { _log "phase $1"; }
hook_stream_end() { _log "stream_end $1"; }
hook_background() { _log "background $1 $2"; }
hook_shutdown() { _log "shutdown"; }
hook_tool_pre() { _log "tool_pre $1"; }
hook_tool_post() { _log "tool_post $1 $2"; }
EOF
cat > "$T/hooks/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"HOOK-THINK"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"content":"HOOK-OK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/hooks/proj" || exit 1
	PONY_HOME="$T/hooks/conf" PONY_DATA_DIR="$T/hooks/data" \
		PONY_SESSIONS_DIR="$T/hooks/data/sessions" TMPDIR="$T/hooks/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/hooks/mock" -p "hook test" > "$T/hooks/out.txt" 2>&1
)
assert_eq "hooks: e2e exits 0" "0" "$?"
_hooklog="$T/hooks/data/hooks.log"
assert_contains_fixed "hooks: hook_init fired" "$_hooklog" "init"
_sysh=$(ls "$T"/hooks/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_syshid=${_sysh##*/}; _syshid=${_syshid%.output.jsonl}
assert_contains_fixed "hooks: hook_session new fired" "$_hooklog" "session new $_syshid"
assert_contains_fixed "hooks: hook_model_request fired" "$_hooklog" "request m mock 1"
assert_contains_fixed "hooks: hook_stream_phase reasoning fired" "$_hooklog" "phase reasoning"
assert_contains_fixed "hooks: hook_stream_phase content fired" "$_hooklog" "phase content"
assert_contains_fixed "hooks: hook_stream_end fired" "$_hooklog" "stream_end 0"
assert_contains_fixed "hooks: hook_model_response fired" "$_hooklog" "response 0 m mock"
assert_contains_fixed "hooks: hook_shutdown fired" "$_hooklog" "shutdown"
(
	cd "$T/hooks/proj" || exit 1
	PONY_HOME="$T/hooks/conf" PONY_DATA_DIR="$T/hooks/data" \
		PONY_SESSIONS_DIR="$T/hooks/data/sessions" TMPDIR="$T/hooks/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --export "$_syshid" > /dev/null 2>&1
)
assert_contains_fixed "hooks: hook_session resume fired" "$_hooklog" "session resume $_syshid"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"old"}' > "$T/hooks/data/sessions/oldsess.output.jsonl"
(
	cd "$T/hooks/proj" || exit 1
	PONY_HOME="$T/hooks/conf" PONY_DATA_DIR="$T/hooks/data" \
		PONY_SESSIONS_DIR="$T/hooks/data/sessions" TMPDIR="$T/hooks/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --rm oldsess > /dev/null 2>&1
)
assert_contains_fixed "hooks: hook_session delete fired" "$_hooklog" "session delete oldsess"

# hook_model_error is called before retry/backoff with structured code
mkdir -p "$T/retrierr/conf/extensions"
cat > "$T/retrierr/conf/extensions/errhook.sh" <<'EOF'
hook_model_error() {
	printf 'model_error %s %s %s\n' "$1" "$2" "$3" >> "${PONY_DATA_DIR:-${PONY_HOME:-$HOME/.pony}}/hooks.log"
}
EOF
(
	cd "$T/retrierr/proj" || exit 1
	exec env PONY_HOME="$T/retrierr/conf" PONY_DATA_DIR="$T/retrierr/data" \
		PONY_SESSIONS_DIR="$T/retrierr/data/sessions" TMPDIR="$T/retrierr/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/retrierr/mock" -p "retry error hook"
) > "$T/retrierr/out2.txt" 2>&1 &
_rpid2=$!
_i=0; _saw_hook=0
while [ "$_i" -lt 100 ]; do
	if grep -qF "model_error request missing_finish" "$T/retrierr/data/hooks.log" 2>/dev/null; then
		_saw_hook=1
		break
	fi
	sleep 0.05
	_i=$((_i + 1))
done
kill -INT "$_rpid2" 2>/dev/null || :
wait "$_rpid2" 2>/dev/null || :
if [ "$_saw_hook" = 1 ]; then
	ok "hooks: hook_model_error receives structured code"
else
	ko "hooks: hook_model_error receives structured code"
fi

# ---------------------------------------------------------------------------
section "e2e: custom tool + edit + hook"

run_pony -p "check clock and edit readme" --mock-dir "$T/mock2" \
	> "$T/out-b.txt" 2> "$T/err-b.txt"
_rc=$?
assert_eq "e2e2: exit 0" "0" "$_rc"
assert_contains "e2e2: tool now rendered" "$T/out-b.txt" "now"
assert_contains "e2e2: tool edit rendered" "$T/out-b.txt" "edit"
assert_contains "e2e2: edit applied" "$T/proj/README.md" "hello from pony"
assert_contains "e2e2: hook log" "$T/data/tool-calls.log" "now"
assert_contains "e2e2: hook log edit" "$T/data/tool-calls.log" "edit"

# ---------------------------------------------------------------------------
section "e2e: resume"

run_pony -p "another question" > "$T/out-c.txt" 2>/dev/null
_sid=$(grep -l 'check clock and edit readme' "$T"/data/sessions/*.output.jsonl | head -1)
_sid=$(basename "$_sid" .output.jsonl)
(
	cd "$T/proj" || exit 1
	PONY_HOME="$T/confhome" \
	PONY_DATA_DIR="$T/data" \
	PONY_SESSIONS_DIR="$T/data/sessions" \
	$PN_SH "$PN_TEST_SRC/bin/pony" -s "$_sid" -p "continued" \
		--mock-dir "$T/mock2" > "$T/out-d.txt" 2>&1
)
assert_eq "resume: exit 0" "0" "$?"
assert_contains "resume: old msgs kept" "$T/data/sessions/$_sid.output.jsonl" "check clock and edit readme"
assert_contains "resume: new msg appended" "$T/data/sessions/$_sid.output.jsonl" '"role":"user","content":"continued"'

# session id validation: path traversal, missing, prefix not accepted
run_pony -s "../etc" -p "bad" > "$T/out-sbad.txt" 2> "$T/err-sbad.txt"
if [ "$?" -ne 0 ]; then ok "resume invalid: non-zero exit"; else ko "resume invalid: non-zero exit"; fi
assert_contains "resume invalid: reason" "$T/err-sbad.txt" "invalid session id"

run_pony -s nosuchsess -p "bad" > "$T/out-smiss.txt" 2> "$T/err-smiss.txt"
if [ "$?" -ne 0 ]; then ok "resume missing: non-zero exit"; else ko "resume missing: non-zero exit"; fi
assert_contains "resume missing: reason" "$T/err-smiss.txt" "session not found"

printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z"}' \
	> "$T/data/sessions/dup-aaa.output.jsonl"
cp "$T/data/sessions/dup-aaa.output.jsonl" "$T/data/sessions/dup-bbb.output.jsonl"
run_pony -s dup -p "bad" > "$T/out-samb.txt" 2> "$T/err-samb.txt"
if [ "$?" -ne 0 ]; then ok "resume prefix: rejected (exact id only)"; else ko "resume prefix: rejected (exact id only)"; fi
assert_contains "resume prefix: not found" "$T/err-samb.txt" "session not found: dup"


# ---------------------------------------------------------------------------
section "e2e: busybox/portability shell check"

if command -v busybox >/dev/null 2>&1 && [ "$PN_SH" != "busybox sh" ]; then
	(
		cd "$T/proj" || exit 1
		PONY_HOME="$T/confhome" \
		PONY_DATA_DIR="$T/data/bb" \
		PONY_SESSIONS_DIR="$T/data/bb/sessions" \
		busybox sh "$PN_TEST_SRC/bin/pony" -p "bb test" \
			--mock-dir "$T/mock" > "$T/out-bb.txt" 2>&1
	)
	assert_eq "busybox: exit 0" "0" "$?"
	assert_contains "busybox: streamed" "$T/out-bb.txt" "Let me read it."
fi

# ---------------------------------------------------------------------------
section "unit+config: provider/model registry, wire id, AGENTS.md"

(
	cd "$T/proj" || exit 1
	PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data" \
		PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --list-models
) > "$T/lm.txt" 2>&1
assert_contains "list-models: alias listed" "$T/lm.txt" "m_alias"
assert_contains "list-models: wire id + ctx" "$T/lm.txt" "wire-model-xyz"
assert_contains "list-models: provider" "$T/lm.txt" "| p_openai |"

(
	cd "$T/proj" || exit 1
	PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data" \
		PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --list-providers
) > "$T/lp.txt" 2>&1
assert_contains "list-providers: profile listed" "$T/lp.txt" "p_openai"
assert_contains "list-providers: base url" "$T/lp.txt" "example.invalid"
(
	cd "$T/proj" || exit 1
	PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data" \
		PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -lm
) > "$T/lm-alias.txt" 2>&1
assert_contains "-lm: lists models" "$T/lm-alias.txt" "m_alias"
(
	cd "$T/proj" || exit 1
	PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data" \
		PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -lp
) > "$T/lp-alias.txt" 2>&1
assert_contains "-lp: lists providers" "$T/lp-alias.txt" "p_openai"

printf 'AGENTS-MARKER-42: be brief\n' > "$T/proj/AGENTS.md"
mkdir -p "$T/ktmp"
(
	cd "$T/proj" || exit 1
	TMPDIR="$T/ktmp" PONY_KEEP_TMP=1 \
		PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data" \
		PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --provider mock -m m_alias \
		--mock-dir "$T/mock" \
		-p "read the readme" > "$T/out-reg.txt" 2>&1
)
_req=$(ls -t "$T"/confhome/cache/*/req.json 2>/dev/null | head -1)
if grep -qF '"model":"wire-model-xyz"' "$_req" 2>/dev/null; then
	ok "model alias -> wire id in request"
else
	ko "model alias -> wire id in request"
fi
if grep -qF 'AGENTS-MARKER-42' "$_req" 2>/dev/null; then
	ok "AGENTS.md injected into system prompt"
else
	ko "AGENTS.md injected into system prompt"
fi
_rsess=$(ls -t "$T/data/sessions"/*.output.jsonl 2>/dev/null | head -1)
assert_contains "session keeps model alias" "$_rsess" '"model":"m_alias"'
rm -f "$T/proj/AGENTS.md"

# AGENTS.md / AGENT.md hierarchy and priority
mkdir -p "$T/ag/conf" "$T/ag/proj/sub/deep" "$T/ag/tmp"
printf 'GLOBAL-MARK\n' > "$T/ag/conf/AGENTS.md"
printf 'ROOT-MARK\n' > "$T/ag/proj/AGENTS.md"
printf 'SUB-MARK\n' > "$T/ag/proj/sub/AGENTS.md"
printf 'DEEP-AGENT-MARK\n' > "$T/ag/proj/sub/deep/AGENT.md"
printf 'DEEP-AGENTS-MARK\n' > "$T/ag/proj/sub/deep/AGENTS.md"
cat > "$T/ag/test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/llm.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/ag/tmp"; PN_HOME="$PN_TEST_SRC"
PONY_HOME="$T/ag/conf"; PONY_AGENTS=auto; PONY_AGENTS_MAX=32768
export PN_AWK PN_CACHE PN_HOME PONY_HOME PONY_AGENTS PONY_AGENTS_MAX
cd "$T/ag/proj" || exit 1
llm_system_prompt > "$T/ag/base.out"
printf 'base_global=%s base_root=%s base_sub=%s\n' "$(grep -c GLOBAL-MARK "$T/ag/base.out")" "$(grep -c ROOT-MARK "$T/ag/base.out")" "$(grep -c SUB-MARK "$T/ag/base.out")"
awk 'index($0,"GLOBAL-MARK"){g=NR} index($0,"ROOT-MARK"){r=NR} END { print (g>0 && r>g) ? "order=ok" : "order=bad" }' "$T/ag/base.out"
cd "$T/ag/proj/sub/deep" || exit 1
llm_system_prompt > "$T/ag/deep.out"
grep -q 'DEEP-AGENTS-MARK' "$T/ag/deep.out" && echo "deep_nested=yes" || echo "deep_nested=no"
if grep -q 'DEEP-AGENT-MARK' "$T/ag/deep.out"; then echo "agents_preferred=no"; else echo "agents_preferred=yes"; fi
cd "$T/ag/proj" || exit 1
agents_register_path "sub/deep/file.txt"
llm_system_prompt > "$T/ag/dyn.out"
grep -q 'DEEP-AGENTS-MARK' "$T/ag/dyn.out" && echo "dynamic_nested=yes" || echo "dynamic_nested=no"
PONY_AGENTS=off llm_system_prompt > "$T/ag/off.out"
if grep -q 'MARK' "$T/ag/off.out"; then echo "off=no"; else echo "off=yes"; fi
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/ag/test.sh" > "$T/ag/out.txt" 2>&1
assert_contains_fixed "AGENTS.md: global/root loaded, sub not preloaded" "$T/ag/out.txt" "base_global=1 base_root=1 base_sub=0"
assert_contains_fixed "AGENTS.md: global before root priority" "$T/ag/out.txt" "order=ok"
assert_contains_fixed "AGENTS.md: nested AGENT.md alias loaded" "$T/ag/out.txt" "deep_nested=yes"
assert_contains_fixed "AGENTS.md: AGENTS.md preferred over AGENT.md" "$T/ag/out.txt" "agents_preferred=yes"
assert_contains_fixed "AGENTS.md: tool path registers nearest nested instructions" "$T/ag/out.txt" "dynamic_nested=yes"
assert_contains_fixed "AGENTS.md: PONY_AGENTS=off disables injection" "$T/ag/out.txt" "off=yes"

# hook_system_prompt appends extension output before AGENTS.md
mkdir -p "$T/syshook/conf" "$T/syshook/proj" "$T/syshook/tmp"
printf 'AGENTS-AFTER-HOOK\n' > "$T/syshook/proj/AGENTS.md"
cat > "$T/syshook/test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/llm.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/syshook/tmp"; PN_HOME="$PN_TEST_SRC"
PONY_HOME="$T/syshook/conf"; PONY_SYSTEM_PROMPT=none; PONY_AGENTS=auto; PONY_AGENTS_MAX=32768
export PN_AWK PN_CACHE PN_HOME PONY_HOME PONY_SYSTEM_PROMPT PONY_AGENTS PONY_AGENTS_MAX
hook_system_prompt() { printf '\n\nHOOK-SYSTEM-SECTION\n'; }
cd "$T/syshook/proj" || exit 1
llm_system_prompt > "$T/syshook/auto.out"
awk 'index($0,"HOOK-SYSTEM-SECTION"){h=NR} index($0,"AGENTS-AFTER-HOOK"){a=NR} END { print (h>0 && a>h) ? "order=ok" : "order=bad" }' "$T/syshook/auto.out"
PONY_AGENTS=off llm_system_prompt > "$T/syshook/off.out"
if grep -qF 'HOOK-SYSTEM-SECTION' "$T/syshook/off.out"; then echo "off_hook=yes"; else echo "off_hook=no"; fi
if [ "$(grep -cF 'AGENTS-AFTER-HOOK' "$T/syshook/off.out")" = 0 ]; then echo "off_agents=yes"; else echo "off_agents=no"; fi
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/syshook/test.sh" > "$T/syshook/out.txt" 2>&1
assert_contains_fixed "hook_system_prompt: appended before AGENTS.md" "$T/syshook/out.txt" "order=ok"
assert_contains_fixed "hook_system_prompt: still runs with PONY_AGENTS=off" "$T/syshook/out.txt" "off_hook=yes"
assert_contains_fixed "hook_system_prompt: AGENTS.md still disabled with PONY_AGENTS=off" "$T/syshook/out.txt" "off_agents=yes"

# nested AGENTS.md discovered by a real tool call (background tool subshell)
mkdir -p "$T/agdyn/conf" "$T/agdyn/proj/sub" "$T/agdyn/mock" "$T/agdyn/tmp" "$T/agdyn/data/sessions"
cat > "$T/agdyn/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
printf 'ROOT-AGENTS-MARK\n' > "$T/agdyn/proj/AGENTS.md"
printf 'SUB-AGENTS-MARK\n' > "$T/agdyn/proj/sub/AGENTS.md"
printf 'hello\n' > "$T/agdyn/proj/sub/file.txt"
cat > "$T/agdyn/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"","tool_calls":[{"index":0,"id":"a1","function":{"name":"read","arguments":"{\"path\":\"sub/file.txt\"}"}}]},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/agdyn/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"DONE"},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/agdyn/proj" || exit 1
	PONY_KEEP_TMP=1 TMPDIR="$T/agdyn/tmp" PONY_HOME="$T/agdyn/conf" PONY_DATA_DIR="$T/agdyn/data" \
		PONY_SESSIONS_DIR="$T/agdyn/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/agdyn/mock" -p "read it" > "$T/agdyn/out.txt" 2>&1
)
_agreq=$(ls -t "$T"/agdyn/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains "AGENTS.md: nested instructions injected after tool path access" "$_agreq" 'SUB-AGENTS-MARK'

# registry override via -c: last registration wins (no duplicate rows)
cat > "$T/override.conf" <<'EOF'
provider_register p_openai openai "http://override.invalid/v1" "K2" 900
model_register m_alias p_openai "wire-override" 999 11
EOF
(
	cd "$T/proj" || exit 1
	PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data" \
		PONY_SESSIONS_DIR="$T/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -c "$T/override.conf" --list-models
) > "$T/lm-ov.txt" 2>&1
assert_contains "registry override: new wire id" "$T/lm-ov.txt" "wire-override"
if grep -q 'wire-model-xyz' "$T/lm-ov.txt"; then
	ko "registry override: old row replaced"
else
	ok "registry override: old row replaced"
fi
_lm_count=$(grep -c 'm_alias' "$T/lm-ov.txt")
assert_eq "registry override: single row" "1" "$_lm_count"

# environment override wins over config file
rm -rf "$T/ktmp2" "$T/data-env"
mkdir -p "$T/ktmp2"
(
	cd "$T/proj" || exit 1
	TMPDIR="$T/ktmp2" PONY_KEEP_TMP=1 \
		PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data-env" \
		PONY_SESSIONS_DIR="$T/data-env/sessions" \
		PONY_MODEL="env-model" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/mock" \
		-p "env override test" > "$T/out-env.txt" 2>&1
)
_esess=$(ls -t "$T/data-env/sessions"/*.output.jsonl 2>/dev/null | head -1)
assert_contains "env override: model wins over config" "$_esess" '"model":"env-model"'
_reqenv=$(ls -t "$T"/confhome/cache/*/req.json 2>/dev/null | head -1)
if grep -qF '"model":"env-model"' "$_reqenv" 2>/dev/null; then
	ok "env override: wire model uses env value"
else
	ko "env override: wire model uses env value"
fi
rm -rf "$T/ktmp" "$T/ktmp2"

# extension overrides builtin tool schema: exactly one 'read' schema, new desc
mkdir -p "$T/confhome_ov/extensions"
cat > "$T/confhome_ov/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="ov-model"
PONY_COLOR="never"
EOF
cat > "$T/confhome_ov/extensions/read_override.sh" <<'EOF'
tool_register read 'OVERRIDE read "quoted" desc' '
  { "type": "object",
    "properties": { "path": { "type": "string" } },
    "required": ["path"] }
'
EOF
mkdir -p "$T/ktmp3"
(
	cd "$T/proj" || exit 1
	TMPDIR="$T/ktmp3" PONY_KEEP_TMP=1 \
		PONY_HOME="$T/confhome_ov" PONY_DATA_DIR="$T/data-ov" \
		PONY_SESSIONS_DIR="$T/data-ov/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/mock4" \
		-p "hmm" > "$T/out-ov.txt" 2>&1
)
_reqov=$(ls -t "$T"/confhome_ov/cache/*/req.json 2>/dev/null | head -1)
_read_n=$(grep -o '"name":"read"' "$_reqov" 2>/dev/null | wc -l | tr -d ' ')
assert_eq "tool override: single read schema" "1" "$_read_n"
if grep -qF '"description":"OVERRIDE read \"quoted\" desc"' "$_reqov" 2>/dev/null; then
	ok "tool override: escaped description in schema"
else
	ko "tool override: escaped description in schema"
fi
if grep -qF '"required":["path"]' "$_reqov" 2>/dev/null; then
	ok "tool override: multiline params compacted"
else
	ko "tool override: multiline params compacted"
fi
rm -rf "$T/ktmp3"

# ---------------------------------------------------------------------------
section "unit: grep respects PONY_IGNORE"

mkdir -p "$T/proj/node_modules" "$T/proj/src"
printf 'NEEDLE\n' > "$T/proj/node_modules/skip.txt"
printf 'NEEDLE\n' > "$T/proj/src/hit.txt"
printf '%s' '{"pattern":"NEEDLE","path":"."}' > "$T/unit-tmp/grep.args"
cat > "$T/grep-test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/tools.sh"
PN_AWK="$_awk"
export PN_AWK
cd "$T/proj" || exit 1
tool_grep "$T/unit-tmp/grep.args"
EOF
PONY_IGNORE='node_modules/**' PN_CACHE="$T/unit-tmp" \
	$PN_SH "$T/grep-test.sh" > "$T/unit-tmp/grep.out" 2>&1
assert_contains "grep ignore: kept src/hit.txt" "$T/unit-tmp/grep.out" "src/hit.txt"
if grep -q 'node_modules' "$T/unit-tmp/grep.out"; then
	ko "grep ignore: node_modules excluded"
else
	ok "grep ignore: node_modules excluded"
fi

# ---------------------------------------------------------------------------
section "unit: tool_exec output cap/rc, UTF-8-safe truncation"

mkdir -p "$T/unit-tmp"
printf '%s' '{"command":"printf abcdefghij"}' > "$T/unit-tmp/exec-args1.json"
printf '%s' '{"command":"printf oops; exit 7"}' > "$T/unit-tmp/exec-args2.json"
printf '%s' '{"command":"printf '"'"'Привет\nX'"'"'"}' > "$T/unit-tmp/exec-args4.json"
printf '%s' '{"command":"printf '"'"'Привет'"'"'"}' > "$T/unit-tmp/exec-args3.json"
cat > "$T/unit-tmp/tool-test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/tools.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
export PN_AWK
out=\$(PONY_EXEC_MAX=5 tool_exec "$T/unit-tmp/exec-args1.json")
printf 'CAP=[%s]\n' "\$out"
out=\$(PONY_EXEC_MAX=5 tool_exec "$T/unit-tmp/exec-args3.json")
printf 'CAP2=[%s]\n' "\$out"
out=\$(PONY_EXEC_MAX=5 tool_exec "$T/unit-tmp/exec-args4.json")
printf 'CAP3=[%s]\n' "\$out"
PONY_EXEC_MAX=100 tool_exec "$T/unit-tmp/exec-args2.json" > "$T/unit-tmp/exec2.out"
printf 'RC=%s\n' "\$?"
EOF
PN_CACHE="$T/unit-tmp" $PN_SH "$T/unit-tmp/tool-test.sh" > "$T/unit-tmp/tool-test.out" 2>&1
assert_contains_fixed "exec: output capped to PONY_EXEC_MAX" "$T/unit-tmp/tool-test.out" "CAP=[abcde]"
assert_contains_fixed "exec: UTF-8 cap ends on char boundary" "$T/unit-tmp/tool-test.out" "CAP2=[Пр]"
assert_contains_fixed "exec: UTF-8 cap does not join next line" "$T/unit-tmp/tool-test.out" "CAP3=[Пр]"
assert_contains_fixed "exec: exit code propagated" "$T/unit-tmp/tool-test.out" "RC=7"
assert_contains_fixed "exec: exit code reported to model" "$T/unit-tmp/exec2.out" "[exit code 7]"

printf 'Привет' > "$T/unit-tmp/ru-trunc.txt"
pn_trunc "$T/unit-tmp/ru-trunc.txt" 3
_tr_len=$(wc -c < "$T/unit-tmp/ru-trunc.txt" | tr -d ' ')
assert_eq "utf8 trunc: size backs off to char boundary" "2" "$_tr_len"
assert_eq "utf8 trunc: content valid" "П" "$(cat "$T/unit-tmp/ru-trunc.txt")"

# ---------------------------------------------------------------------------
section "unit: TUI line editor (arrows/backspace/UTF-8)"

mkdir -p "$T/fakebin"
_real_dd=$(command -v dd)
cat > "$T/fakebin/dd" <<EOF
#!/bin/sh
pos=\$(cat "$T/le-pos" 2>/dev/null || echo 0)
echo \$((pos + 1)) > "$T/le-pos"
exec "$_real_dd" bs=1 skip="\$pos" count=1 2>/dev/null < "$T/le-in.bin"
EOF
chmod +x "$T/fakebin/dd"
run_le() { # printf-escaped byte sequence
	printf '%b' "$1" > "$T/le-in.bin"
	rm -f "$T/le-pos"
	PATH="$T/fakebin:$PATH" LC_ALL=C awk -f "$PN_TEST_SRC/lib/awk/lineedit.awk" \
		-v PROMPT='> ' -v TTY="$T/le-ui.txt" 2>/dev/null
}
_le=$(run_le 'abc\033[DX\r')
assert_eq "lineedit: left + insert" "abXc" "$_le"
_le=$(run_le 'абв\033[DЖ\r')
assert_eq "lineedit: UTF-8 left + insert" "абЖв" "$_le"
_le=$(run_le 'abcd\177\177X\r')
assert_eq "lineedit: backspace" "abX" "$_le"
_le=$(run_le 'abc\033[H\033[3~X\r')
assert_eq "lineedit: home + delete" "Xbc" "$_le"
_le=$(run_le 'foo bar\027\025X\r')
assert_eq "lineedit: ctrl-w + ctrl-u" "X" "$_le"
_le=$(run_le 'abc\003'); _le_rc=$?
assert_eq "lineedit: ctrl-c status" "130" "$_le_rc"
_le=$(run_le '\004'); _le_rc=$?
assert_eq "lineedit: ctrl-d eof status" "1" "$_le_rc"
_le=$(run_le 'ab\tXY\r'); _le_rc=$?
assert_eq "lineedit: tab inserts spaces" "ab  XY" "$_le"
assert_eq "lineedit: tab does not toggle mode" "0" "$_le_rc"
# INITIAL seeds the buffer (used to preserve typed text across Tab toggle)
printf 'c\033[DZ\r' > "$T/le-in.bin"
rm -f "$T/le-pos"
_le=$(PATH="$T/fakebin:$PATH" LC_ALL=C awk -f "$PN_TEST_SRC/lib/awk/lineedit.awk" \
	-v PROMPT='> ' -v INITIAL='ab' -v TTY="$T/le-ui.txt" 2>/dev/null)
assert_eq "lineedit: INITIAL + edit" "abZc" "$_le"
_le=$(run_le 'abXY\033[Z'); _le_rc=$?
assert_eq "lineedit: shift+tab returns buffer" "abXY" "$_le"
assert_eq "lineedit: shift+tab toggle status" "11" "$_le_rc"
_le=$(run_le 'abXY\005'); _le_rc=$?
assert_eq "lineedit: ctrl-e returns buffer" "abXY" "$_le"
assert_eq "lineedit: ctrl-e status" "12" "$_le_rc"
_le=$(run_le 'abXY\022'); _le_rc=$?
assert_eq "lineedit: ctrl-r returns buffer" "abXY" "$_le"
assert_eq "lineedit: ctrl-r refresh status" "13" "$_le_rc"
_le=$(run_le 'abXY\026'); _le_rc=$?
assert_eq "lineedit: ctrl-v returns buffer" "abXY" "$_le"
assert_eq "lineedit: ctrl-v preview status" "16" "$_le_rc"
_le=$(run_le 'line1\033\rline2\r')
assert_eq "lineedit: alt+enter inserts newline" "$(printf 'line1\nline2')" "$_le"
_le=$(run_le 'line1\033\r\r')
assert_eq "lineedit: enter submits after alt+enter" "line1" "$_le"
printf 'aaaaaaaaaa\r' > "$T/le-in.bin"
rm -f "$T/le-pos"
PATH="$T/fakebin:$PATH" LC_ALL=C awk -f "$PN_TEST_SRC/lib/awk/lineedit.awk" \
	-v PROMPT='> ' -v TTY="$T/le-ui.txt" -v COLS=10 >/dev/null 2>&1
if grep -qF "$(printf '\033[1A\033[J')" "$T/le-ui.txt"; then
	ok "lineedit: wrapped long line redraws previous visual row"
else
	ko "lineedit: wrapped long line redraws previous visual row"
fi
_le=$(run_le 'a\033[13;2ub\r')
assert_eq "lineedit: alt+enter CSI-u variant" "$(printf 'a\nb')" "$_le"
_le=$(run_le 'ab\033\rcd\033[A\033[DX\r')
assert_eq "lineedit: multiline up/left/insert" "$(printf 'aXb\ncd')" "$_le"
printf 'first\nsecond\n' > "$T/le-hist"
run_le_hist() {
	printf '%b' "$1" > "$T/le-in.bin"
	rm -f "$T/le-pos"
	PATH="$T/fakebin:$PATH" LC_ALL=C awk -f "$PN_TEST_SRC/lib/awk/lineedit.awk" \
		-v PROMPT='> ' -v TTY="$T/le-ui.txt" -v HISTORY="$T/le-hist" 2>/dev/null
}
_le=$(run_le_hist '\033[A\r')
assert_eq "lineedit: up recalls last history entry" "second" "$_le"
_le=$(run_le_hist '\033[A\033[A\r')
assert_eq "lineedit: up twice recalls older entry" "first" "$_le"
_le=$(run_le_hist '\033[A\033[A\033[B\r')
assert_eq "lineedit: down returns newer entry" "second" "$_le"
_le=$(run_le_hist 'draft\033[A\033[B\r')
assert_eq "lineedit: down restores unsaved draft" "draft" "$_le"
_le=$(run_le_hist 'ab\033\rcd\033[A\033[DX\r')
assert_eq "lineedit: multiline arrows still move vertically" "$(printf 'aXb\ncd')" "$_le"
printf '1\n2\n3\n' > "$T/le-hist2"
printf '%b' '\033[A\033[A\r' > "$T/le-in.bin"
rm -f "$T/le-pos"
_le=$(PATH="$T/fakebin:$PATH" LC_ALL=C awk -f "$PN_TEST_SRC/lib/awk/lineedit.awk" \
	-v PROMPT='> ' -v TTY="$T/le-ui.txt" -v HISTORY="$T/le-hist2" -v HMAX=2 2>/dev/null)
assert_eq "lineedit: HMAX limits loaded history" "2" "$_le"

# editor helper: buffer is written to the file and the saved text returned
cat > "$T/fakebin/editor" <<'EOF'
#!/bin/sh
printf 'edited: %s' "$(cat "$1")" > "$1"
EOF
chmod +x "$T/fakebin/editor"
cat > "$T/unit-tmp/editor-test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/tui.sh"
PN_CACHE="$T/unit-tmp"
PONY_EDITOR="$T/fakebin/editor"
export PONY_EDITOR PN_CACHE
out=\$(tui_edit_message "draft text")
printf 'ED=[%s]\n' "\$out"
EOF
$PN_SH "$T/unit-tmp/editor-test.sh" > "$T/unit-tmp/editor.out" 2>&1
assert_contains_fixed "editor: prefills buffer and returns saved text" \
	"$T/unit-tmp/editor.out" "ED=[edited: draft text]"
# Ctrl-V preview: last assistant markdown via PONY_PREVIEW, fallback VISUAL
cat > "$T/fakebin/previewer" <<'EOF'
#!/bin/sh
{
	printf 'PREVIEW_ARG=%s\n' "$1"
	cat "$1"
} > "$T/unit-tmp/preview.call"
EOF
chmod +x "$T/fakebin/previewer"
mkdir -p "$T/unit-tmp/preview-tmp"
cat > "$T/unit-tmp/preview-test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/tui.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/unit-tmp/preview-tmp"
export PN_AWK PN_CACHE
printf '%s\n' '{"role":"user","content":"question"}' \
	'{"role":"assistant","content":"# Answer\n\nbody"}' > "$PN_CACHE/messages.jsonl"
PONY_PREVIEW="$T/fakebin/previewer"
unset VISUAL EDITOR
export PONY_PREVIEW
PN_INTERRUPTED=1
PN_POLL_WAKE=1
tui_preview_last
printf 'RC=%s INT=%s WAKE=%s\n' "$?" "$PN_INTERRUPTED" "$PN_POLL_WAKE"
rm -f "$T/unit-tmp/preview.call"
unset PONY_PREVIEW
VISUAL="$T/fakebin/previewer"
export VISUAL
tui_preview_last
printf 'VIS_RC=%s\n' "$?"
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/unit-tmp/preview-test.sh" > "$T/unit-tmp/preview.out" 2>&1
assert_contains_fixed "preview: PONY_PREVIEW called and Ctrl-C state reset" "$T/unit-tmp/preview.out" "RC=0 INT=0 WAKE=0"
assert_contains_fixed "preview: PONY_PREVIEW receives temp markdown path" "$T/unit-tmp/preview.call" "PREVIEW_ARG="
assert_contains_fixed "preview: markdown content written" "$T/unit-tmp/preview.call" "# Answer"
assert_contains_fixed "preview: markdown body preserved" "$T/unit-tmp/preview.call" "body"
assert_contains_fixed "preview: falls back to VISUAL when PONY_PREVIEW unset" "$T/unit-tmp/preview.out" "VIS_RC=0"
assert_eq "preview: temp markdown is private" "600" "$(stat -c %a "$T/unit-tmp/preview-tmp/preview.md" 2>/dev/null)"

# ---------------------------------------------------------------------------
section "unit: edit exact trailing newlines and UTF-8 transcript cap"

mkdir -p "$T/ednl"
printf 'abc' > "$T/ednl/f1"
printf 'one\ntwo\n' > "$T/ednl/f2"
cat > "$T/ednl/test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/ednl"
export PN_AWK PN_CACHE
. "$PN_TEST_SRC/lib/tools.sh"
printf '%s' '{"path":"$T/ednl/f1","old_text":"abc","new_text":"xyz\n"}' > "\$PN_CACHE/a1.json"
tool_edit "\$PN_CACHE/a1.json" >/dev/null 2>&1
printf 'f1=[%s] sz=%s\n' "\$(tr '\n' '|' < "$T/ednl/f1")" "\$(wc -c < "$T/ednl/f1" | tr -d ' ')"
printf '%s' '{"path":"$T/ednl/f2","old_text":"one\n","new_text":"ONE\n"}' > "\$PN_CACHE/a2.json"
tool_edit "\$PN_CACHE/a2.json" >/dev/null 2>&1
printf 'f2=[%s] sz=%s\n' "\$(tr '\n' '|' < "$T/ednl/f2")" "\$(wc -c < "$T/ednl/f2" | tr -d ' ')"
mkdir -p "$T/ednl/adir"
printf '%s' '{"path":"$T/ednl/adir","content":"x"}' > "\$PN_CACHE/a3.json"
tool_write "\$PN_CACHE/a3.json"; echo "dirrc=\$?"
printf 'Привет мир' > "$T/ednl/pv.txt"
printf 'PV=[%s]\n' "\$(LC_ALL=C awk -f "$PN_TEST_SRC/lib/awk/jsonlib.awk" -f "$PN_TEST_SRC/lib/awk/utf8-trunc.awk" -v MAX=4 "$T/ednl/pv.txt")"
EOF
$PN_SH "$T/ednl/test.sh" > "$T/ednl/out.txt" 2>&1
assert_contains_fixed "edit: preserves new_text trailing newline" "$T/ednl/out.txt" "f1=[xyz|] sz=4"
assert_contains_fixed "edit: old/new with trailing newline" "$T/ednl/out.txt" "f2=[ONE|two|] sz=8"
assert_contains_fixed "write: rejects directory target" "$T/ednl/out.txt" "write: is a directory"
assert_contains_fixed "preview: UTF-8-safe character truncation" "$T/ednl/out.txt" "PV=[Прив]"

printf '%s\n' '{"role":"tool","tool_call_id":"t1","content":"Привет"}' > "$T/ednl/msgs.jsonl"
LC_ALL=C awk -f "$_awk/jsonlib.awk" -f "$_awk/transcript.awk" \
	-v MAXCHAR=0 -v MAXTOOL=3 "$T/ednl/msgs.jsonl" > "$T/ednl/tr.txt" 2>/dev/null
assert_contains_fixed "transcript: UTF-8-safe tool truncation" "$T/ednl/tr.txt" "При"

# ---------------------------------------------------------------------------
section "e2e: plan / build modes"

mkdir -p "$T/ktmp-mode"
(
	cd "$T/proj" || exit 1
	TMPDIR="$T/ktmp-mode" PONY_KEEP_TMP=1 \
		PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data-plan" \
		PONY_SESSIONS_DIR="$T/data-plan/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mode plan --mock-dir "$T/mock4" \
		-p "plan this" > "$T/out-plan.txt" 2>&1
)
assert_eq "plan mode: exit 0" "0" "$?"
_reqplan=$(ls -t "$T"/confhome/cache/*/req.json 2>/dev/null | head -1)
if grep -qF 'Current mode: PLAN (read-only)' "$_reqplan" 2>/dev/null; then
	ok "plan mode: plan prompt injected"
else
	ko "plan mode: plan prompt injected"
fi
if grep -qF '"name":"write"' "$_reqplan" 2>/dev/null; then
	ko "plan mode: write tool disabled"
else
	ok "plan mode: write tool disabled"
fi
if grep -qF '"name":"edit"' "$_reqplan" 2>/dev/null; then
	ko "plan mode: edit tool disabled"
else
	ok "plan mode: edit tool disabled"
fi
if grep -qF '"name":"read"' "$_reqplan" 2>/dev/null; then
	ok "plan mode: read tool kept"
else
	ko "plan mode: read tool kept"
fi

(
	cd "$T/proj" || exit 1
	TMPDIR="$T/ktmp-mode" PONY_KEEP_TMP=1 \
		PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data-build" \
		PONY_SESSIONS_DIR="$T/data-build/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mode build --mock-dir "$T/mock4" \
		-p "build this" > "$T/out-build.txt" 2>&1
)
assert_eq "build mode: exit 0" "0" "$?"
_reqbuild=$(ls -t "$T"/confhome/cache/*/req.json 2>/dev/null | head -1)
if grep -qF 'Current mode: PLAN' "$_reqbuild" 2>/dev/null; then
	ko "build mode: no plan prompt"
else
	ok "build mode: no plan prompt"
fi
if grep -qF '"name":"write"' "$_reqbuild" 2>/dev/null && grep -qF '"name":"edit"' "$_reqbuild" 2>/dev/null; then
	ok "build mode: write/edit enabled"
else
	ko "build mode: write/edit enabled"
fi
# invalid mode is rejected
(
	cd "$T/proj" || exit 1
	PONY_HOME="$T/confhome" PONY_DATA_DIR="$T/data-plan" \
		PONY_SESSIONS_DIR="$T/data-plan/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mode nope --mock-dir "$T/mock4" \
		-p "x" > "$T/out-badmode.txt" 2>&1
)
if [ "$?" -ne 0 ]; then ok "mode: invalid rejected"; else ko "mode: invalid rejected"; fi
assert_contains "mode: invalid reason" "$T/out-badmode.txt" "unknown mode"
rm -rf "$T/ktmp-mode"

# ---------------------------------------------------------------------------
section "e2e: auto-compaction"

mkdir -p "$T/comp/conf" "$T/comp/data/sessions" "$T/comp/mock" "$T/comp/proj"
cat > "$T/comp/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="tiny"
PONY_COLOR="never"
PONY_COMPACT="auto"
PONY_COMPACT_RESERVE=500
PONY_COMPACT_KEEP_TOKENS=50
provider_register p_mock mock "" "" 0
model_register tiny p_mock "wire-tiny" 2000 500
EOF
cat > "$T/comp/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"## Goal\nsummary-text-xyz"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
cat > "$T/comp/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"FINAL-ANSWER"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
_csess="$T/comp/data/sessions/pre.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"tiny","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z"}' > "$_csess"
_cbig=""
_i=0
while [ "$_i" -lt 160 ]; do _cbig="${_cbig}lorem ipsum dolor sit amet "; _i=$((_i + 1)); done
for _i in 1 2 3; do
	printf '{"role":"user","content":"OLD-U%s %s"}\n' "$_i" "$_cbig" >> "$_csess"
	printf '{"role":"assistant","content":"OLD-A%s %s"}\n' "$_i" "$_cbig" >> "$_csess"
done
(
	cd "$T/comp/proj" || exit 1
	PONY_HOME="$T/comp/conf" PONY_DATA_DIR="$T/comp/data" \
		PONY_SESSIONS_DIR="$T/comp/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -s pre \
		--mock-dir "$T/comp/mock" -p "new question" > "$T/comp/out.txt" 2>&1
)
assert_eq "compact: exit 0" "0" "$?"
assert_contains "compact: header rendered (opencode-style)" "$T/comp/out.txt" "Compaction"
assert_contains "compact: status rendered" "$T/comp/out.txt" "compacting session"
assert_contains "compact: summary result rendered" "$T/comp/out.txt" "summary-text-xyz"
_csum_n=$(grep -o 'summary-text-xyz' "$T/comp/out.txt" 2>/dev/null | wc -l | tr -d ' ')
assert_eq "compact: summary streamed once (no duplicate)" "1" "$_csum_n"
assert_contains "compact: final answer" "$T/comp/out.txt" "FINAL-ANSWER"
assert_contains "compact: summary in session" "$_csess" "summary-text-xyz"
assert_contains "compact: user msg kept" "$_csess" '"role":"user","content":"new question"'
assert_contains "compact: header preserved" "$_csess" '"type":"meta"'
if grep -q 'OLD-U1' "$_csess"; then
	ko "compact: old messages dropped"
else
	ok "compact: old messages dropped"
fi
# header + summary + kept tail (last assistant + new question) + final answer
_cn=$(wc -l < "$_csess" | tr -d ' ')
assert_eq "compact: session line count" "5" "$_cn"

# ---------------------------------------------------------------------------
section "e2e: /compact summary streams like a normal message"

mkdir -p "$T/cstream/bin" "$T/cstream/conf" "$T/cstream/data/sessions" "$T/cstream/proj"
cat > "$T/cstream/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://cstream.invalid/v1"
PONY_MODEL="cs"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_COMPACT="auto"
PONY_COMPACT_RESERVE=500
PONY_COMPACT_KEEP_TOKENS=50
provider_register csp openai "http://cstream.invalid/v1" "K" 0
model_register cs csp "wire-cs" 2000 500
EOF
cat > "$T/cstream/bin/curl" <<EOF
#!/bin/sh
_n=0
[ -f "$T/cstream/count" ] && _n=\$(cat "$T/cstream/count")
_n=\$((_n + 1))
printf '%s' "\$_n" > "$T/cstream/count"
if [ "\$_n" = 1 ]; then
	printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"SUMMARY-FIRST"},"finish_reason":null}]}\n'
	_i=0
	while [ ! -f "$T/cstream/go" ] && [ "\$_i" -lt 100 ]; do sleep 0.05; _i=\$((_i + 1)); done
	printf 'data: {"choices":[{"index":0,"delta":{"content":"-SECOND"},"finish_reason":null}]}\n'
	printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
	printf 'data: [DONE]\n'
else
	printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"FINAL-AFTER-SUMMARY"},"finish_reason":null}]}\n'
	printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
	printf 'data: [DONE]\n'
fi
EOF
chmod +x "$T/cstream/bin/curl"
_cssess="$T/cstream/data/sessions/pre.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"cs","provider":"csp","cwd":"/tmp","created":"2026-01-01T00:00:00Z"}' > "$_cssess"
_csbig=""
_i=0
while [ "$_i" -lt 160 ]; do _csbig="${_csbig}lorem ipsum dolor sit amet "; _i=$((_i + 1)); done
for _i in 1 2 3; do
	printf '{"role":"user","content":"OLD-CU%s %s"}\n' "$_i" "$_csbig" >> "$_cssess"
	printf '{"role":"assistant","content":"OLD-CA%s %s"}\n' "$_i" "$_csbig" >> "$_cssess"
done
(
	cd "$T/cstream/proj" || exit 1
	PATH="$T/cstream/bin:$PATH" PONY_HOME="$T/cstream/conf" \
		PONY_DATA_DIR="$T/cstream/data" \
		PONY_SESSIONS_DIR="$T/cstream/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -s pre -p "new question" \
		> "$T/cstream/out.txt" 2>&1
) &
_cs_pid=$!
_i=0
while [ "$_i" -lt 100 ]; do
	grep -q 'SUMMARY-FIRST' "$T/cstream/out.txt" 2>/dev/null && break
	sleep 0.05
	_i=$((_i + 1))
done
if grep -q 'SUMMARY-FIRST' "$T/cstream/out.txt" 2>/dev/null && \
	! grep -q 'SUMMARY-SECOND' "$T/cstream/out.txt" 2>/dev/null; then
	ok "compact stream: first summary chunk shown before stream EOF"
else
	ko "compact stream: first summary chunk shown before stream EOF"
fi
: > "$T/cstream/go"
wait "$_cs_pid"
assert_contains "compact stream: full summary displayed" "$T/cstream/out.txt" "SUMMARY-FIRST-SECOND"
assert_contains "compact stream: final answer displayed" "$T/cstream/out.txt" "FINAL-AFTER-SUMMARY"
assert_contains "compact stream: summary persisted" "$_cssess" "SUMMARY-FIRST-SECOND"

# ---------------------------------------------------------------------------
section "e2e: parallel tool calls"

mkdir -p "$T/par/conf" "$T/par/data/sessions" "$T/par/mock" "$T/par/proj" "$T/par/ktmp"
cat > "$T/par/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="pm"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/par/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"running in parallel"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"p1","function":{"name":"exec","arguments":"{\"command\":\"touch .p1.started; i=0; while [ ! -f .p2.started ] && [ $i -lt 100 ]; do sleep 0.05; i=$((i+1)); done; if [ -f .p2.started ]; then printf PAR-A-OK; else printf PAR-A-SEQ; fi\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"p2","function":{"name":"exec","arguments":"{\"command\":\"touch .p2.started; i=0; while [ ! -f .p1.started ] && [ $i -lt 100 ]; do sleep 0.05; i=$((i+1)); done; if [ -f .p1.started ]; then printf PAR-B-OK; else printf PAR-B-SEQ; fi\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":2,"id":"p3","function":{"name":"write","arguments":"{\"path\":\"par1.txt\",\"content\":\"ONE-PAR\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":3,"id":"p4","function":{"name":"write","arguments":"{\"path\":\"par2.txt\",\"content\":\"TWO-PAR\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/par/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"PAR-DONE"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
_pt0=$(date +%s%3N)
(
	cd "$T/par/proj" || exit 1
	TMPDIR="$T/par/ktmp" PONY_KEEP_TMP=1 PONY_HOME="$T/par/conf" \
		PONY_DATA_DIR="$T/par/data" PONY_SESSIONS_DIR="$T/par/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/par/mock" \
		-p "parallel" > "$T/par/out.txt" 2>&1
)
_pt_rc=$?
_pt1=$(date +%s%3N)
_pt_ms=$((_pt1 - _pt0))
assert_eq "parallel: exit 0" "0" "$_pt_rc"
assert_contains "parallel: final answer" "$T/par/out.txt" "PAR-DONE"
_psess=$(ls "$T"/par/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "parallel: first tool result" "$_psess" '"tool_call_id":"p1","content":"PAR-A-OK"'
assert_contains_fixed "parallel: second tool result" "$_psess" '"tool_call_id":"p2","content":"PAR-B-OK"'
_p1ln=$(grep -n '"tool_call_id":"p1"' "$_psess" 2>/dev/null | head -1 | cut -d: -f1)
_p2ln=$(grep -n '"tool_call_id":"p2"' "$_psess" 2>/dev/null | head -1 | cut -d: -f1)
if [ -n "$_p1ln" ] && [ -n "$_p2ln" ] && [ "$_p1ln" -lt "$_p2ln" ]; then
	ok "parallel: results keep tool_calls order"
else
	ko "parallel: results keep tool_calls order"
fi
if [ "$_pt_ms" -lt 3000 ]; then
	ok "parallel: commands ran concurrently (${_pt_ms} ms)"
else
	ko "parallel: commands ran concurrently (${_pt_ms} ms)"
fi
assert_eq "parallel: write 1 content isolated" "ONE-PAR" "$(cat "$T/par/proj/par1.txt" 2>/dev/null)"
assert_eq "parallel: write 2 content isolated" "TWO-PAR" "$(cat "$T/par/proj/par2.txt" 2>/dev/null)"

# ---------------------------------------------------------------------------
section "e2e: internal commands during a turn + deferred compact"

mkdir -p "$T/int/conf" "$T/int/data/sessions" "$T/int/mock" "$T/int/proj" "$T/int/ktmp"
cat > "$T/int/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m1"
PONY_COLOR="never"
PONY_SKILLS="off"
provider_register mp mock "" "" 0
model_register m1 mp "wire1" 10000 100
model_register m2 mp "wire2" 10000 100
model_variant m1 low '{"reasoningEffort":"low"}'
model_variant m1 high '{"reasoningEffort":"high"}'
model_variant m2 low '{"reasoningEffort":"low"}'
model_variant m2 high '{"reasoningEffort":"high"}'
EOF
cat > "$T/int/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"applying"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"i1","function":{"name":"pony","arguments":"{\"action\":\"variant\",\"value\":\"high\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"i2","function":{"name":"pony","arguments":"{\"action\":\"reload\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":2,"id":"i3","function":{"name":"pony","arguments":"{\"action\":\"model\",\"value\":\"m2\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":3,"id":"i4","function":{"name":"pony","arguments":"{\"action\":\"variant\",\"value\":\"high\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":4,"id":"i5","function":{"name":"pony","arguments":"{\"action\":\"mode\",\"value\":\"plan\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":5,"id":"i6","function":{"name":"pony","arguments":"{\"action\":\"command\",\"value\":\"/title Internal Title\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/int/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"INTERNAL-OK"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/int/proj" || exit 1
	TMPDIR="$T/int/ktmp" PONY_KEEP_TMP=1 PONY_HOME="$T/int/conf" \
		PONY_DATA_DIR="$T/int/data" PONY_SESSIONS_DIR="$T/int/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/int/mock" \
		-p "switch internal" > "$T/int/out.txt" 2>&1
)
assert_eq "internal: exit 0" "0" "$?"
assert_contains "internal: turn continues after commands" "$T/int/out.txt" "INTERNAL-OK"
_isess=$(ls "$T"/int/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "internal: variant applied in main shell" "$_isess" "\"tool_call_id\":\"i1\",\"content\":\"export PONY_VARIANT='high'"
assert_contains "internal: reload result" "$_isess" '"tool_call_id":"i2","content":"reloaded: models=2'
assert_contains_fixed "internal: model switch persisted" "$_isess" "\"tool_call_id\":\"i3\",\"content\":\"export PONY_MODEL='m2'"
assert_contains_fixed "internal: mode switch persisted" "$_isess" "\"tool_call_id\":\"i5\",\"content\":\"export PONY_MODE='plan'"
assert_contains_fixed "internal: slash command title" "$_isess" "\"tool_call_id\":\"i6\",\"content\":\"export PONY_TITLE='Internal Title'"
assert_contains_fixed "internal: title stored in meta" "$_isess" '"title":"Internal Title"'
assert_contains_fixed "internal: session meta model updated" "$_isess" '"model":"m2"'
assert_contains_fixed "internal: session meta variant updated" "$_isess" '"variant":"high"'
_ireq=$(ls -t "$T"/int/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains "internal: next request uses switched model wire" "$_ireq" '"model":"wire2"'
assert_contains "internal: next request uses variant params" "$_ireq" '"reasoning_effort":"high"'
assert_contains "internal: next request uses plan mode" "$_ireq" 'Current mode: PLAN'

mkdir -p "$T/ic/conf" "$T/ic/data/sessions" "$T/ic/mock" "$T/ic/proj"
cat > "$T/ic/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_COMPACT="off"
EOF
cat > "$T/ic/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"compacting"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"cc","function":{"name":"pony","arguments":"{\"action\":\"compact\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/ic/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"DEFERRED-SUMMARY"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
cat > "$T/ic/mock/003.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"AFTER-COMPACT"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/ic/proj" || exit 1
	PONY_HOME="$T/ic/conf" PONY_DATA_DIR="$T/ic/data" \
		PONY_SESSIONS_DIR="$T/ic/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/ic/mock" \
		-p "need compact" > "$T/ic/out.txt" 2>&1
)
assert_eq "internal compact: exit 0" "0" "$?"
assert_contains "internal compact: header rendered" "$T/ic/out.txt" "Compaction"
assert_contains "internal compact: summary displayed" "$T/ic/out.txt" "DEFERRED-SUMMARY"
_icsum_n=$(grep -o 'DEFERRED-SUMMARY' "$T/ic/out.txt" 2>/dev/null | wc -l | tr -d ' ')
assert_eq "internal compact: summary streamed once" "1" "$_icsum_n"
assert_contains "internal compact: turn continues" "$T/ic/out.txt" "AFTER-COMPACT"
_icsess=$(ls "$T"/ic/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "internal compact: queued result" "$_icsess" '"tool_call_id":"cc","content":"compaction queued"'
assert_contains "internal compact: summary stored" "$_icsess" "DEFERRED-SUMMARY"
assert_contains "internal compact: final stored" "$_icsess" "AFTER-COMPACT"
if grep -Fq '"role":"user","content":"need compact"' "$_icsess"; then
	ko "internal compact: old messages dropped"
else
	ok "internal compact: old messages dropped"
fi

# ---------------------------------------------------------------------------
section "e2e: rename, export/import sessions"

mkdir -p "$T/ft/conf" "$T/ft/data/sessions" "$T/ft/mock" "$T/ft/proj"
cat > "$T/ft/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
EOF
cat > "$T/ft/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"FT-ANSWER"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
ft_run() {
	(
		cd "$T/ft/proj" || exit 1
		PONY_HOME="$T/ft/conf" PONY_DATA_DIR="$T/ft/data" \
			PONY_SESSIONS_DIR="$T/ft/data/sessions" \
			$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/ft/mock" "$@"
	)
}
ft_run -p "original prompt" > "$T/ft/out-orig.txt" 2>&1
assert_eq "ft: initial session" "0" "$?"
ft_run --list-sessions > "$T/ft/list1.txt" 2>&1
assert_contains "ft: preview from first prompt" "$T/ft/list1.txt" "original prompt"
_ftname=$(ls -1t "$T/ft/data/sessions"/*.output.jsonl | head -1 | sed 's#.*/##; s/\.output\.jsonl$//')

ft_run --title "$_ftname" "Custom Title" > "$T/ft/out-ren.txt" 2>&1
assert_eq "ft: rename exit 0" "0" "$?"
ft_run --list-sessions > "$T/ft/list-ren.txt" 2>&1
assert_contains "ft: renamed title in list" "$T/ft/list-ren.txt" "Custom Title"
# empty title resets to automatic (first prompt) preview
ft_run --title "$_ftname" "" > "$T/ft/out-ren2.txt" 2>&1
ft_run --list-sessions > "$T/ft/list-ren2.txt" 2>&1
assert_contains "ft: reset title falls back to first prompt" "$T/ft/list-ren2.txt" "original prompt"

# old session without title: explicit rename adds meta.title
_oldsess="$T/ft/data/sessions/old-norename.output.jsonl"
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z"}' \
	'{"role":"user","content":"old session question"}' > "$_oldsess"
ft_run --title old-norename "Old Renamed" > "$T/ft/out-oldren.txt" 2>&1
assert_contains "ft: rename adds title to old session" "$_oldsess" '"title":"Old Renamed"'

# export to JSON, then import into a new directory (cwd override)
ft_run --export "$_ftname" > "$T/ft/export.json" 2> "$T/ft/export.err"
assert_eq "ft: export exit 0" "0" "$?"
assert_contains_fixed "ft: export is a pony-session object" "$T/ft/export.json" '"type":"pony-session"'
assert_contains_fixed "ft: export contains messages" "$T/ft/export.json" '"role":"assistant","content":"FT-ANSWER"'
assert_contains_fixed "ft: export includes state snapshot" "$T/ft/export.json" '"state":"# pony session state v1\n'
assert_contains_fixed "ft: export state carries counters" "$T/ft/export.json" "PN_MSG_COUNT='2'"
ft_run --title "$_ftname" "Sanitize Me" > /dev/null 2>&1
ft_run --sanitize --export "$_ftname" > "$T/ft/export-s.json" 2>&1
assert_contains_fixed "ft: sanitized export redacts title" "$T/ft/export-s.json" '"title":"[redacted]"'
assert_contains_fixed "ft: sanitized export redacts cwd" "$T/ft/export-s.json" '"cwd":"[redacted]"'
if grep -qF 'Sanitize Me' "$T/ft/export-s.json"; then
	ko "ft: sanitized export redacts title in state"
else
	ok "ft: sanitized export redacts title in state"
fi
ft_run --title "$_ftname" "" > /dev/null 2>&1

ft_run --import "$T/ft/export.json" --directory "$T/ft/imported-dir" > "$T/ft/import.out" 2>&1
assert_eq "ft: import exit 0" "0" "$?"
assert_contains "ft: import reports session name" "$T/ft/import.out" "imported session:"
if grep -qF '"cwd":"'"$T/ft/imported-dir"'"' "$T"/ft/data/sessions/*.output.jsonl 2>/dev/null; then
	ok "ft: import applies --directory as cwd"
else
	ko "ft: import applies --directory as cwd"
fi
_impn=$(sed -n 's/^imported session: //p' "$T/ft/import.out" | head -1)
if [ -n "$_impn" ] && [ -f "$T/ft/data/sessions/$_impn.output.jsonl" ]; then
	case "$_impn" in
		[0-9a-z][0-9a-z][0-9a-z][0-9a-z][0-9a-z][0-9a-z]) ok "ft: imported session name is 6 chars a-z0-9" ;;
		*) ko "ft: imported session name is 6 chars a-z0-9 ($_impn)" ;;
	esac
	_msgs=$(grep -c '"role"' "$T/ft/data/sessions/$_impn.output.jsonl")
	assert_eq "ft: imported session keeps messages" "2" "$_msgs"
	_impstate="$T/ft/data/sessions/$_impn.state"
	if [ -f "$_impstate" ] && grep -qF '# pony session state v1' "$_impstate" && \
		grep -qF "PN_MSG_COUNT='2'" "$_impstate" && \
		grep -qF "PN_SESSION_NAME='$_impn'" "$_impstate" && \
		grep -qF "PONY_SESSION='$_impn'" "$_impstate"; then
		ok "ft: import restores state file with new session id"
	else
		ko "ft: import restores state file with new session id"
	fi
	ft_run --list-sessions > "$T/ft/list-imp.txt" 2>&1
	assert_contains "ft: imported session preview" "$T/ft/list-imp.txt" "original prompt"
else
	ko "ft: imported session file exists"
fi

# JSONL import (plain saved session file) is accepted too
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"jsonl-import-title"}' \
	'{"role":"user","content":"jsonl-import-body"}' > "$T/ft/raw.jsonl"
ft_run --import "$T/ft/raw.jsonl" > "$T/ft/import2.out" 2>&1
assert_contains "ft: JSONL import accepted" "$T/ft/import2.out" "imported session:"
_imp2n=$(sed -n 's/^imported session: //p' "$T/ft/import2.out" | head -1)
if [ -n "$_imp2n" ] && [ ! -e "$T/ft/data/sessions/$_imp2n.state" ]; then
	ok "ft: JSONL import without state creates no state file"
else
	ko "ft: JSONL import without state creates no state file"
fi
ft_run --list-sessions > "$T/ft/list-jsonl.txt" 2>&1
assert_contains "ft: JSONL imported preview" "$T/ft/list-jsonl.txt" "jsonl-import-ti"

# pretty-printed exported JSON is normalized to one-line JSONL records
cat > "$T/ft/pretty.json" <<'EOF'
{
  "type": "pony-session",
  "version": 1,
  "name": "abc123",
  "meta": {
    "type": "meta",
    "version": 1,
    "cwd": "/tmp",
    "title": "pretty"
  },
  "messages": [
    {
      "role": "user",
      "content": "pretty-body"
    }
  ]
}
EOF
ft_run --import "$T/ft/pretty.json" > "$T/ft/import-pretty.out" 2>&1
_imp_pretty=$(sed -n 's/^imported session: //p' "$T/ft/import-pretty.out" | head -1)
if [ -n "$_imp_pretty" ] && [ -f "$T/ft/data/sessions/$_imp_pretty.output.jsonl" ] && \
	[ "$(wc -l < "$T/ft/data/sessions/$_imp_pretty.output.jsonl" | tr -d ' ')" = "2" ]; then
	ok "ft: pretty JSON import produces 2 JSONL lines"
else
	ko "ft: pretty JSON import produces 2 JSONL lines"
fi

# invalid import fails cleanly
ft_run --import "$T/ft/no-such-file.json" > "$T/ft/import-bad.out" 2>&1
if [ "$?" -ne 0 ]; then ok "ft: missing import file rejected"; else ko "ft: missing import file rejected"; fi
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"bad"}' \
	'{"role":"bogus","content":"x"}' > "$T/ft/bad-role.jsonl"
ft_run --import "$T/ft/bad-role.jsonl" > "$T/ft/import-role.out" 2>&1
if [ "$?" -ne 0 ] && grep -q 'invalid role' "$T/ft/import-role.out"; then
	ok "ft: import rejects invalid message role"
else
	ko "ft: import rejects invalid message role"
fi

# ---------------------------------------------------------------------------
section "e2e: goal mode (reviewer loop)"

mkdir -p "$T/goal/conf" "$T/goal/data/sessions" "$T/goal/mock" "$T/goal/proj"
cat > "$T/goal/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_GOAL_MAX_ROUNDS=5
EOF
mk_turn() { # FILE CONTENT (may be multi-line)
	_body=$(printf '%s' "$2" | LC_ALL=C awk '{ printf "%s%s", (NR > 1 ? sprintf("%c", 92) "n" : ""), $0 }')
	printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"%s"},"finish_reason":null}]}\ndata: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\ndata: [DONE]\n' \
		"$_body" > "$1"
}
mk_turn "$T/goal/mock/001.sse" "working round 1"
mk_turn "$T/goal/mock/002.sse" "VERDICT: continue
REASON: tests not run yet
NEXT: run the tests"
mk_turn "$T/goal/mock/003.sse" "ran tests, all green"
mk_turn "$T/goal/mock/004.sse" "VERDICT: done
REASON: tests pass and goal is satisfied
NEXT:"
(
	cd "$T/goal/proj" || exit 1
	PONY_HOME="$T/goal/conf" PONY_DATA_DIR="$T/goal/data" \
		PONY_SESSIONS_DIR="$T/goal/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/goal/mock" \
		--goal "fix all tests" > "$T/goal/out.txt" 2>&1
)
assert_eq "goal: exit 0" "0" "$?"
assert_contains_fixed "goal: rounds rendered as gray [goal] marker" "$T/goal/out.txt" "[goal] round 2/5"
assert_contains_fixed "goal: achieved note as [goal] marker" "$T/goal/out.txt" "[goal] achieved (round 2): tests pass and goal is satisfied"
_gsess=$(ls "$T"/goal/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains "goal: status achieved in meta" "$_gsess" '"goal_status":"achieved"'
assert_contains "goal: rounds persisted" "$_gsess" '"goal_rounds":2'
assert_contains "goal: objective persisted" "$_gsess" '"goal":"fix all tests"'
assert_contains "goal: title from objective" "$_gsess" '"title":"fix all tests"'
assert_contains "goal: reviewer next step passed to agent" "$_gsess" "Next step: run the tests"
_gmsgs=$(grep -c '"role"' "$_gsess")
assert_eq "goal: two agent rounds persisted" "4" "$_gmsgs"

# max rounds pauses the goal (reviewer keeps saying continue)
mkdir -p "$T/goalmax/conf" "$T/goalmax/data/sessions" "$T/goalmax/mock" "$T/goalmax/proj"
cat > "$T/goalmax/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_GOAL_MAX_ROUNDS=1
EOF
mk_turn "$T/goalmax/mock/001.sse" "round work"
mk_turn "$T/goalmax/mock/002.sse" "VERDICT: continue
REASON: still not done
NEXT: more"
(
	cd "$T/goalmax/proj" || exit 1
	PONY_HOME="$T/goalmax/conf" PONY_DATA_DIR="$T/goalmax/data" \
		PONY_SESSIONS_DIR="$T/goalmax/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/goalmax/mock" \
		--goal "endless goal" > "$T/goalmax/out.txt" 2>&1
)
_maxsess=$(ls "$T"/goalmax/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains "goal: max rounds pauses" "$_maxsess" '"goal_status":"paused"'
assert_contains_fixed "goal: max rounds reason" "$_maxsess" 'max rounds (1) reached'

# -g alias and --goal-max-rounds CLI override
mkdir -p "$T/goalalias/conf" "$T/goalalias/data/sessions" "$T/goalalias/mock" "$T/goalalias/proj"
cat > "$T/goalalias/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_GOAL_MAX_ROUNDS=5
EOF
cp "$T/goal/mock/001.sse" "$T/goalalias/mock/001.sse"
cp "$T/goal/mock/002.sse" "$T/goalalias/mock/002.sse"
cp "$T/goal/mock/003.sse" "$T/goalalias/mock/003.sse"
cp "$T/goal/mock/004.sse" "$T/goalalias/mock/004.sse"
(
	cd "$T/goalalias/proj" || exit 1
	PONY_HOME="$T/goalalias/conf" PONY_DATA_DIR="$T/goalalias/data" \
		PONY_SESSIONS_DIR="$T/goalalias/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/goalalias/mock" \
		-g "alias goal" --goal-max-rounds 2 > "$T/goalalias/out.txt" 2>&1
)
assert_eq "goal: -g alias exits 0" "0" "$?"
assert_contains_fixed "goal: -g starts goal rounds" "$T/goalalias/out.txt" "[goal] round 2/2"
assert_contains_fixed "goal: -g completes goal" "$T/goalalias/out.txt" "[goal] achieved (round 2)"
_gsess_alias=$(ls "$T"/goalalias/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "goal: --goal-max-rounds overrides session cap" "${_gsess_alias%.output.jsonl}.state" "export PONY_GOAL_MAX_ROUNDS='2'"
assert_contains_fixed "goal: --goal-max-rounds rounds meta" "$_gsess_alias" '"goal_rounds":2'

# ---------------------------------------------------------------------------
section "e2e: btw side question (not persisted)"

mkdir -p "$T/btw/conf" "$T/btw/data/sessions" "$T/btw/mock" "$T/btw/proj"
cat > "$T/btw/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
EOF
cat > "$T/btw/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"SIDE-ANSWER"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
btw_run() {
	(
		cd "$T/btw/proj" || exit 1
		PONY_HOME="$T/btw/conf" PONY_DATA_DIR="$T/btw/data" \
			PONY_SESSIONS_DIR="$T/btw/data/sessions" \
			$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/btw/mock" "$@"
	)
}
btw_run -p "context question" > "$T/btw/out0.txt" 2>&1
_bsess=$(ls "$T"/btw/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_bbefore=$(sha256sum "$_bsess" 2>/dev/null)
btw_run -s latest -b "what is this?" > "$T/btw/out.txt" 2>&1
assert_eq "btw: exit 0" "0" "$?"
assert_contains "btw: answer streamed" "$T/btw/out.txt" "SIDE-ANSWER"
# -b must use the same btw prompt/tool scope even when session mode is build
mkdir -p "$T/btwprompt/conf" "$T/btwprompt/data/sessions" "$T/btwprompt/mock" "$T/btwprompt/proj" "$T/btwprompt/tmp"
cat > "$T/btwprompt/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cp "$T/btw/mock/001.sse" "$T/btwprompt/mock/001.sse"
(
	cd "$T/btwprompt/proj" || exit 1
	PONY_HOME="$T/btwprompt/conf" PONY_DATA_DIR="$T/btwprompt/data" \
		PONY_SESSIONS_DIR="$T/btwprompt/data/sessions" TMPDIR="$T/btwprompt/tmp" \
		PONY_KEEP_TMP=1 PONY_SYSTEM_PROMPT=full \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/btwprompt/mock" -b "btw prompt" > "$T/btwprompt/out.txt" 2>&1
)
_btwreq=$(ls -t "$T"/btwprompt/conf/cache/*/req.json 2>/dev/null | head -1)
if { grep -qF 'Manage external harnesses' "$_btwreq" 2>/dev/null && \
	grep -qF 'Current mode: BTW' "$_btwreq" 2>/dev/null && \
	! grep -qF '"name":"read"' "$_btwreq" 2>/dev/null; }; then
	ok "btw: -b includes btw override with selected base and no tools"
else
	ko "btw: -b includes btw override with selected base and no tools"
fi
assert_contains_fixed "btw: note shown as [bwt]" "$T/btw/out.txt" "[bwt]"
assert_eq "btw: no blank line before [bwt]" "[bwt]" "$(head -n 1 "$T/btw/out.txt")"
if grep -qF 'answer is not saved to the session' "$T/btw/out.txt"; then
	ko "btw: old note text removed"
else
	ok "btw: old note text removed"
fi
if grep -qE '^\[end\] [0-9]+ ms \| iter -/- \| calls -/- \| in [0-9]+/off \| out [0-9]+/off$' "$T/btw/out.txt"; then
	ok "btw: summary line with - for inapplicable fields"
else
	ko "btw: summary line with - for inapplicable fields"
fi
if grep -qF 'context question' "$T/btw/out.txt"; then
	ko "btw: -s latest -b does not print history"
else
	ok "btw: -s latest -b does not print history"
fi
_bafter=$(sha256sum "$_bsess" 2>/dev/null)
if [ "$_bbefore" = "$_bafter" ]; then
	ok "btw: session file untouched"
else
	ko "btw: session file untouched"
fi
_bn=$(grep -c '"role"' "$_bsess")
assert_eq "btw: session message count unchanged" "2" "$_bn"

# slow HTTP stream in -s -b must wake promptly (regression: subshell poll hang)
mkdir -p "$T/btwslow/conf" "$T/btwslow/sessions" "$T/btwslow/proj" "$T/btwslow/tmp" "$T/btwslow/bin"
cat > "$T/btwslow/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_API_BASE="http://slow.invalid/v1"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_AGENTS="off"
EOF
cat > "$T/btwslow/bin/curl" <<'EOF'
#!/bin/sh
sleep 0.3
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"SLOW-BTW"},"finish_reason":"stop"}]}\n'
printf 'data: [DONE]\n'
EOF
chmod +x "$T/btwslow/bin/curl"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"openai","cwd":"'"$T/btwslow/proj"'","created":"2026-01-01T00:00:00Z","title":"slow"}' '{"role":"user","content":"hi"}' > "$T/btwslow/sessions/abc123.output.jsonl"
_tb0=$(date +%s)
(
	cd "$T/btwslow/proj" || exit 1
	PATH="$T/btwslow/bin:$PATH" PONY_HOME="$T/btwslow/conf" PONY_DATA_DIR="$T/btwslow/conf" \
		PONY_SESSIONS_DIR="$T/btwslow/sessions" TMPDIR="$T/btwslow/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -s latest -b "slow question" > "$T/btwslow/out.txt" 2>&1
)
_tbrc=$?
_tb1=$(date +%s)
assert_eq "btw slow stream: exit 0" "0" "$_tbrc"
assert_contains "btw slow stream: answer shown" "$T/btwslow/out.txt" "SLOW-BTW"
if [ $((_tb1 - _tb0)) -le 4 ]; then
	ok "btw slow stream: completes without polling hang"
else
	ko "btw slow stream: completes without polling hang ($((_tb1 - _tb0))s)"
fi

# --btw without -s must not create an empty session file
(
	cd "$T/btw/proj" || exit 1
	PONY_HOME="$T/btw/conf" PONY_DATA_DIR="$T/btw/data-nosess" \
		PONY_SESSIONS_DIR="$T/btw/data-nosess/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/btw/mock" \
		--btw "what is this?" > "$T/btw/out-nosess.txt" 2>&1
)
assert_eq "btw: --btw without session exits 0" "0" "$?"
assert_contains "btw: --btw without session answers" "$T/btw/out-nosess.txt" "SIDE-ANSWER"
if ls "$T/btw/data-nosess/sessions"/*.output.jsonl >/dev/null 2>&1; then
	ko "btw: --btw without session creates no session file"
else
	ok "btw: --btw without session creates no session file"
fi

# ---------------------------------------------------------------------------
section "unit: goal pause/clear"

cat > "$T/unit-tmp/goal-test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/unit-tmp"
export PN_AWK PN_CACHE
. "$PN_TEST_SRC/lib/session.sh"
. "$PN_TEST_SRC/lib/goal.sh"
tui_note() { :; }
PONY_SESSIONS_DIR="$T/unit-tmp/gsessions"
mkdir -p "\$PONY_SESSIONS_DIR"
PN_SESSION_NAME=gt
PN_SESSION_FILE="\$PONY_SESSIONS_DIR/gt.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":""}' > "\$PN_SESSION_FILE"
goal_load
goal_set "test objective"
goal_pause
goal_show
cp "\$PN_SESSION_FILE" "$T/unit-tmp/goal-paused.jsonl"
goal_clear
goal_show
cp "\$PN_SESSION_FILE" "$T/unit-tmp/goal-cleared.jsonl"
PONY_GOAL_MAX_ROUNDS=50
goal_command 7
printf 'MAX=%s\n' "\$PONY_GOAL_MAX_ROUNDS"
goal_set "test objective"
goal_command 3
printf 'SHOW=%s\n' "\$(goal_show | tr '\n' '|')"
if goal_command 0 >/dev/null 2>&1; then
	printf 'BAD_RC=0\n'
else
	printf "BAD_RC=%s\n" "\$?"
fi
EOF
$PN_SH "$T/unit-tmp/goal-test.sh" > "$T/unit-tmp/goal-test.out" 2>&1
assert_contains_fixed "goal api: goal persisted while paused" "$T/unit-tmp/goal-paused.jsonl" '"goal":"test objective"'
assert_contains_fixed "goal api: pause persisted in meta" "$T/unit-tmp/goal-paused.jsonl" '"goal_status":"paused"'
assert_contains "goal api: pause status shown" "$T/unit-tmp/goal-test.out" "status: paused"
assert_contains_fixed "goal api: clear empties meta goal" "$T/unit-tmp/goal-cleared.jsonl" '"goal":""'
assert_contains "goal api: clear shows none" "$T/unit-tmp/goal-test.out" "goal: none"
assert_contains_fixed "goal api: /goal N updates max rounds" "$T/unit-tmp/goal-test.out" "MAX=7"
assert_contains_fixed "goal api: /goal N used by goal status" "$T/unit-tmp/goal-test.out" "rounds: 0/3"
assert_contains_fixed "goal api: /goal N persisted in state" "$T/unit-tmp/gsessions/gt.state" "export PONY_GOAL_MAX_ROUNDS='3'"
assert_contains_fixed "goal api: invalid zero rounds rejected" "$T/unit-tmp/goal-test.out" "BAD_RC=1"

# ---------------------------------------------------------------------------
section "e2e: quiet mode + random 6-char session names"

mkdir -p "$T/quiet/conf" "$T/quiet/data/sessions" "$T/quiet/mock" "$T/quiet/proj"
cat > "$T/quiet/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="always"
PONY_SKILLS="off"
EOF
cat > "$T/quiet/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"SECRET-THINK"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"content":"INTERMEDIATE-TEXT"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"cq","function":{"name":"ls","arguments":"{\"path\":\".\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/quiet/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"FINAL-ONLY"},"finish_reason":"stop"}]}
data: [DONE]
SSE
quiet_run() {
	(
		cd "$T/quiet/proj" || exit 1
		PONY_HOME="$T/quiet/conf" PONY_DATA_DIR="$T/quiet/data" \
			PONY_SESSIONS_DIR="$T/quiet/data/sessions" \
			$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/quiet/mock" "$@"
	)
}
quiet_run -q -p "quiet test" > "$T/quiet/out.txt" 2> "$T/quiet/err.txt"
assert_eq "quiet: exit 0" "0" "$?"
assert_eq "quiet: stdout is only final answer" "FINAL-ONLY" "$(cat "$T/quiet/out.txt")"
if grep -qE 'SECRET-THINK|INTERMEDIATE-TEXT|thinking|iter | ls ' "$T/quiet/out.txt"; then
	ko "quiet: no thinking/tools/intermediate output"
else
	ok "quiet: no thinking/tools/intermediate output"
fi
_esc_ch=$(printf '\033')
if grep -qF "$_esc_ch" "$T/quiet/out.txt"; then
	ko "quiet: no ANSI colors"
else
	ok "quiet: no ANSI colors"
fi
(
	cd "$T/quiet/proj" || exit 1
	PONY_QUIET=1 PONY_HOME="$T/quiet/conf" \
		PONY_DATA_DIR="$T/quiet/data" \
		PONY_SESSIONS_DIR="$T/quiet/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/quiet/mock" \
		-p "quiet env" > "$T/quiet/out-env.txt" 2>&1
)
assert_eq "quiet: PONY_QUIET=1 works" "FINAL-ONLY" "$(cat "$T/quiet/out-env.txt")"
_qnames=$(ls "$T/quiet/data/sessions"/*.output.jsonl 2>/dev/null | sed 's#.*/##; s/\.output\.jsonl$//')
assert_eq "session name: number of sessions" "2" "$(printf '%s\n' "$_qnames" | grep -c .)"
_qbad=0
for _qn in $_qnames; do
	case "$_qn" in
		[0-9a-z][0-9a-z][0-9a-z][0-9a-z][0-9a-z][0-9a-z]) ;;
		*) _qbad=1 ;;
	esac
done
if [ "$_qbad" = 0 ]; then ok "session name: all are 6-char a-z0-9 random ids"; else ko "session name: all are 6-char a-z0-9 random ids ($_qnames)"; fi

# ---------------------------------------------------------------------------
section "e2e: resume recent history, --exec, --no-session-output"

mkdir -p "$T/res/conf" "$T/res/data/sessions" "$T/res/mock" "$T/res/proj"
cat > "$T/res/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/res/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"NEXT-ANSWER"},"finish_reason":"stop"}]}
data: [DONE]
SSE
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/res/proj"'","created":"2026-01-01T00:00:00Z","title":"recent test"}' \
	'{"role":"user","content":"OLDEST-MESSAGE"}' \
	'{"role":"assistant","content":"SECOND-MESSAGE"}' \
	'{"role":"user","content":"THIRD-MESSAGE"}' \
	'{"role":"assistant","content":"LATEST-MESSAGE"}' > "$T/res/data/sessions/123456.output.jsonl"
(
	cd "$T/res/proj" || exit 1
	PONY_RESUME_TAIL=2 PONY_HOME="$T/res/conf" \
		PONY_DATA_DIR="$T/res/data" \
		PONY_SESSIONS_DIR="$T/res/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -s latest \
		--mock-dir "$T/res/mock" -p "continue" > "$T/res/out.txt" 2>&1
)
assert_eq "resume with -p: exit 0" "0" "$?"
assert_contains "resume with -p: final answer shown" "$T/res/out.txt" "NEXT-ANSWER"
if grep -qE 'THIRD-MESSAGE|LATEST-MESSAGE|last 2 of 4 messages' "$T/res/out.txt"; then
	ko "resume with -p: history not printed"
else
	ok "resume with -p: history not printed"
fi
(
	cd "$T/res/proj" || exit 1
	PONY_RESUME_TAIL=2 PONY_HOME="$T/res/conf" \
		PONY_DATA_DIR="$T/res/data" \
		PONY_SESSIONS_DIR="$T/res/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -q -s 123456 \
		--mock-dir "$T/res/mock" -p "continue" > "$T/res/out-q.txt" 2>&1
)
assert_eq "resume history: quiet gives only final answer" "NEXT-ANSWER" "$(cat "$T/res/out-q.txt")"

# --exec runs a shell command and does not create a session
mkdir -p "$T/execbench/proj"
(
	cd "$T/execbench/proj" || exit 1
	PONY_HOME="$T/res/conf" PONY_DATA_DIR="$T/execbench/data" \
		PONY_SESSIONS_DIR="$T/execbench/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --exec 'printf EXEC-OK; exit 7' \
		> "$T/execbench/out.txt" 2>&1
)
_ex_rc=$?
assert_eq "--exec: exit code propagated" "7" "$_ex_rc"
assert_eq "--exec: command output printed" "EXEC-OK" "$(cat "$T/execbench/out.txt")"
if [ -e "$T/execbench/data/sessions" ] && [ -n "$(ls "$T/execbench/data/sessions"/*.output.jsonl 2>/dev/null)" ]; then
	ko "--exec: no session created"
else
	ok "--exec: no session created"
fi

# --no-session-output runs the agent without creating or modifying a session file
mkdir -p "$T/nosession/proj"
(
	cd "$T/nosession/proj" || exit 1
	PONY_HOME="$T/res/conf" PONY_DATA_DIR="$T/nosession/data" \
		PONY_SESSIONS_DIR="$T/nosession/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --no-session-output \
		--mock-dir "$T/res/mock" -p "ephemeral prompt" \
		> "$T/nosession/out.txt" 2>&1
)
assert_eq "--no-session-output: exit 0" "0" "$?"
assert_contains "--no-session-output: answer printed" "$T/nosession/out.txt" "NEXT-ANSWER"
if [ -e "$T/nosession/data/sessions" ] && [ -n "$(ls "$T/nosession/data/sessions"/*.output.jsonl 2>/dev/null)" ]; then
	ko "--no-session-output: no session file created"
else
	ok "--no-session-output: no session file created"
fi
_before_ns=$(sha256sum "$T/res/data/sessions/123456.output.jsonl" | awk '{print $1}')
(
	cd "$T/res/proj" || exit 1
	PONY_HOME="$T/res/conf" PONY_DATA_DIR="$T/res/data" \
		PONY_SESSIONS_DIR="$T/res/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -no -s 123456 \
		--mock-dir "$T/res/mock" -p "ephemeral resume" \
		> "$T/nosession/out-s.txt" 2>&1
)
_after_ns=$(sha256sum "$T/res/data/sessions/123456.output.jsonl" | awk '{print $1}')
if [ "$_before_ns" = "$_after_ns" ]; then
	ok "--no-session-output -s: existing session unchanged"
else
	ko "--no-session-output -s: existing session unchanged"
fi

# ---------------------------------------------------------------------------
section "e2e: -p stdin, --send, /send and --no-session-input"

mkdir -p "$T/send/conf" "$T/send/data/sessions" "$T/send/proj" "$T/send/tmp" "$T/send/mock"
cp "$T/res/conf/pony.conf" "$T/send/conf/pony.conf"
cp "$T/res/mock/001.sse" "$T/send/mock/001.sse"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T09:00:00Z","title":"send"}' '{"role":"user","content":"hi"}' > "$T/send/data/sessions/abc123.output.jsonl"
(
	cd "$T/send/proj" || exit 1
	PONY_HOME="$T/send/conf" PONY_DATA_DIR="$T/send/data" PONY_SESSIONS_DIR="$T/send/data/sessions" \
		TMPDIR="$T/send/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" --prompt - < /dev/null > "$T/send/empty.txt" 2>&1
)
assert_eq "-p stdin: empty stdin fails cleanly" "1" "$?"
assert_contains "-p stdin: reports empty prompt" "$T/send/empty.txt" "no prompt: empty stdin"
(
	cd "$T/send/proj" || exit 1
	export PONY_HOME="$T/send/conf" PONY_DATA_DIR="$T/send/data2" \
		PONY_SESSIONS_DIR="$T/send/data2/sessions" TMPDIR="$T/send/tmp"
	printf 'prompt from stdin' | $PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/send/mock" -p -
) > "$T/send/stdin.txt" 2>&1
assert_eq "-p stdin: prompt read from stdin exits 0" "0" "$?"
assert_contains "-p stdin: answer printed" "$T/send/stdin.txt" "NEXT-ANSWER"
_stdin_sess=$(ls "$T"/send/data2/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains "-p stdin: stdin prompt stored as title" "$_stdin_sess" '"title":"prompt from stdin"'
(
	cd "$T/send/proj" || exit 1
	export PONY_HOME="$T/send/conf" PONY_DATA_DIR="$T/send/data" \
		PONY_SESSIONS_DIR="$T/send/data/sessions" TMPDIR="$T/send/tmp"
	printf '{"event":"signal.int"}\n' | $PN_SH "$PN_TEST_SRC/bin/pony" --send abc123
) > "$T/send/send-cli.txt" 2>&1
assert_eq "--send stdin: exits 0" "0" "$?"
assert_contains "--send stdin: event appended to input log" "$T/send/data/sessions/abc123.input.jsonl" '"event":"signal.int"'
(
	cd "$T/send/proj" || exit 1
	PONY_HOME="$T/send/conf" PONY_DATA_DIR="$T/send/data" PONY_SESSIONS_DIR="$T/send/data/sessions" \
		TMPDIR="$T/send/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" --send 1 '{"event":"signal.cont"}'
) > "$T/send/send-idx.txt" 2>&1
assert_eq "--send index: exits 0" "0" "$?"
assert_contains "--send index: event appended to input log" "$T/send/data/sessions/abc123.input.jsonl" '"event":"signal.cont"'
(
	cd "$T/send/proj" || exit 1
	PONY_HOME="$T/send/conf" PONY_DATA_DIR="$T/send/data" PONY_SESSIONS_DIR="$T/send/data/sessions" \
		TMPDIR="$T/send/tmp" PONY_SESSION=abc123 \
		PONY_OUTPUT_FILE="$T/send/data/sessions/abc123.output.jsonl" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --send self '{"event":"message.created","data":"SELF-CHILD"}'
) > "$T/send/send-self.txt" 2>&1
assert_eq "--send self: exits 0" "0" "$?"
assert_contains_fixed "--send self: resolves inherited session and injects from" \
	"$T/send/data/sessions/abc123.input.jsonl" \
	'{"from":"abc123","event":"message.created","data":"SELF-CHILD"}'
(
	cd "$T/send/proj" || exit 1
	PONY_HOME="$T/send/conf" PONY_DATA_DIR="$T/send/data3" PONY_SESSIONS_DIR="$T/send/data3/sessions" \
		TMPDIR="$T/send/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" --no-session-input --mock-dir "$T/send/mock" -p "no input" > "$T/send/noin.txt" 2>&1
)
assert_eq "--no-session-input: exits 0" "0" "$?"
_noin_sess=$(ls "$T"/send/data3/sessions/*.output.jsonl 2>/dev/null | head -1)
if [ -n "$_noin_sess" ] && [ ! -e "${_noin_sess%.output.jsonl}.input.jsonl" ]; then
	ok "--no-session-input: input file not created"
else
	ko "--no-session-input: input file not created"
fi
(
	cd "$T/send/proj" || exit 1
	PONY_HOME="$T/send/conf" PONY_DATA_DIR="$T/send/data" PONY_SESSIONS_DIR="$T/send/data/sessions" \
		TMPDIR="$T/send/tmp" $PN_SH "$PN_TEST_SRC/bin/pony" --no-session-input \
		--exec 'printf "INP=[%s]\n" "${PONY_INPUT_FILE:-}"'
) > "$T/send/noin-env.txt" 2>&1
assert_contains_fixed "--no-session-input: PONY_INPUT_FILE empty" "$T/send/noin-env.txt" "INP=[]"

# ---------------------------------------------------------------------------
section "unit+e2e: /refresh and --follow"

mkdir -p "$T/unit-tmp/rfsess"
cat > "$T/unit-tmp/refresh-test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/unit-tmp"
export PN_AWK PN_CACHE
. "$PN_TEST_SRC/lib/session.sh"
compact_reset() { :; }
PONY_SESSIONS_DIR="$T/unit-tmp/rfsess"
PN_SESSION_NAME=777777
PN_SESSION_FILE="\$PONY_SESSIONS_DIR/777777.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"rf"}' > "\$PN_SESSION_FILE"
tail -n +2 "\$PN_SESSION_FILE" > "\$PN_CACHE/messages.jsonl"
printf '%s\n' '{"role":"user","content":"REMOTE-NEW-MSG"}' >> "\$PN_SESSION_FILE"
session_refresh
printf 'N=%s\n' "\$(msg_count)"
EOF
$PN_SH "$T/unit-tmp/refresh-test.sh" > "$T/unit-tmp/refresh-test.out" 2>&1
assert_contains "refresh: shows new message from disk" "$T/unit-tmp/refresh-test.out" "REMOTE-NEW-MSG"
assert_contains_fixed "refresh: reports added count" "$T/unit-tmp/refresh-test.out" "[refreshed] 777777"
assert_eq "refresh: marker has no leading blank line or indent" "[refreshed] 777777 (+1 new, 1 msgs)" "$(head -n 1 "$T/unit-tmp/refresh-test.out")"
assert_contains "refresh: local state updated" "$T/unit-tmp/refresh-test.out" "N=1"

mkdir -p "$T/follow/conf" "$T/follow/data/sessions" "$T/follow/proj"
cat > "$T/follow/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/follow/proj"'","created":"2026-01-01T00:00:00Z","title":"follow"}' \
	'{"role":"user","content":"INITIAL-FOLLOW"}' > "$T/follow/data/sessions/555555.output.jsonl"
(
	cd "$T/follow/proj" || exit 1
	PONY_FOLLOW_INTERVAL=0.05 PONY_HOME="$T/follow/conf" \
		PONY_DATA_DIR="$T/follow/data" \
		PONY_SESSIONS_DIR="$T/follow/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --follow 555555 \
		> "$T/follow/out.txt" 2>&1
) &
_follow_pid=$!
_i=0
while [ "$_i" -lt 100 ]; do
	grep -q 'INITIAL-FOLLOW' "$T/follow/out.txt" 2>/dev/null && break
	sleep 0.05
	_i=$((_i + 1))
done
if grep -q 'INITIAL-FOLLOW' "$T/follow/out.txt" 2>/dev/null; then
	ok "follow: initial recent history shown"
else
	ko "follow: initial recent history shown"
fi
printf '%s\n' '{"role":"assistant","content":"REMOTE-FOLLOW-MSG"}' >> "$T/follow/data/sessions/555555.output.jsonl"
_i=0
while [ "$_i" -lt 100 ]; do
	grep -q 'REMOTE-FOLLOW-MSG' "$T/follow/out.txt" 2>/dev/null && break
	sleep 0.05
	_i=$((_i + 1))
done
if grep -q 'REMOTE-FOLLOW-MSG' "$T/follow/out.txt" 2>/dev/null; then
	ok "follow: appended message printed"
else
	ko "follow: appended message printed"
fi
kill "$_follow_pid" 2>/dev/null
wait "$_follow_pid" 2>/dev/null
# -f latest (short flag + latest alias, like -s latest)
(
	cd "$T/follow/proj" || exit 1
	PONY_FOLLOW_INTERVAL=0.05 PONY_HOME="$T/follow/conf" \
		PONY_DATA_DIR="$T/follow/data" \
		PONY_SESSIONS_DIR="$T/follow/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -f latest \
		> "$T/follow/out-latest.txt" 2>&1
) &
_follow_latest_pid=$!
_i=0
while [ "$_i" -lt 100 ]; do
	grep -q 'REMOTE-FOLLOW-MSG' "$T/follow/out-latest.txt" 2>/dev/null && break
	sleep 0.05
	_i=$((_i + 1))
done
if grep -q 'REMOTE-FOLLOW-MSG' "$T/follow/out-latest.txt" 2>/dev/null; then
	ok "follow: -f latest shows latest session"
else
	ko "follow: -f latest shows latest session"
fi
kill "$_follow_latest_pid" 2>/dev/null
wait "$_follow_latest_pid" 2>/dev/null

# rewrite/compaction while following must not duplicate messages locally
mkdir -p "$T/follow-unit/tmp" "$T/follow-unit/sessions"
cat > "$T/follow-unit/rewrite.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/follow-unit/tmp"
PONY_SESSIONS_DIR="$T/follow-unit/sessions"
PN_SESSION_NAME=666666
PN_SESSION_FILE="$PONY_SESSIONS_DIR/666666.output.jsonl"
export PN_AWK PN_CACHE PONY_SESSIONS_DIR
. "$PN_TEST_SRC/lib/session.sh"
compact_reset() { :; }
PONY_QUIET=1
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"rw"}' > "$PN_SESSION_FILE"
printf '%s\n' '{"role":"user","content":"one"}' '{"role":"assistant","content":"two"}' >> "$PN_SESSION_FILE"
tail -n +2 "$PN_SESSION_FILE" > "$PN_CACHE/messages.jsonl"
_fu_n=0
sleep() {
	if [ "$_fu_n" = 0 ]; then
		_fu_n=1
		printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"rw"}' '{"role":"user","content":"compacted"}' > "$PN_SESSION_FILE"
	else
		PN_INTERRUPTED=1
	fi
}
session_follow
printf 'FOLLOW_N=%s\n' "$(msg_count)"
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/follow-unit/rewrite.sh" > "$T/follow-unit/out.txt" 2>&1
assert_contains_fixed "follow: rewritten session reloaded without duplicates" "$T/follow-unit/out.txt" "FOLLOW_N=1"

mkdir -p "$T/slist/conf" "$T/slist/data/sessions" "$T/slist/proj" "$T/slist/fakehome"
cat > "$T/slist/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/slist/fakehome/proj"'","created":"2026-01-02T03:04:05Z","title":"second"}' \
	'{"role":"user","content":"q1"}' \
	'{"role":"assistant","content":"a1"}' > "$T/slist/data/sessions/aaa111.output.jsonl"
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"first"}' \
	'{"role":"user","content":"q0"}' > "$T/slist/data/sessions/bbb222.output.jsonl"
TZ=UTC touch -t 202601010000 "$T/slist/data/sessions/bbb222.output.jsonl"
TZ=UTC touch -t 202601020000 "$T/slist/data/sessions/aaa111.output.jsonl"
(
	cd "$T/slist/proj" || exit 1
	HOME="$T/slist/fakehome" PONY_HOME="$T/slist/conf" \
		PONY_DATA_DIR="$T/slist/data" \
		PONY_SESSIONS_DIR="$T/slist/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --list-sessions-all
) > "$T/slist/list.txt" 2>&1
assert_contains_fixed "session list: index | id | title(15) | created | updated | msg_count | dir" \
	"$T/slist/list.txt" "1 | aaa111 | $(printf '%-15s' second) | 2026-01-02 03:04 | 2026-01-02 00:00 | 2 | ~/proj"
assert_contains_fixed "session list: second line with updated timestamp" \
	"$T/slist/list.txt" "2 | bbb222 | $(printf '%-15s' first) | 2026-01-01 00:00 | 2026-01-01 00:00 | 1 | /tmp"
if grep -q 'msgs' "$T/slist/list.txt"; then
	ko "session list: no insignificant 'msgs' suffix"
else
	ok "session list: no insignificant 'msgs' suffix"
fi
(
	cd "$T/slist/proj" || exit 1
	HOME="$T/slist/fakehome" PONY_HOME="$T/slist/conf" \
		PONY_DATA_DIR="$T/slist/data" \
		PONY_SESSIONS_DIR="$T/slist/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --title 2 "By Index" \
		> "$T/slist/rename.txt" 2>&1
)
assert_contains "session list: -s 2 targets second (oldest) session" \
	"$T/slist/data/sessions/bbb222.output.jsonl" '"title":"By Index"'
# resume switches to the launch directory from meta.cwd
mkdir -p "$T/slist/launch" "$T/slist/run" "$T/slist/mock"
cat > "$T/slist/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"","tool_calls":[{"index":0,"id":"cp","function":{"name":"exec","arguments":"{\"command\":\"pwd\"}"}}]},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/slist/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"PWD-DONE"},"finish_reason":"stop"}]}
data: [DONE]
SSE
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/slist/launch"'","created":"2026-01-03T00:00:00Z","title":"launch dir"}' \
	'{"role":"user","content":"old"}' > "$T/slist/data/sessions/ccc333.output.jsonl"
(
	cd "$T/slist/run" || exit 1
	HOME="$T/slist/fakehome" PONY_HOME="$T/slist/conf" \
		PONY_DATA_DIR="$T/slist/data" \
		PONY_SESSIONS_DIR="$T/slist/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -s ccc333 \
		--mock-dir "$T/slist/mock" -p "where am i" \
		> "$T/slist/chdir.txt" 2>&1
)
assert_contains_fixed "resume: switches to session launch directory" \
	"$T/slist/data/sessions/ccc333.output.jsonl" "\"content\":\"$T/slist/launch"
TZ=UTC touch -t 202601010000 "$T/slist/data/sessions/bbb222.output.jsonl"
TZ=UTC touch -t 202601020000 "$T/slist/data/sessions/aaa111.output.jsonl"
TZ=UTC touch -t 202601030000 "$T/slist/data/sessions/ccc333.output.jsonl"

# /ls / --list-sessions show only sessions started in the current directory;
# /lsa / --list-sessions-all show every session (same global indices)
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/slist/proj"'","created":"2026-01-04T00:00:00Z","title":"here"}' \
	'{"role":"user","content":"current dir"}' > "$T/slist/data/sessions/ddd444.output.jsonl"
TZ=UTC touch -t 202601040000 "$T/slist/data/sessions/ddd444.output.jsonl"
(
	cd "$T/slist/proj" || exit 1
	HOME="$T/slist/fakehome" PONY_HOME="$T/slist/conf" \
		PONY_DATA_DIR="$T/slist/data" \
		PONY_SESSIONS_DIR="$T/slist/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --list-sessions
) > "$T/slist/list-cwd.txt" 2>&1
assert_contains_fixed "list-sessions: only current-directory sessions" \
	"$T/slist/list-cwd.txt" "1 | ddd444 | $(printf '%-15s' here) | 2026-01-04 00:00 | 2026-01-04 00:00 | 1 | $T/slist/proj"
if grep -qE 'aaa111|bbb222|ccc333' "$T/slist/list-cwd.txt"; then
	ko "list-sessions: hides other directories"
else
	ok "list-sessions: hides other directories"
fi
(
	cd "$T/slist/proj" || exit 1
	HOME="$T/slist/fakehome" PONY_HOME="$T/slist/conf" \
		PONY_DATA_DIR="$T/slist/data" \
		PONY_SESSIONS_DIR="$T/slist/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --list-sessions-all
) > "$T/slist/list-all.txt" 2>&1
assert_contains_fixed "list-sessions-all: keeps global index for current-dir session" \
	"$T/slist/list-all.txt" "1 | ddd444 | $(printf '%-15s' here) | 2026-01-04 00:00 | 2026-01-04 00:00 | 1 | $T/slist/proj"
assert_contains_fixed "list-sessions-all: includes sessions from other dirs" \
	"$T/slist/list-all.txt" "3 | aaa111 | $(printf '%-15s' second) | 2026-01-02 03:04 | 2026-01-02 00:00 | 2 | ~/proj"
(
	cd "$T/slist/proj" || exit 1
	HOME="$T/slist/fakehome" PONY_HOME="$T/slist/conf" \
		PONY_DATA_DIR="$T/slist/data" \
		PONY_SESSIONS_DIR="$T/slist/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -ls
) > "$T/slist/list-l.txt" 2>&1
assert_contains_fixed "-ls: lists current-directory sessions" \
	"$T/slist/list-l.txt" "1 | ddd444 | $(printf '%-15s' here) | 2026-01-04 00:00 | 2026-01-04 00:00 | 1 | $T/slist/proj"
(
	cd "$T/slist/proj" || exit 1
	HOME="$T/slist/fakehome" PONY_HOME="$T/slist/conf" \
		PONY_DATA_DIR="$T/slist/data" \
		PONY_SESSIONS_DIR="$T/slist/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -lsa
) > "$T/slist/list-la.txt" 2>&1
assert_contains_fixed "-lsa: lists all sessions" \
	"$T/slist/list-la.txt" "3 | aaa111 | $(printf '%-15s' second) | 2026-01-02 03:04 | 2026-01-02 00:00 | 2 | ~/proj"

# ---------------------------------------------------------------------------
section "e2e: raw provider stream (--raw)"

mkdir -p "$T/raw/conf" "$T/raw/data/sessions" "$T/raw/mock" "$T/raw/proj"
cat > "$T/raw/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="always"
PONY_SKILLS="off"
EOF
cat > "$T/raw/mock/001.sse" <<'SSE'
data: {"id":"raw-1","choices":[{"index":0,"delta":{"role":"assistant","content":"RAW-ANSWER"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
raw_run() {
	(
		cd "$T/raw/proj" || exit 1
		PONY_HOME="$T/raw/conf" PONY_DATA_DIR="$T/raw/data" \
			PONY_SESSIONS_DIR="$T/raw/data/sessions" \
			$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/raw/mock" "$@"
	)
}
raw_run --raw -p "raw test" > "$T/raw/out.txt" 2> "$T/raw/err.txt"
assert_eq "raw: exit 0" "0" "$?"
if cmp -s "$T/raw/mock/001.sse" "$T/raw/out.txt"; then
	ok "raw: stdout is verbatim provider stream"
else
	ko "raw: stdout is verbatim provider stream"
fi
if grep -qE 'iter |— .* ms|[0-9]+ ms' "$T/raw/out.txt"; then
	ko "raw: no parsed stats/notes in output"
else
	ok "raw: no parsed stats/notes in output"
fi
_raw_esc=$(printf '\033')
if grep -qF "$_raw_esc" "$T/raw/out.txt"; then
	ko "raw: no ANSI colors"
else
	ok "raw: no ANSI colors"
fi
rm -rf "$T/raw/data/sessions"/*
PONY_RAW=1 raw_run -p "raw env" > "$T/raw/out-env.txt" 2>&1
if cmp -s "$T/raw/mock/001.sse" "$T/raw/out-env.txt"; then
	ok "raw: PONY_RAW=1 enables raw output"
else
	ko "raw: PONY_RAW=1 enables raw output"
fi

# ---------------------------------------------------------------------------
section "unit+e2e: model parameters and variants (opencode-style)"

mkdir -p "$T/vunit"
cat > "$T/vunit/variant-unit.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/vunit"
PONY_MODEL_CONTEXT=0 PONY_MODEL_OUTPUT=0 PONY_REQUEST_TIMEOUT=0
PONY_MODEL=m PONY_PROVIDER=p
export PN_AWK PN_CACHE
. "$PN_TEST_SRC/lib/llm.sh"
. "$PN_TEST_SRC/lib/registry.sh"
provider_register p openai "http://x.invalid/v1" "K" 0
model_register m p "wire-m" 1000 100
model_settings m '{"temperature":0.2,"reasoningEffort":"medium"}'
model_body m '{"store":false}'
model_variant m deep '{"reasoningEffort":"high","temperature":0.5}'
model_variant m fast '{"reasoningEffort":"low","thinking":{"type":"enabled","budgetTokens":2048}}'
model_variant_body m deep '{"extra":true}'
model_register n p "wire-n" 1000 100
model_settings n '{"temperature":0.7,"topP":0.9,"minP":0.1,"seed":42,"maxTokens":2048,"maxCompletionTokens":4096,"textVerbosity":"low"}'
model_register a p "wire-a" 1000 100
model_settings a '{"maxCompletionTokens":1234,"top_p":0.8}'
model_register e p "wire-e" 1000 100
model_variant_effort e
printf 'ids=%s\n' "\$(model_variant_ids m | tr '\n' ',')"
printf 'eids=%s\n' "\$(model_variant_ids e | tr '\n' ',')"
PONY_VARIANT=""
model_params_write "\$PN_CACHE/p0.json"
printf 'default=%s\n' "\$(cat "\$PN_CACHE/p0.json")"
PONY_VARIANT=deep
model_params_write "\$PN_CACHE/p1.json"
printf 'deep=%s\n' "\$(cat "\$PN_CACHE/p1.json")"
PONY_VARIANT=fast
model_params_write "\$PN_CACHE/p2.json"
printf 'fast=%s\n' "\$(cat "\$PN_CACHE/p2.json")"
config_switch_variant 1; printf 'idx1=%s\n' "\$PONY_VARIANT"
config_switch_variant 2; printf 'idx2=%s\n' "\$PONY_VARIANT"
config_switch_variant off; printf 'off=[%s]\n' "\$PONY_VARIANT"
config_cycle_variant; printf 'cyc1=%s\n' "\$PONY_VARIANT"
config_cycle_variant; printf 'cyc2=%s\n' "\$PONY_VARIANT"
config_cycle_variant; printf 'cyc3=%s\n' "\$PONY_VARIANT"
PONY_MODEL=n
model_params_write "\$PN_CACHE/n.json"
printf 'n=%s\n' "\$(cat "\$PN_CACHE/n.json")"
PONY_MODEL=a
PN_PROVIDER_KIND=anthropic
model_params_write "\$PN_CACHE/a.json"
printf 'a=%s\n' "\$(cat "\$PN_CACHE/a.json")"
PONY_MODEL=e
PN_PROVIDER_KIND=openai
PONY_VARIANT=xhigh
model_params_write "\$PN_CACHE/e.json"
printf 'e=%s\n' "\$(cat "\$PN_CACHE/e.json")"
EOF
$PN_SH "$T/vunit/variant-unit.sh" > "$T/vunit/variant-unit.out" 2>&1
assert_contains_fixed "variant: ids sorted" "$T/vunit/variant-unit.out" "ids=deep,fast,"
assert_contains_fixed "variant: model settings mapped (reasoningEffort -> reasoning_effort)" \
	"$T/vunit/variant-unit.out" '"temperature":0.2,"reasoning_effort":"medium","store":false'
assert_contains_fixed "variant: variant overrides model and merges body" \
	"$T/vunit/variant-unit.out" '"temperature":0.5,"reasoning_effort":"high","store":false,"extra":true'
assert_contains_fixed "variant: thinking.budgetTokens -> budget_tokens" \
	"$T/vunit/variant-unit.out" '"thinking":{"type":"enabled","budget_tokens":2048}'
assert_contains_fixed "variant: switch by index 1" "$T/vunit/variant-unit.out" "idx1=deep"
assert_contains_fixed "variant: switch by index 2" "$T/vunit/variant-unit.out" "idx2=fast"
assert_contains_fixed "variant: off resets" "$T/vunit/variant-unit.out" "off=[]"
assert_contains_fixed "variant: cycle wraps 1" "$T/vunit/variant-unit.out" "cyc1=deep"
assert_contains_fixed "variant: cycle wraps 2" "$T/vunit/variant-unit.out" "cyc2=fast"
assert_contains_fixed "variant: cycle wraps 3" "$T/vunit/variant-unit.out" "cyc3=deep"
assert_contains_fixed "params: temperature/top_p/min_p/seed/textVerbosity mapped" \
	"$T/vunit/variant-unit.out" '"temperature":0.7,"top_p":0.9,"min_p":0.1,"seed":42,"max_tokens":2048,"max_completion_tokens":4096,"verbosity":"low"'
assert_contains_fixed "params: anthropic max_completion_tokens -> max_tokens" \
	"$T/vunit/variant-unit.out" 'a={"max_tokens":1234,"top_p":0.8}'
assert_contains_fixed "variant: effort variants ordered low..off" \
	"$T/vunit/variant-unit.out" "eids=low,medium,high,xhigh,off,"
assert_contains_fixed "variant: xhigh maps to reasoning_effort xhigh" \
	"$T/vunit/variant-unit.out" 'e={"reasoning_effort":"xhigh"}'

mkdir -p "$T/vt/conf" "$T/vt/data/sessions" "$T/vt/mock" "$T/vt/proj" "$T/vt/tmp"
cat > "$T/vt/conf/pony.conf" <<'EOF'
PONY_PROVIDER="m"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
provider_register mp mock "http://127.0.0.1:9/v1/chat/completions" "" 5
model_register m mp "wire-m" 1000 100
model_settings m '{"temperature":0.2,"reasoningEffort":"medium"}'
model_body m '{"store":false}'
model_variant m deep '{"reasoningEffort":"high","temperature":0.5}'
model_variant m fast '{"reasoningEffort":"low"}'
model_variant m high '{"reasoningEffort":"high"}'
model_variant m off '{"reasoningEffort":"none"}'
model_variant_body m deep '{"extra":true}'
EOF
cat > "$T/vt/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"VOK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
mkdir -p "$T/vt/mock-high"
cat > "$T/vt/mock-high/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"HREASON "},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"content":"HANSWER"},"finish_reason":"stop"}]}
data: [DONE]
SSE
vt_run() {
	(
		cd "$T/vt/proj" || exit 1
		PONY_HOME="$T/vt/conf" PONY_DATA_DIR="$T/vt/data" \
			PONY_SESSIONS_DIR="$T/vt/data/sessions" \
			TMPDIR="$T/vt/tmp" PONY_KEEP_TMP=1 \
			$PN_SH "$PN_TEST_SRC/bin/pony" "$@"
	)
}
vt_run --list-variants > "$T/vt/lv.txt" 2>&1
assert_contains_fixed "variant: --list-variants shows sorted variants" "$T/vt/lv.txt" "1 | high"
assert_contains_fixed "variant: --list-variants second entry" "$T/vt/lv.txt" "2 | off"
assert_contains_fixed "variant: --list-variants third entry" "$T/vt/lv.txt" "3 | deep"
assert_contains_fixed "variant: --list-variants fourth entry" "$T/vt/lv.txt" "4 | fast"
rm -rf "${T:?}"/vt/conf/cache/*
vt_run -m 'm#deep' --mock-dir "$T/vt/mock" -p hi > "$T/vt/deep.txt" 2>&1
_reqv=$(ls -t "$T"/vt/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "variant: model#variant sends merged params" "$_reqv" \
	'"temperature":0.5,"reasoning_effort":"high","store":false,"extra":true'
assert_contains_fixed "variant: model#variant wire id preserved" "$_reqv" '"model":"wire-m"'
rm -rf "${T:?}"/vt/conf/cache/*
PONY_VARIANT=fast vt_run --mock-dir "$T/vt/mock" -p hi > "$T/vt/env.txt" 2>&1 || true
_reqenv=$(ls -t "$T"/vt/conf/cache/*/req.json 2>/dev/null | head -1)
if [ -n "$_reqenv" ]; then
	assert_contains_fixed "variant: PONY_VARIANT env selects variant" "$_reqenv" '"reasoning_effort":"low"'
else
	ko "variant: PONY_VARIANT env selects variant"
fi
rm -rf "${T:?}"/vt/conf/cache/*
vt_run --variant nope --mock-dir "$T/vt/mock" -p hi > "$T/vt/bad.txt" 2>&1
assert_contains_fixed "variant: unknown variant is rejected" "$T/vt/bad.txt" "unknown variant: nope"
vt_reset_sess() {
	printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mp","cwd":"'"$T/vt/proj"'","created":"2026-01-01T00:00:00Z","title":"sess01","variant":"deep"}' '{"role":"user","content":"old"}' > "$T/vt/data/sessions/sess01.output.jsonl"
	rm -rf "${T:?}"/vt/conf/cache/*
}
vt_reset_sess
vt_run -s sess01 --variant off --mock-dir "$T/vt/mock" -p hi > "$T/vt/res-off.txt" 2>&1
_reqoff=$(ls -t "$T"/vt/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "variant: CLI --variant overrides resumed session variant" "$_reqoff" '"reasoning_effort":"none"'
vt_reset_sess
vt_run -q -s sess01 --variant fast --mock-dir "$T/vt/mock" -p hi > "$T/vt/res-q.txt" 2>&1
_reqq=$(ls -t "$T"/vt/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "variant: -q applies CLI variant after resume" "$_reqq" '"reasoning_effort":"low"'
assert_contains_fixed "variant: -q output has no live labels" "$T/vt/res-q.txt" "VOK"
if grep -qE '\[content\]|\[reasoning\]|\[bwt\]|\[end\]' "$T/vt/res-q.txt"; then
	ko "variant: -q output has no markers/stats"
else
	ok "variant: -q output has no markers/stats"
fi
vt_reset_sess
vt_run -s sess01 -b "side" --variant off --mock-dir "$T/vt/mock" > "$T/vt/res-btw.txt" 2>&1
_reqb=$(ls -t "$T"/vt/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "variant: btw applies CLI variant after resume" "$_reqb" '"reasoning_effort":"none"'
vt_reset_sess
vt_run -s sess01 -b "high" --variant high --mock-dir "$T/vt/mock-high" > "$T/vt/res-high.txt" 2>&1
_reqh=$(ls -t "$T"/vt/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "variant: high sends reasoning_effort high after resume" "$_reqh" '"reasoning_effort":"high"'
assert_contains_fixed "variant: high btw renders reasoning label" "$T/vt/res-high.txt" "[reasoning] HREASON"
assert_contains_fixed "variant: high btw renders content label" "$T/vt/res-high.txt" "[content] HANSWER"
vt_reset_sess
vt_run -s sess01 -m 'm#fast' --mock-dir "$T/vt/mock" -p hi > "$T/vt/res-m.txt" 2>&1
_reqm=$(ls -t "$T"/vt/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "variant: CLI model#variant overrides resumed session" "$_reqm" '"reasoning_effort":"low"'
vt_reset_sess
vt_run -q -s sess01 --variant nope --mock-dir "$T/vt/mock" -p hi > "$T/vt/res-bad.txt" 2>&1
assert_contains_fixed "variant: unknown variant rejected with -q resume" "$T/vt/res-bad.txt" "unknown variant: nope"
rm -rf "${T:?}"/vt/conf/cache/*

# ---------------------------------------------------------------------------
section "e2e: session deletion (--rm, /rm)"

mkdir -p "$T/del/conf" "$T/del/data/sessions" "$T/del/proj"
cat > "$T/del/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
for _dn in aaa111 bbb222 ccc333; do
	printf '%s\n' \
		'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/del/proj"'","created":"2026-01-01T00:00:00Z","title":"'"$_dn"'"}' \
		'{"role":"user","content":"hi"}' > "$T/del/data/sessions/$_dn.output.jsonl"
done
mkdir -p "$T/del/data/bg/bg_del1" "$T/del/data/bg/bg_keep" "$T/del/data/exports"
printf '%s' "$T/del/data/sessions/bbb222.output.jsonl" > "$T/del/data/bg/bg_del1/session_file"
printf '0\n' > "$T/del/data/bg/bg_del1/rc"
printf '%s' "$T/del/data/sessions/aaa111.output.jsonl" > "$T/del/data/bg/bg_keep/session_file"
printf '0\n' > "$T/del/data/bg/bg_keep/rc"
: > "$T/del/data/sessions/bbb222.input.jsonl"
: > "$T/del/data/sessions/bbb222.output.jsonl.meta.abc123"
: > "$T/del/data/sessions/bbb222.input.jsonl.tmp"
printf "PN_SESSION_NAME='bbb222'\nPN_TOTAL_ITER='3'\n" > "$T/del/data/sessions/bbb222.state"
printf "PN_SESSION_NAME='aaa111'\nPN_TOTAL_ITER='1'\n" > "$T/del/data/sessions/aaa111.state"
printf "PN_SESSION_NAME='ccc333'\nPN_TOTAL_ITER='9'\n" > "$T/del/data/sessions/ccc333.state"
: > "$T/del/data/sessions/bbb222.input.jsonl.state"
: > "$T/del/data/exports/bbb222.json"
TZ=UTC touch -t 202601010000 "$T/del/data/sessions/aaa111.output.jsonl"
TZ=UTC touch -t 202601020000 "$T/del/data/sessions/bbb222.output.jsonl"
TZ=UTC touch -t 202601030000 "$T/del/data/sessions/ccc333.output.jsonl"
del_run() {
	(
		cd "$T/del/proj" || exit 1
		PONY_HOME="$T/del/conf" PONY_DATA_DIR="$T/del/data" \
			PONY_SESSIONS_DIR="$T/del/data/sessions" \
			$PN_SH "$PN_TEST_SRC/bin/pony" "$@"
	)
}
del_run --state aaa111 > "$T/del/state-id.txt" 2>&1
_ssrc_rc=$?
assert_eq "--state id: exit 0" "0" "$_ssrc_rc"
assert_contains_fixed "--state id: prints session state" "$T/del/state-id.txt" "PN_SESSION_NAME='aaa111'"
del_run -st aaa111 > "$T/del/state-alias.txt" 2>&1
assert_contains_fixed "-st: alias prints session state" "$T/del/state-alias.txt" "PN_SESSION_NAME='aaa111'"
if [ "$(del_run --state 2 2>/dev/null)" = "$(cat "$T/del/data/sessions/bbb222.state")" ]; then
	ok "--state index: prints selected session state"
else
	ko "--state index: prints selected session state"
fi
del_run --state latest > "$T/del/state-latest.txt" 2>&1
assert_contains_fixed "--state latest: prints newest state" "$T/del/state-latest.txt" "PN_SESSION_NAME='ccc333'"
del_run --state nope > "$T/del/state-missing.txt" 2>&1
_state_rc=$?
if [ "$_state_rc" -ne 0 ] && grep -q 'session not found: nope' "$T/del/state-missing.txt"; then
	ok "--state: missing session fails cleanly"
else
	ko "--state: missing session fails cleanly"
fi
del_run --rm bbb222 > "$T/del/out1.txt" 2>&1
assert_eq "delete: exit 0" "0" "$?"
assert_contains_fixed "delete: reports deleted session" "$T/del/out1.txt" "deleted session: bbb222"
if [ ! -e "$T/del/data/sessions/bbb222.output.jsonl" ]; then
	ok "delete: exact id file removed"
else
	ko "delete: exact id file removed"
fi
if [ ! -e "$T/del/data/sessions/bbb222.input.jsonl" ] && \
	[ ! -e "$T/del/data/sessions/bbb222.output.jsonl.meta.abc123" ] && \
	[ ! -e "$T/del/data/sessions/bbb222.input.jsonl.tmp" ] && \
	[ ! -e "$T/del/data/sessions/bbb222.state" ] && \
	[ ! -e "$T/del/data/sessions/bbb222.input.jsonl.state" ] && \
	[ ! -e "$T/del/data/exports/bbb222.json" ]; then
	ok "delete: session in/out/state/temp/export files removed"
else
	ko "delete: session in/out/pid/temp/export files removed"
fi
if [ ! -e "$T/del/data/bg/bg_del1" ] && [ -d "$T/del/data/bg/bg_keep" ]; then
	ok "delete: session background job files removed, other jobs kept"
else
	ko "delete: session background job files removed, other jobs kept"
fi
if [ -f "$T/del/data/sessions/aaa111.output.jsonl" ] && [ -f "$T/del/data/sessions/ccc333.output.jsonl" ]; then
	ok "delete: other sessions kept"
else
	ko "delete: other sessions kept"
fi
del_run --rm 1 > "$T/del/out2.txt" 2>&1
assert_contains_fixed "delete: index selects newest session" "$T/del/out2.txt" "deleted session: ccc333"
del_run --rm aaa111 > "$T/del/out3.txt" 2>&1
assert_contains_fixed "delete: exact id works" "$T/del/out3.txt" "deleted session: aaa111"
del_run --rm aaa > "$T/del/out3b.txt" 2>&1
if [ "$?" -ne 0 ] && grep -q 'session not found: aaa' "$T/del/out3b.txt"; then
	ok "delete: prefix rejected (exact id only)"
else
	ko "delete: prefix rejected (exact id only)"
fi
del_run --rm nope > "$T/del/out4.txt" 2>&1
if [ "$?" -ne 0 ] && grep -q 'session not found: nope' "$T/del/out4.txt"; then
	ok "delete: missing session fails cleanly"
else
	ko "delete: missing session fails cleanly"
fi
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/del/proj"'","created":"2026-01-04T00:00:00Z","title":"latest"}' \
	'{"role":"user","content":"hi"}' > "$T/del/data/sessions/ddd444.output.jsonl"
del_run --rm latest > "$T/del/out5.txt" 2>&1
assert_contains_fixed "delete: latest works" "$T/del/out5.txt" "deleted session: ddd444"
# deleting the active session must not silently create a replacement session
printf '%s\n' \
	'{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/del/proj"'","created":"2026-01-05T00:00:00Z","title":"active"}' \
	'{"role":"user","content":"hi"}' > "$T/del/data/sessions/act111.output.jsonl"
cat > "$T/del/active-test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/session.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/del/tmp-active"
mkdir -p "$PN_CACHE" "$T/del/data/sessions"
PONY_SESSIONS_DIR="$T/del/data/sessions"; PONY_DATA_DIR="$T/del/data"; PONY_HOME="$T/del/conf"
PN_SESSION_FILE="$T/del/data/sessions/act111.output.jsonl"; PN_SESSION_NAME=act111
PN_STATE_FILE="${PN_SESSION_FILE%.output.jsonl}.state"
compact_reset() { :; }
export PN_AWK PN_CACHE PONY_SESSIONS_DIR PONY_DATA_DIR PONY_HOME
session_delete act111 > "$T/del/active-id.txt"
_del=$(cat "$T/del/active-id.txt")
printf 'DEL=[%s] SESS=[%s] FILES=[%s]\n' "$_del" "$PN_SESSION_FILE" \
	"$(ls "$T/del/data/sessions"/*.output.jsonl 2>/dev/null | wc -l | tr -d ' ')"
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/del/active-test.sh" > "$T/del/active-out.txt" 2>&1
assert_contains_fixed "delete: active session_delete reports id" "$T/del/active-out.txt" "DEL=[act111]"
assert_contains_fixed "delete: active delete clears session reference" "$T/del/active-out.txt" "SESS=[]"
assert_contains_fixed "delete: active delete creates no replacement session" "$T/del/active-out.txt" "FILES=[0]"

# ---------------------------------------------------------------------------
section "unit: CLI argument validation (missing values)"

_cli_bin="$PN_TEST_SRC/bin/pony"
_cli_bad=0
for _opt in -m --model -pr --provider -ab --api-base -k --key -s --session \
	-p --prompt \
	-c --conf --mock-dir --max-iter --limit --max-tool-calls --max-tokens-in --max-tokens-out \
	--max-total-iter --max-total-tool-calls --max-total-tokens-in --max-total-tokens-out \
	-md --mode -g --goal -gmr --goal-max-rounds -b --btw \
	--directory -r --rm -st --state --import -vr --variant \
	--exec -sd --send -a --attach; do
	_out=$(PONY_HOME="$T/confhome" $PN_SH "$_cli_bin" "$_opt" 2>&1)
	_rc=$?
	if [ "$_rc" -ne 2 ] || ! printf '%s' "$_out" | grep -q "option requires an argument: $_opt"; then
		_cli_bad=1
		ko "cli: missing argument for $_opt (rc=$_rc, out=$_out)"
	fi
done
[ "$_cli_bad" = 0 ] && ok "cli: all value options reject missing arguments cleanly"
_out=$(PONY_HOME="$T/confhome" $PN_SH "$_cli_bin" --goal-max-rounds 0 2>&1)
_gmrc=$?
if [ "$_gmrc" -eq 2 ] && printf '%s' "$_out" | grep -q 'invalid --goal-max-rounds: 0'; then
	ok "cli: --goal-max-rounds rejects invalid value"
else
	ko "cli: --goal-max-rounds rejects invalid value (rc=$_gmrc, out=$_out)"
fi
_out=$(PONY_HOME="$T/confhome" $PN_SH "$_cli_bin" --rm 2>&1)
if printf '%s' "$_out" | grep -q 'shift'; then
	ko "cli: --rm without id does not crash on shift"
else
	ok "cli: --rm without id does not crash on shift"
fi
_cli_legacy_bad=0
for _old in --max-tokens --delete-session --rm-session --delete -e -l -la -n --ls --list-all-sessions; do
	_out=$(PONY_HOME="$T/confhome" $PN_SH "$_cli_bin" "$_old" 2>&1)
	_rc=$?
	if [ "$_rc" -ne 2 ] || ! printf '%s' "$_out" | grep -q "unknown option: $_old"; then
		_cli_legacy_bad=1
		ko "cli: legacy option removed: $_old (rc=$_rc, out=$_out)"
	fi
done
[ "$_cli_legacy_bad" = 0 ] && ok "cli: legacy aliases rejected"
if PONY_HOME="$T/confhome" $PN_SH "$_cli_bin" --help 2>&1 | grep -qE -- '--max-tokens |--delete-session|/delete'; then
	ko "cli: help removes legacy aliases"
else
	ok "cli: help removes legacy aliases"
fi
_t_bad=0
for _topt in --title -t; do
	for _targs in "" "abc123"; do
		_out=$(PONY_HOME="$T/confhome" $PN_SH "$_cli_bin" $_topt $_targs 2>&1)
		_t_rc=$?
		if [ "$_t_rc" -eq 2 ] && printf '%s' "$_out" | grep -q "requires 2 arguments: $_topt"; then
			:
		else
			ko "cli: $_topt missing arguments fails cleanly ($_targs: rc=$_t_rc out=$_out)"
			_t_bad=1
		fi
	done
done
[ "${_t_bad:-0}" = 0 ] && ok "cli: --title/-t require target and title"
# prompt stdin tests now use explicit '-'


# ---------------------------------------------------------------------------
section "unit: glob, patch, todowrite, secrets, session search/read"

mkdir -p "$T/newt/conf" "$T/newt/data/sessions" "$T/newt/tmp" "$T/newt/proj/src/x" "$T/newt/proj/docs" "$T/newt/proj/.hidden"
printf 'ts-a\n' > "$T/newt/proj/src/x/b.ts"
printf 'tsx\n' > "$T/newt/proj/src/x/c.tsx"
printf 'py\n' > "$T/newt/proj/src/a.py"
printf 'ts2\n' > "$T/newt/proj/src/a.ts"
printf 'MD\n' > "$T/newt/proj/docs/readme.md"
printf 'secret-txt\n' > "$T/newt/proj/.secret.txt"
printf 'visible-txt\n' > "$T/newt/proj/visible.txt"
printf 'alpha\nbeta\ngamma\n' > "$T/newt/proj/pfile.txt"
printf 'del\n' > "$T/newt/proj/del.txt"
printf 'old\n' > "$T/newt/proj/move.txt"
cat > "$T/newt/unit.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/newt/tmp"
PONY_HOME="$T/newt/conf"
PONY_DATA_DIR="$T/newt/data"
PONY_SESSIONS_DIR="$T/newt/data/sessions"
export PN_AWK PN_CACHE PONY_HOME PONY_DATA_DIR PONY_SESSIONS_DIR
. "$PN_TEST_SRC/lib/tools.sh"
. "$PN_TEST_SRC/lib/skills.sh"
. "$PN_TEST_SRC/lib/session.sh"
. "$PN_TEST_SRC/lib/compact.sh"
. "$PN_TEST_SRC/lib/llm.sh"
PN_SESSION_NAME=cur
PN_SESSION_FILE="$PONY_SESSIONS_DIR/cur.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/newt/proj"'","created":"2026-01-01T00:00:00Z","title":"cur"}' > "$PN_SESSION_FILE"
cd "$T/newt/proj" || exit 1
run() { _n=$1; _j=$2; printf '%s' "$_j" > "$PN_CACHE/args.json"; "$_n" "$PN_CACHE/args.json"; }

echo '=== glob'
run tool_glob '{"pattern":"**/*.ts"}'
echo '=== glob-hidden-false'
run tool_glob '{"pattern":"**/*.txt"}'
echo '=== glob-hidden-true'
run tool_glob '{"pattern":"**/*.txt","hidden":true}'
echo '=== glob-limit'
run tool_glob '{"pattern":"**/*.ts","limit":1}'
echo '=== glob-badpath'
run tool_glob '{"pattern":"*","path":"missing-dir"}'; echo "rc=$?"

echo '=== patch'
_pe=$(json_esc < "$T/newt/p.patch")
printf '{"patchText":"%s"}' "$_pe" > "$PN_CACHE/args.json"
tool_patch "$PN_CACHE/args.json"; echo "rc=$?"
tail -n +1 pfile.txt sub/added.txt moved.txt 2>&1
if [ -f del.txt ] || [ -f move.txt ]; then echo 'PATCH-LEFTOVER'; else echo 'PATCH-DELETED-OK'; fi
echo '=== patch-bad'
_bp=$(printf '%s\n' '*** Begin Patch' '*** Update File: pfile.txt' '@@' '-not-there' '+x' '*** End Patch')
_be=$(printf '%s' "$_bp" | json_esc)
printf '{"patchText":"%s"}' "$_be" > "$PN_CACHE/args.json"
tool_patch "$PN_CACHE/args.json"; echo "rc=$?"
echo '=== patch-too-large'
_pe2=$(json_esc < "$T/newt/p.patch")
printf '{"patchText":"%s"}' "$_pe2" > "$PN_CACHE/args.json"
PONY_PATCH_MAX=10 tool_patch "$PN_CACHE/args.json"; echo "rc=$?"

echo '=== todos'
run tool_todowrite '{"todos":[{"content":"first","status":"completed"},{"content":"second","status":"in_progress"}]}'
printf 'meta-todos='; head -n 1 "$PN_SESSION_FILE" | json_get todos; printf '\n'
todos_prompt
: > "$PN_CACHE/todos.json"
todos_load
echo '=== todos-after-load'
todos_prompt
echo '=== todos-bad'
run tool_todowrite '{"todos":[{"content":"x","status":"bogus"}]}'; echo "rc=$?"
run tool_todowrite '{"todos":[]}'

echo '=== secrets'
MY_ENV_SECRET=envval
export MY_ENV_SECRET
run tool_request_secret '{"name":"MY_ENV_SECRET"}'
unset MY_ENV_SECRET
printf 'proj-secret-123\n' > "$PN_CACHE/sec.in"
PONY_SECRET_INPUT="$PN_CACHE/sec.in" run tool_request_secret '{"name":"NEW_SECRET","scope":"project"}'
printf 'NZ='; secrets_find NEW_SECRET; printf '\n'
run tool_exec '{"command":"[ \"$NEW_SECRET\" = \"proj-secret-123\" ] && printf INJECTED"}'
printf '\n'
run tool_exec '{"command":"printf \"%s\" \"$NEW_SECRET\""}'
printf '\n'
run tool_request_secret '{"name":"bad-name"}'; echo "rc=$?"
printf '%s\n' 'WEIRD=***' 'LONG=ABCDEF' > "$(secrets_file_for_scope global)"
printf '%s\n' 'x***y ABCDEF' > "$PN_CACHE/scrub.txt"
secrets_scrub_file "$PN_CACHE/scrub.txt"
printf 'SCRUB=[%s]\n' "$(cat "$PN_CACHE/scrub.txt")"
printf '%s\n' 'SHARED=global-val' 'SECRET_ENV=stale' >> "$(secrets_file_for_scope global)"
printf '%s\n' 'SHARED=proj-val' >> "$(secrets_file_for_scope project)"
printf '%s\n' 'KEEP_ME=keep-val' >> "$(secrets_file_for_scope project)"
secrets_write "$(secrets_file_for_scope project)" NEW_SECRET2 first-val
secrets_write "$(secrets_file_for_scope project)" NEW_SECRET2 second-val
printf 'AFTER_UPDATE_KEEP=[%s] AFTER_UPDATE_NEW=[%s]\n' \
	"$(secrets_find KEEP_ME | cut -f2)" "$(secrets_find NEW_SECRET2 | cut -f2)"
if ls "$T/newt/data/secrets"/*.env.* >/dev/null 2>&1; then echo 'SECRET_TEMP_LEFT=yes'; else echo 'SECRET_TEMP_LEFT=no'; fi
printf 'FIND_SHARED=[%s]\n' "$(secrets_find SHARED | tr '\t' ':')"
SECRET_ENV=current; export SECRET_ENV; unset SHARED
secrets_export_all
printf 'EXP_SHARED=%s EXP_ENV=%s\n' "$SHARED" "$SECRET_ENV"
echo '=== export-file'
session_export "$PN_CACHE/export-out.json" && echo 'EXPORT_FILE=ok' || echo 'EXPORT_FILE=fail'
if ls "$PN_CACHE"/export-out.json.* >/dev/null 2>&1; then echo 'EXPORT_TEMP_LEFT=yes'; else echo 'EXPORT_TEMP_LEFT=no'; fi
echo '=== pony-state'
run tool_pony '{"action":"state"}'

echo '=== session-search-read'
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/newt/proj"'","created":"2026-01-01T00:00:00Z","title":"Searchable"}' '{"role":"user","content":"alpha NEEDLE-WORD"}' '{"role":"assistant","content":"beta NEEDLE-WORD twice"}' > "$PONY_SESSIONS_DIR/s1.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/other","created":"2026-01-01T00:00:00Z","title":"Other"}' '{"role":"user","content":"NEEDLE-WORD other"}' > "$PONY_SESSIONS_DIR/s2.output.jsonl"
run tool_session_search '{"query":"NEEDLE-WORD","scope":"project"}'
echo '--all--'
run tool_session_search '{"query":"NEEDLE-WORD","scope":"all"}'
echo '--list--'
run tool_session_search '{"scope":"all","limit":5}'
echo '--read-around--'
run tool_session_read '{"sessionID":"s1","messageID":2,"direction":"around","limit":3}'
echo '--read-before--'
run tool_session_read '{"sessionID":"s1","messageID":2,"direction":"before","limit":1}'
echo '--read-bad--'
run tool_session_read '{"sessionID":"s1","messageID":99}'; echo "rc=$?"
echo '--read-truncated--'
PONY_SESSION_READ_MAX=12 run tool_session_read '{"sessionID":"s1"}'

echo '--interrupt--'
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/other","created":"2026-01-01T00:00:00Z","title":"Other"}' > "$PONY_SESSIONS_DIR/other.output.jsonl"
cat > "$PN_CACHE/fake-pony" <<'FAKEPONY'
#!/bin/sh
trap 'exit 0' INT
while :; do sleep 0.05; done
FAKEPONY
chmod +x "$PN_CACHE/fake-pony"
env --default-signal=INT "$PN_CACHE/fake-pony" &
_spid=$!
printf "PN_SESSION_PID='%s'\n" "$_spid" > "$PONY_SESSIONS_DIR/other.state"
run tool_session_interrupt '{"sessionID":"other"}'
_i=0
while kill -0 "$_spid" 2>/dev/null && [ "$_i" -lt 50 ]; do sleep 0.05; _i=$((_i + 1)); done
if kill -0 "$_spid" 2>/dev/null; then
	echo 'FAKE_PONY_INTERRUPTED=no'
	kill "$_spid" 2>/dev/null || :
else
	echo 'FAKE_PONY_INTERRUPTED=yes'
fi
wait "$_spid" 2>/dev/null || :
# stale PID in state pointing at a non-pony process must be rejected
sleep 5 &
_spid2=$!
printf "PN_SESSION_PID='%s'\n" "$_spid2" > "$PONY_SESSIONS_DIR/other.state"
_staleout=$(run tool_session_interrupt '{"sessionID":"other"}' 2>&1)
printf '%s\n' "$_staleout"
case "$_staleout" in
	*"no running pony process"*) echo 'STALE_PID_REJECTED=yes' ;;
	*) echo 'STALE_PID_REJECTED=no' ;;
esac
kill "$_spid2" 2>/dev/null || :
wait "$_spid2" 2>/dev/null || :
run tool_session_interrupt '{"sessionID":"cur"}'; echo "rc=$?"
echo '=== session-meta-todos'
grep -o '"todos":"[^"]*"' "$PN_SESSION_FILE" | head -1
echo '=== title-search'
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/newt/proj"'","created":"2026-01-01T00:00:00Z","title":"TITLE-ONLY-TOKEN"}' '{"role":"user","content":"nothing matching here"}' > "$PONY_SESSIONS_DIR/s3.output.jsonl"
run tool_session_search '{"query":"TITLE-ONLY-TOKEN","scope":"project"}'
echo '=== preview-summary'
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"'"$T/newt/proj"'","created":"2026-01-01T00:00:00Z","title":""}' '{"role":"user","content":"The conversation history before this point was compacted into the following summary:\n\n<summary>\nold\n</summary>"}' '{"role":"user","content":"REAL-NEXT-QUESTION"}' > "$PONY_SESSIONS_DIR/s4.output.jsonl"
printf 'PREVIEW=[%s]\n' "$(session_preview "$PONY_SESSIONS_DIR/s4.output.jsonl" 60 0)"
echo '=== resume-keep'
printf 'RESUME_KEEP=[%s]\n' "$(PN_SESSION_FILE="$PN_SESSION_FILE"; session_resume no-such-id 2>/dev/null; printf '%s' "$PN_SESSION_FILE")"
echo '=== pid-state'
_ps_file="${PN_SESSION_FILE%.output.jsonl}.state"
PN_STATE_FILE=$_ps_file
PN_SESSION_PID=""
session_pid_register
if grep -q "^PN_SESSION_PID='$$'$" "$_ps_file"; then
	echo 'PID_REGISTERED=yes'
else
	echo 'PID_REGISTERED=no'
fi
printf "PN_SESSION_PID='999999'\n" > "$_ps_file"
PN_SESSION_PID=$$
session_pid_unregister
if grep -q "^PN_SESSION_PID='999999'$" "$_ps_file"; then
	echo 'PID_FOREIGN_KEPT=yes'
else
	echo 'PID_FOREIGN_KEPT=no'
fi
printf "PN_SESSION_PID='%s'\n" "$$" > "$_ps_file"
PN_SESSION_PID=$$
session_pid_unregister
if grep -q "^PN_SESSION_PID=''$" "$_ps_file"; then
	echo 'PID_OWN_CLEARED=yes'
else
	echo 'PID_OWN_CLEARED=no'
fi
echo '=== tool-invoke-empty'
PN_TOOLS_ENABLED=""; PONY_MODE=plan
printf '%s' '{"path":"visible.txt"}' > "$PN_CACHE/args.json"
tool_invoke read "$PN_CACHE/args.json"
PONY_MODE=build; PN_TOOLS_ENABLED=""
EOF
# patch fixture plus timeout max test
cat > "$T/newt/p.patch" <<'EOF'
*** Begin Patch
*** Update File: pfile.txt
@@
-beta
+BETA
*** Add File: sub/added.txt
+added-content
*** Delete File: del.txt
*** Update File: move.txt
*** Move to: moved.txt
@@
-old
+new
*** End Patch
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/newt/unit.sh" > "$T/newt/out.txt" 2>&1
assert_contains_fixed "glob: matches **/*.ts" "$T/newt/out.txt" "src/x/b.ts"
if grep -q 'src/a.py\|c.tsx' "$T/newt/out.txt"; then ko "glob: non-matching excluded"; else ok "glob: non-matching excluded"; fi
_gh=$(sed -n '/=== glob-hidden-false/,/=== glob-hidden-true/p' "$T/newt/out.txt")
if printf '%s' "$_gh" | grep -q '.secret.txt'; then ko "glob: hidden excluded by default"; else ok "glob: hidden excluded by default"; fi
_ght=$(sed -n '/=== glob-hidden-true/,/=== glob-limit/p' "$T/newt/out.txt")
if printf '%s' "$_ght" | grep -q '.secret.txt'; then ok "glob: hidden=true includes dotfiles"; else ko "glob: hidden=true includes dotfiles"; fi
assert_contains "glob: limit truncation note" "$T/newt/out.txt" "truncated"
assert_contains "glob: missing dir error" "$T/newt/out.txt" "not a directory"
assert_contains_fixed "patch: update applied" "$T/newt/proj/pfile.txt" "BETA"
assert_contains_fixed "patch: add applied" "$T/newt/proj/sub/added.txt" "added-content"
assert_contains_fixed "patch: move applied" "$T/newt/proj/moved.txt" "new"
assert_contains_fixed "patch: delete applied" "$T/newt/out.txt" "PATCH-DELETED-OK"
assert_contains "patch: summary reported" "$T/newt/out.txt" "Updated: pfile.txt"
assert_contains "patch: bad hunk rejected" "$T/newt/out.txt" "hunk does not match"
assert_contains "patch: oversize patch rejected" "$T/newt/out.txt" "patchText too large"
assert_contains "session read: output cap applied" "$T/newt/out.txt" "truncated:"
assert_contains "todos: summary reported" "$T/newt/out.txt" "1 completed, 1 in progress"
assert_contains_fixed "todos: prompt includes completed item" "$T/newt/out.txt" "- [x] first"
assert_contains_fixed "todos: prompt includes in-progress item" "$T/newt/out.txt" "- [~] second"
assert_contains_fixed "todos: persisted in session meta" "$T/newt/out.txt" 'meta-todos=[{"content":"first","status":"completed"}'
assert_contains_fixed "todos: restored from session meta" "$T/newt/out.txt" "- [~] second"
assert_contains "todos: invalid status rejected" "$T/newt/out.txt" "invalid status"
assert_contains "todos: clear reported" "$T/newt/out.txt" "Todos cleared"

_todo_dir="$T/todo-stdin"
mkdir -p "$_todo_dir/tmp"
_todo_fifo="$_todo_dir/fifo"
rm -f "$_todo_fifo"
mkfifo "$_todo_fifo"
printf '%s' '[{"content":"fifo-todo","status":"pending"}]' > "$_todo_dir/tmp/todos.json"
sleep 5 > "$_todo_fifo" &
_todo_keeper=$!
timeout 2 sh -c '. "$1/lib/util.sh"; . "$1/lib/json.sh"; . "$1/lib/tools.sh"; PN_AWK="$1/lib/awk"; PN_CACHE="$2"; export PN_AWK PN_CACHE; todos_prompt' sh "$PN_TEST_SRC" "$_todo_dir/tmp" < "$_todo_fifo" > "$_todo_dir/out" 2>&1
_todo_rc=$?
kill "$_todo_keeper" 2>/dev/null
wait "$_todo_keeper" 2>/dev/null
rm -f "$_todo_fifo"
if [ "$_todo_rc" -eq 0 ] && grep -qF -- '- [ ] fifo-todo' "$_todo_dir/out"; then
	ok "todos: prompt does not block on open stdin"
else
	ko "todos: prompt does not block on open stdin"
fi
assert_contains "secret: env already set" "$T/newt/out.txt" "MY_ENV_SECRET is already set (env scope)"
assert_contains "secret: saved project scope" "$T/newt/out.txt" "NEW_SECRET is now set (project scope)"
assert_contains_fixed "secret: stored in secret file" "$(ls "$T/newt/data/secrets"/project-*.env 2>/dev/null | head -1)" "NEW_SECRET=proj-secret-123"
assert_contains "secret: injected into shell" "$T/newt/out.txt" "INJECTED"
assert_contains "secret: scrubbed from output" "$T/newt/out.txt" "***"
assert_contains "secret: invalid name rejected" "$T/newt/out.txt" "invalid environment variable name"
assert_contains_fixed "secret: scrub handles *** secret without looping" "$T/newt/out.txt" "SCRUB=[x***y ***]"
assert_contains_fixed "secret: project overrides global in lookup" "$T/newt/out.txt" "FIND_SHARED=[project:proj-val]"
assert_contains_fixed "secret: export project-over-global, env-over-files" "$T/newt/out.txt" "EXP_SHARED=proj-val EXP_ENV=current"
assert_contains_fixed "secret: update preserves other keys and replaces value" "$T/newt/out.txt" "AFTER_UPDATE_KEEP=[keep-val] AFTER_UPDATE_NEW=[second-val]"
assert_contains_fixed "secret: no temp files left behind" "$T/newt/out.txt" "SECRET_TEMP_LEFT=no"
assert_contains_fixed "export: writes file atomically" "$T/newt/out.txt" "EXPORT_FILE=ok"
assert_contains_fixed "export: no temp files left behind" "$T/newt/out.txt" "EXPORT_TEMP_LEFT=no"
assert_contains_fixed "pony state: max-tokens-in emitted" "$T/newt/out.txt" "export PONY_MAX_TOKENS_IN='off'"
assert_contains_fixed "pony state: max-tokens-out emitted" "$T/newt/out.txt" "export PONY_MAX_TOKENS_OUT='off'"
assert_contains "session search: finds matching session" "$T/newt/out.txt" "session s1 | Searchable"
if sed -n '/=== session-search-read/,/--all--/p' "$T/newt/out.txt" | grep -q 'session s2'; then ko "session search: project scope filters cwd"; else ok "session search: project scope filters cwd"; fi
if sed -n '/--all--/,/--list--/p' "$T/newt/out.txt" | grep -q 'session s2'; then ok "session search: all scope includes other cwd"; else ko "session search: all scope includes other cwd"; fi
assert_contains "session search: lists sessions without query" "$T/newt/out.txt" "session s2 | Other"
assert_contains_fixed "session read: around anchor" "$T/newt/out.txt" "[2] assistant"
assert_contains_fixed "session read: before direction" "$T/newt/out.txt" "[1] user"
assert_contains "session read: invalid anchor rejected" "$T/newt/out.txt" "invalid messageID"
assert_contains "session interrupt: signals other session" "$T/newt/out.txt" "Interrupted session other"
assert_contains_fixed "session interrupt: fake pony process stops" "$T/newt/out.txt" "FAKE_PONY_INTERRUPTED=yes"
assert_contains_fixed "session interrupt: stale non-pony pid rejected" "$T/newt/out.txt" "STALE_PID_REJECTED=yes"
assert_contains "session interrupt: rejects current session" "$T/newt/out.txt" "cannot interrupt the current session"
assert_contains_fixed "session search: matches session title" "$T/newt/out.txt" "session s3 | TITLE-ONLY-TOKEN"
assert_contains_fixed "session preview: skips compaction summary" "$T/newt/out.txt" "PREVIEW=[REAL-NEXT-QUESTION"
assert_contains_fixed "session resume: failed resume keeps active file" "$T/newt/out.txt" "RESUME_KEEP=[$T/newt/data/sessions/cur.output.jsonl]"
assert_contains_fixed "session pid: register writes state pid" "$T/newt/out.txt" "PID_REGISTERED=yes"
assert_contains_fixed "session pid: unregister leaves foreign pid in state" "$T/newt/out.txt" "PID_FOREIGN_KEPT=yes"
assert_contains_fixed "session pid: unregister clears own pid in state" "$T/newt/out.txt" "PID_OWN_CLEARED=yes"
assert_contains "tool_invoke: empty enabled list disables tools" "$T/newt/out.txt" "tool disabled in plan mode: read"

# ---------------------------------------------------------------------------
section "unit: webfetch/websearch with fake curl"

mkdir -p "$T/web/bin" "$T/web/data/sessions" "$T/web/tmp" "$T/web/proj" "$T/web/conf"
cat > "$T/web/bin/curl" <<'EOF'
#!/bin/sh
out=""; url=""; prev=""
for a in "$@"; do
	if [ "$prev" = "-o" ]; then out=$a; prev=""; continue; fi
	case "$a" in
		-o) prev=-o ;;
		http://* | https://*) url=$a ;;
	esac
done
[ -n "$FAKE_CURL_LOG" ] && printf '%s\n' "$url" >> "$FAKE_CURL_LOG"
case "$url" in
	*search.test*)
		printf '%s' '<div><a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fex.com%2Fa&rut=1">Ex <b>A</b></a><a class="result__snippet">Snippet &amp; one</a></div><div><a class="result__a" href="https://ex.com/b">Ex B</a><a class="result__snippet">Snip B</a></div>' > "$out" ;;
	*none.test*)
		printf '%s' '<html><body>no results here</body></html>' > "$out" ;;
	*fail.test*)
		printf 'curl: (7) failed\n' >&2; exit 7 ;;
	*)
		printf '%s' '<html><body><h1>Title</h1><p>Hello &amp; world</p><p>Caf&#233; &#8212; ok</p></body></html>' > "$out" ;;
esac
exit 0
EOF
chmod +x "$T/web/bin/curl"
cat > "$T/web/unit.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/web/tmp"
PONY_DATA_DIR="$T/web/data"; PONY_SESSIONS_DIR="$T/web/data/sessions"; PONY_HOME="$T/web/conf"
export PN_AWK PN_CACHE PONY_DATA_DIR PONY_SESSIONS_DIR PONY_HOME
PATH="$T/web/bin:$PATH"
export PATH
. "$PN_TEST_SRC/lib/tools.sh"
cd "$T/web/proj" || exit 1
run() { _n=$1; _j=$2; printf '%s' "$_j" > "$PN_CACHE/args.json"; "$_n" "$PN_CACHE/args.json"; }
echo '=== wf-md'
run tool_webfetch '{"url":"http://x.test/page"}'
echo '=== wf-html'
run tool_webfetch '{"url":"http://x.test/page","format":"html"}' | head -2
echo '=== wf-bad'
run tool_webfetch '{"url":"ftp://x.test/a"}'; echo "rc=$?"
run tool_webfetch '{"url":"http://user:pass@x.test/a"}'; echo "rc=$?"
echo '=== wf-at'
run tool_webfetch '{"url":"http://x.test/page?email=a@b"}'; echo "at_rc=$?"
echo '=== wf-upper'
run tool_webfetch '{"url":"HTTP://x.test/page"}' >/dev/null; echo "upper_rc=$?"
echo '=== wf-fail'
run tool_webfetch '{"url":"http://fail.test/a"}'; echo "rc=$?"
echo '=== ws'
FAKE_CURL_LOG="$PN_CACHE/ws.log" PONY_WEBSEARCH_URL='http://search.test/?q={query}' run tool_websearch '{"query":"hello world"}'
echo '=== ws-none'
PONY_WEBSEARCH_URL='http://none.test/?q={query}' run tool_websearch '{"query":"zzz"}'
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/web/unit.sh" > "$T/web/out.txt" 2>&1
assert_contains "webfetch: HTML converted to text" "$T/web/out.txt" "Hello & world"
assert_contains "webfetch: numeric entities decoded to UTF-8" "$T/web/out.txt" "Café — ok"
assert_contains "webfetch: html format preserved" "$T/web/out.txt" "<html><body>"
assert_contains "webfetch: rejects non-http URL" "$T/web/out.txt" "URL must use http:// or https://"
assert_contains "webfetch: rejects credentials" "$T/web/out.txt" "must not include credentials"
assert_contains_fixed "webfetch: allows @ in query string" "$T/web/out.txt" "at_rc=0"
assert_contains_fixed "webfetch: accepts uppercase scheme" "$T/web/out.txt" "upper_rc=0"
assert_contains "webfetch: reports network error" "$T/web/out.txt" "webfetch failed"
assert_contains "websearch: parses titles and urls" "$T/web/out.txt" "Ex A"
assert_contains "websearch: decodes uddg url" "$T/web/out.txt" "https://ex.com/a"
assert_contains "websearch: includes snippets" "$T/web/out.txt" "Snippet & one"
assert_contains_fixed "websearch: query is url-encoded" "$T/web/tmp/ws.log" "hello+world"
assert_contains "websearch: empty result message" "$T/web/out.txt" "No search results found"

section "unit+e2e: modalities, attachments and media processing"

mkdir -p "$T/mod/conf" "$T/mod/sessions" "$T/mod/mock" "$T/mod/mock-read" "$T/mod/mock-uns" "$T/mod/proj" "$T/mod/tmp" "$T/mod/tmp2" "$T/mod/tmp3" "$T/mod/tmp4"
cat > "$T/mod/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
provider_register mp mock "" "" 0
model_register m mp "wire-m" 1000 100
model_modalities m "text,image,audio,video,pdf" "text"
EOF
printf '\211PNG\r\n\032\n\000\000\000\rIHDR\000\000\000\002\000\000\000\003' > "$T/mod/proj/pic.png"
printf 'ID3\003\000\000\000\000\000\000' > "$T/mod/proj/a.mp3"
printf '\032E\337\243' > "$T/mod/proj/v.webm"
printf '%%PDF-1.4\n' > "$T/mod/proj/doc.pdf"
printf 'hello attachment\n' > "$T/mod/proj/note.txt"
cat > "$T/mod/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"MOD-OK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
cat > "$T/mod/mock-read/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"","tool_calls":[{"index":0,"id":"m1","function":{"name":"read","arguments":"{\"path\":\"pic.png\"}"}}]},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/mod/mock-read/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"READ-IMG-OK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
cp "$T/mod/mock/001.sse" "$T/mod/mock-uns/001.sse"
(
	cd "$T/mod/proj" || exit 1
	PONY_HOME="$T/mod/conf" PONY_DATA_DIR="$T/mod/data" PONY_SESSIONS_DIR="$T/mod/sessions" \
		TMPDIR="$T/mod/tmp" PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/mod/mock" \
		-a pic.png -a a.mp3 -a v.webm -a doc.pdf -a note.txt \
		-p "look at all" > "$T/mod/out.txt" 2>&1
)
assert_eq "modalities: CLI attachment run exits 0" "0" "$?"
_modreq=$(ls -t "$T"/mod/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains "modalities: image_url part built" "$_modreq" '"type":"image_url"'
assert_contains "modalities: input_audio part built" "$_modreq" '"type":"input_audio"'
assert_contains "modalities: video_url part built" "$_modreq" '"type":"video_url"'
assert_contains "modalities: pdf file part built" "$_modreq" '"type":"file"'
assert_contains "modalities: text attachment inlined" "$_modreq" 'File: note.txt'
(
	cd "$T/mod/proj" || exit 1
	PONY_HOME="$T/mod/conf" PONY_DATA_DIR="$T/mod/data2" PONY_SESSIONS_DIR="$T/mod/data2/sessions" \
		TMPDIR="$T/mod/tmp2" PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/mod/mock-read" \
		-p "read image" > "$T/mod/readout.txt" 2>&1
)
assert_eq "modalities: read-image flow exits 0" "0" "$?"
_modreadreq=$(ls -t "$T"/mod/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains "modalities: read attaches image to tool result" "$_modreadreq" '"image_url"'
_modsess=$(ls "$T"/mod/data2/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "modalities: session stores tool media reference" "$_modsess" '"media":[{"type":"image"'
sed 's/model_modalities m .*/model_modalities m "text" "text"/' "$T/mod/conf/pony.conf" > "$T/mod/conf/pony-text.conf"
(
	cd "$T/mod/proj" || exit 1
	PONY_HOME="$T/mod/conf" PONY_DATA_DIR="$T/mod/data3" PONY_SESSIONS_DIR="$T/mod/data3/sessions" \
		TMPDIR="$T/mod/tmp3" PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" -c "$T/mod/conf/pony-text.conf" --mock-dir "$T/mod/mock-uns" \
		-a a.mp3 -p "only" > "$T/mod/uns.txt" 2>&1
)
_modunsreq=$(ls -t "$T"/mod/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains "modalities: unsupported media replaced by note" "$_modunsreq" 'media omitted (unsupported)'
(
	cd "$T/mod/proj" || exit 1
	PONY_HOME="$T/mod/conf" PONY_DATA_DIR="$T/mod/data4" PONY_SESSIONS_DIR="$T/mod/data4/sessions" \
		TMPDIR="$T/mod/tmp4" PONY_KEEP_TMP=1 PONY_MEDIA_IMAGE_AUTO_RESIZE=0 PONY_IMAGE_MAX_WIDTH=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/mod/mock" -a pic.png -p "small"
) > "$T/mod/limit.txt" 2>&1
assert_eq "modalities: oversized image is still attached (no checks)" "0" "$?"
_modlimitreq=$(ls -t "$T"/mod/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains "modalities: oversized image marked as omitted in request" "$_modlimitreq" 'media omitted (toolarge)'
mkdir -p "$T/mod/unit" "$T/mod/empty"
: > "$T/mod/empty/sys.txt"
cat > "$T/mod/unit/anthropic.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"; . "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/registry.sh"; . "$PN_TEST_SRC/lib/llm.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/mod/tmp-unit"; PN_HOME="$PN_TEST_SRC"
PONY_HOME="$T/mod/conf"; PN_PROVIDER_KIND=anthropic; PONY_PROVIDER=anthropic
PONY_MODEL=m; PN_MODEL_WIRE=wire-m
export PN_AWK PN_CACHE PN_HOME PONY_HOME PN_PROVIDER_KIND PONY_PROVIDER PONY_MODEL PN_MODEL_WIRE
: > "$PN_CACHE/modalities.tsv"
model_capabilities m '{"input":["text","image","pdf"],"output":["text"]}'
model_params_write() { printf '{}\n' > "$1"; }
printf '%s\n' '{"role":"user","content":"see","media":[{"type":"image","mime":"image/png","path":"'"$T/mod/proj/pic.png"'","name":"pic.png"},{"type":"pdf","mime":"application/pdf","path":"'"$T/mod/proj/doc.pdf"'","name":"doc.pdf"}]}' > "$PN_CACHE/msgs.jsonl"
PN_REQ_MSGS="$PN_CACHE/msgs.jsonl" PN_REQ_SYS_FILE="$T/mod/empty/sys.txt" PN_REQ_TOOLS=""
llm_build_request
cat "$PN_CACHE/req.json"; echo
EOF
mkdir -p "$T/mod/tmp-unit"
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/mod/unit/anthropic.sh" > "$T/mod/unit/anthropic.out" 2>&1
assert_contains "modalities: anthropic image block" "$T/mod/unit/anthropic.out" '"type":"image","source":{"type":"base64"'
assert_contains "modalities: anthropic document block" "$T/mod/unit/anthropic.out" '"type":"document","source":{"type":"base64"'

# session header materialized immediately: empty sessions appear in lists/latest
mkdir -p "$T/lazy/sessions" "$T/lazy/tmp" "$T/lazy/proj"
printf '%s\n' '{"type":"meta","version":1,"cwd":"/tmp","title":"old1"}' '{"role":"user","content":"a"}' > "$T/lazy/sessions/aaa111.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"cwd":"/tmp","title":"old2"}' '{"role":"user","content":"b"}' > "$T/lazy/sessions/bbb222.output.jsonl"
cat > "$T/lazy/test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"; . "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/lazy/tmp"
PONY_SESSIONS_DIR="$T/lazy/sessions"
export PN_AWK PN_CACHE PONY_SESSIONS_DIR
. "$PN_TEST_SRC/lib/session.sh"
compact_reset() { :; }; goal_load() { :; }; todos_load() { :; }
PONY_MODEL=m; PONY_PROVIDER=mock
cd "$T/lazy/proj" || exit 1
session_new
printf 'FILES=%s LIST=%s\n' \
	"$(ls "$PONY_SESSIONS_DIR"/*.output.jsonl 2>/dev/null | wc -l | tr -d ' ')" \
	"$(session_list all | wc -l | tr -d ' ')"
[ "$(session_latest)" = "$PN_SESSION_FILE" ] && echo "LATEST_MATCH=yes" || echo "LATEST_MATCH=no"
if session_list all | head -n 1 | grep -Fq "| $PN_SESSION_NAME |"; then
	echo "LISTHAS=yes"
else
	echo "LISTHAS=no"
fi
printf '%s\n' '{"type":"meta","version":1,"cwd":"/tmp","title":"other-dir"}' '{"role":"user","content":"c"}' > "$PONY_SESSIONS_DIR/zzz999.output.jsonl"
touch -t 203001010000 "$PONY_SESSIONS_DIR/zzz999.output.jsonl"
[ "$(session_latest)" = "$PN_SESSION_FILE" ] && echo "LATEST_SCOPE=yes" || echo "LATEST_SCOPE=no"
rm -f "$PN_SESSION_FILE"
session_ensure_file
[ -f "$PN_SESSION_FILE" ] && echo "RECREATED=yes" || echo "RECREATED=no"
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/lazy/test.sh" > "$T/lazy/out.txt" 2>&1
assert_contains_fixed "resume index: new empty session listed immediately" "$T/lazy/out.txt" "FILES=3 LIST=3"
assert_contains_fixed "resume index: new empty session is latest" "$T/lazy/out.txt" "LATEST_MATCH=yes"
assert_contains_fixed "resume index: new empty session first in list" "$T/lazy/out.txt" "LISTHAS=yes"
assert_contains_fixed "resume index: latest stays scoped to current directory" "$T/lazy/out.txt" "LATEST_SCOPE=yes"
assert_contains_fixed "resume index: missing session header repaired" "$T/lazy/out.txt" "RECREATED=yes"

section "e2e: session metadata stores model and variant"
mkdir -p "$T/smeta/conf" "$T/smeta/mock" "$T/smeta/proj" "$T/smeta/sessions" "$T/smeta/tmp"
cat > "$T/smeta/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mp"
PONY_COLOR="never"
PONY_SKILLS="off"
provider_register mp mock "" "" 0
model_register b mp "wire-b" 1000 100
model_register a mp "wire-a" 1000 100
model_register c mp "wire-c" 1000 100
model_variant a low '{"reasoningEffort":"low"}'
model_variant a high '{"reasoningEffort":"high"}'
model_variant b fast '{"reasoningEffort":"low"}'
EOF
cat > "$T/smeta/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"SMETA-OK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/smeta/proj" || exit 1
	PONY_HOME="$T/smeta/conf" PONY_DATA_DIR="$T/smeta/data" PONY_SESSIONS_DIR="$T/smeta/sessions" \
		TMPDIR="$T/smeta/tmp" PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/smeta/mock" -p "new defaults" > "$T/smeta/out1.txt" 2>&1
)
_smeta_req=$(ls -t "$T"/smeta/conf/cache/*/req.json 2>/dev/null | head -1)
_smeta_sess=$(ls "$T"/smeta/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "session meta: new session takes first model" "$_smeta_sess" '"model":"a"'
assert_contains_fixed "session meta: new session takes first variant" "$_smeta_sess" '"variant":"low"'
assert_contains_fixed "session meta: first model wire id used" "$_smeta_req" '"model":"wire-a"'
assert_contains_fixed "session meta: first variant params used" "$_smeta_req" '"reasoning_effort":"low"'
_smeta_state="${_smeta_sess%.output.jsonl}.state"
assert_contains_fixed "session state: file created next to session" "$_smeta_state" "export PONY_MODEL='a'"
assert_contains_fixed "session state: variant exported" "$_smeta_state" "export PONY_VARIANT='low'"
assert_contains_fixed "session state: mode exported" "$_smeta_state" "export PONY_MODE='build'"
assert_contains_fixed "session state: idle status saved" "$_smeta_state" "PN_STATE_STATUS='idle'"
assert_eq "session state: file mode is 600" "600" "$(stat -c %a "$_smeta_state" 2>/dev/null)"
if ls "$T/smeta/sessions"/*.state.* >/dev/null 2>&1; then
	ko "session state: no temp leftovers"
else
	ok "session state: no temp leftovers"
fi
if grep -q '^export PN_' "$_smeta_state"; then
	ko "session state: internal variables are not exported"
else
	ok "session state: internal variables are not exported"
fi
if [ ! -e "${_smeta_sess%.output.jsonl}.input.jsonl.state" ]; then
	ok "session state: no legacy input sidecar"
else
	ko "session state: no legacy input sidecar"
fi
printf '%s\n' '{"type":"meta","version":1,"model":"a","provider":"mp","cwd":"'"$T/smeta/proj"'","created":"2026-01-01T00:00:00Z","title":"restore","variant":"high"}' '{"role":"user","content":"old"}' > "$T/smeta/sessions/meta01.output.jsonl"
rm -rf "$T/smeta/conf/cache"/*
(
	cd "$T/smeta/proj" || exit 1
	PONY_HOME="$T/smeta/conf" PONY_DATA_DIR="$T/smeta/data2" PONY_SESSIONS_DIR="$T/smeta/sessions" \
		TMPDIR="$T/smeta/tmp" PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" -s meta01 --mock-dir "$T/smeta/mock" -p "continue" > "$T/smeta/out2.txt" 2>&1
)
_smeta_req2=$(ls -t "$T"/smeta/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "session meta: resume restores model" "$_smeta_req2" '"model":"wire-a"'
assert_contains_fixed "session meta: resume restores variant" "$_smeta_req2" '"reasoning_effort":"high"'
assert_contains_fixed "session state: resume creates state file" "$T/smeta/sessions/meta01.state" "export PONY_MODEL='a'"
assert_contains_fixed "session state: resume state keeps variant" "$T/smeta/sessions/meta01.state" "export PONY_VARIANT='high'"
rm -rf "$T/smeta/conf/cache"/*
(
	cd "$T/smeta/proj" || exit 1
	PONY_HOME="$T/smeta/conf" PONY_DATA_DIR="$T/smeta/data4" PONY_SESSIONS_DIR="$T/smeta/sessions" \
		TMPDIR="$T/smeta/tmp" PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" -m b -s meta01 --mock-dir "$T/smeta/mock" -p "override" > "$T/smeta/out4.txt" 2>&1
)
_smeta_req4=$(ls -t "$T"/smeta/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "session meta: CLI model overrides resumed model" "$_smeta_req4" '"model":"wire-b"'
assert_contains_fixed "session meta: CLI model picks its first variant" "$_smeta_req4" '"reasoning_effort":"low"'
assert_contains_fixed "session state: CLI override persisted in state" "$T/smeta/sessions/meta01.state" "export PONY_MODEL='b'"
assert_contains_fixed "session state: CLI variant persisted in state" "$T/smeta/sessions/meta01.state" "export PONY_VARIANT='fast'"
rm -rf "$T/smeta/conf/cache"/*
(
	cd "$T/smeta/proj" || exit 1
	PONY_HOME="$T/smeta/conf" PONY_DATA_DIR="$T/smeta/data5" PONY_SESSIONS_DIR="$T/smeta/sessions" \
		TMPDIR="$T/smeta/tmp" PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" -s meta01 --mock-dir "$T/smeta/mock" -p "state restore" > "$T/smeta/out5.txt" 2>&1
)
_smeta_req5=$(ls -t "$T"/smeta/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains_fixed "session state: resumed runtime restored from state" "$_smeta_req5" '"model":"wire-b"'
assert_contains_fixed "session state: resumed variant restored from state" "$_smeta_req5" '"reasoning_effort":"low"'
(
	cd "$T/smeta/proj" || exit 1
	PONY_HOME="$T/smeta/conf" PONY_DATA_DIR="$T/smeta/data3" PONY_SESSIONS_DIR="$T/smeta/sessions" \
		TMPDIR="$T/smeta/tmp" PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" -m c --mock-dir "$T/smeta/mock" -p "no variants" > "$T/smeta/out3.txt" 2>&1
)
_smeta_c=$(grep -l '"model":"c"' "$T"/smeta/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains_fixed "session meta: model without variants stores (none)" "$_smeta_c" '"variant":"(none)"'

# ---------------------------------------------------------------------------
section "e2e: session .state stores counters, limits and live status"
mkdir -p "$T/stcount/conf" "$T/stcount/mock" "$T/stcount/proj" "$T/stcount/sessions" "$T/stcount/tmp"
cat > "$T/stcount/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/stcount/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"STATE-OK"},"finish_reason":"stop"}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop","usage":{"prompt_tokens":42,"completion_tokens":7}}]}
data: [DONE]
SSE
(
	cd "$T/stcount/proj" || exit 1
	PONY_HOME="$T/stcount/conf" PONY_DATA_DIR="$T/stcount/data" \
		PONY_SESSIONS_DIR="$T/stcount/sessions" TMPDIR="$T/stcount/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/stcount/mock" --max-iter 5 -p "counter test" > "$T/stcount/out.txt" 2>&1
)
_stcsess=$(ls "$T/stcount/sessions"/*.output.jsonl 2>/dev/null | head -1)
_stcstate="${_stcsess%.output.jsonl}.state"
assert_contains_fixed "state counters: loop limit exported" "$_stcstate" "export PONY_MAX_ITER='5'"
assert_contains_fixed "state counters: input tokens saved" "$_stcstate" "PN_LAST_IN_TOKENS='42'"
assert_contains_fixed "state counters: output tokens saved" "$_stcstate" "PN_LAST_OUT_TOKENS='7'"
assert_contains_fixed "state counters: steps saved" "$_stcstate" "PN_ITER='1'"
assert_contains_fixed "state counters: message count saved" "$_stcstate" "PN_MSG_COUNT='2'"
assert_contains_fixed "state counters: context tokens saved" "$_stcstate" "PN_CONTEXT_TOKENS='49'"
assert_contains_fixed "state counters: idle phase saved" "$_stcstate" "PN_STATE_IDLE='1'"
assert_contains_fixed "state counters: session pid cleared after exit" "$_stcstate" "PN_SESSION_PID=''"
_stcid=${_stcsess##*/}
_stcid=${_stcid%.output.jsonl}
(
	cd "$T/stcount/proj" || exit 1
	PONY_HOME="$T/stcount/conf" PONY_DATA_DIR="$T/stcount/data" \
		PONY_SESSIONS_DIR="$T/stcount/sessions" TMPDIR="$T/stcount/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -s "$_stcid" --mock-dir "$T/stcount/mock" -p "second" > "$T/stcount/out2.txt" 2>&1
)
_stcsess2="${_stcsess%.output.jsonl}"
assert_contains_fixed "state totals: iterations accumulate across restart" "$_stcstate" "PN_TOTAL_ITER='2'"
assert_contains_fixed "state totals: input tokens accumulate across restart" "$_stcstate" "PN_TOTAL_IN_TOKENS='84'"
assert_contains_fixed "state totals: output tokens accumulate across restart" "$_stcstate" "PN_TOTAL_OUT_TOKENS='14'"
assert_contains_fixed "state totals: displayed in stats" "$T/stcount/out2.txt" "[total] "
if grep -Eq "PN_TOTAL_MS='[1-9][0-9]*'" "$_stcstate"; then
	ok "state totals: total time persisted"
else
	ko "state totals: total time persisted"
fi
if grep -Eq '^\[total\] [0-9]+ ms \| iter 2/off \| calls 0/off \| in 84/off \| out 14/off \| context [0-9]+/[0-9]+$' "$T/stcount/out2.txt"; then
	ok "state totals: total line order and context format"
else
	ko "state totals: total line order and context format"
fi

# ---------------------------------------------------------------------------
section "e2e: stream completes on [DONE] without waiting for EOF"
mkdir -p "$T/hang/bin" "$T/hang/conf" "$T/hang/proj" "$T/hang/tmp" "$T/hang/sessions"
cat > "$T/hang/bin/curl" <<'EOF'
#!/bin/sh
printf 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"HANG-OK"},"finish_reason":null}]}\n\n'
printf 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n\n'
printf 'data: [DONE]\n\n'
sleep 5
EOF
chmod +x "$T/hang/bin/curl"
cat > "$T/hang/conf/pony.conf" <<'EOF'
PONY_PROVIDER="openai"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_API_BASE="http://x.invalid/v1"
PONY_API_KEY="k"
EOF
_ht0=$(date +%s)
(
	cd "$T/hang/proj" || exit 1
	PATH="$T/hang/bin:$PATH" PONY_HOME="$T/hang/conf" PONY_DATA_DIR="$T/hang/data" \
		PONY_SESSIONS_DIR="$T/hang/sessions" TMPDIR="$T/hang/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" -p "hi" > "$T/hang/out.txt" 2>&1
)
_hrc=$?
_ht1=$(date +%s)
assert_eq "stream: [DONE] run exits 0" "0" "$_hrc"
assert_contains "stream: [DONE] content received" "$T/hang/out.txt" "HANG-OK"
if [ $((_ht1 - _ht0)) -le 3 ]; then
	ok "stream: does not wait for connection EOF after [DONE]"
else
	ko "stream: does not wait for connection EOF after [DONE] ($((_ht1 - _ht0))s)"
fi

# ---------------------------------------------------------------------------
section "unit+e2e: background jobs, cancel, deferred results"

mkdir -p "$T/bg/data/sessions" "$T/bg/tmp" "$T/bg/conf" "$T/bg/proj" "$T/bg/mock"
cat > "$T/bg/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
mkdir -p "$T/bg/data/secrets"
printf 'BG_LATE=late-secret\n' > "$T/bg/data/secrets/global.env"
cat > "$T/bg/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"start bg"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"b1","function":{"name":"exec","arguments":"{\"command\":\"sleep 0.2; printf BGDONE\",\"background\":true}"}}]}}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"b2","function":{"name":"exec","arguments":"{\"command\":\"sleep 0.5; printf WAITDONE\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/bg/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"AFTER-BG"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/bg/proj" || exit 1
	PONY_HOME="$T/bg/conf" PONY_DATA_DIR="$T/bg/data" PONY_SESSIONS_DIR="$T/bg/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/bg/mock" -p "go bg" > "$T/bg/out.txt" 2>&1
)
assert_eq "bg e2e: exit 0" "0" "$?"
_bgsess=$(ls "$T"/bg/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains "bg e2e: background started message" "$_bgsess" "started in the background: id=bg_"
assert_contains_fixed "bg e2e: deferred result delivered in-turn" "$_bgsess" "<background-result kind="
assert_contains "bg e2e: deferred output present" "$_bgsess" "BGDONE"
assert_contains "bg e2e: model continued after result" "$T/bg/out.txt" "AFTER-BG"

# Non-interactive -p must wait for a background job that outlives the turn,
# collect its result, and continue with another agent turn.
mkdir -p "$T/bglate/data/sessions" "$T/bglate/tmp" "$T/bglate/conf" "$T/bglate/proj" "$T/bglate/mock"
cp "$T/bg/conf/pony.conf" "$T/bglate/conf/pony.conf"
cat > "$T/bglate/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"starting late bg"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"bl","function":{"name":"exec","arguments":"{\"command\":\"sleep 0.5; printf LATE-BG\",\"background\":true}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
cat > "$T/bglate/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"TURN-END"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
cat > "$T/bglate/mock/003.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"AFTER-LATE"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/bglate/proj" || exit 1
	PONY_HOME="$T/bglate/conf" PONY_DATA_DIR="$T/bglate/data" \
		PONY_SESSIONS_DIR="$T/bglate/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/bglate/mock" \
		-p "late bg test" > "$T/bglate/out.txt" 2>&1
)
assert_eq "bg late: -p exits 0 after pending job settles" "0" "$?"
assert_contains "bg late: initial turn output preserved" "$T/bglate/out.txt" "TURN-END"
assert_contains "bg late: follow-up turn output delivered" "$T/bglate/out.txt" "AFTER-LATE"
assert_contains_fixed "bg late: background marker emitted" "$T/bglate/out.txt" "[background] bg_"
_bglsess=$(ls "$T"/bglate/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_contains "bg late: result message stored" "$_bglsess" "LATE-BG"
assert_contains "bg late: result delivered once" "$_bglsess" '"content":"AFTER-LATE"'

cat > "$T/bg/unit.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/bg/tmp"
PONY_DATA_DIR="$T/bg/data"; PONY_SESSIONS_DIR="$T/bg/data/sessions"; PONY_HOME="$T/bg/conf"
export PN_AWK PN_CACHE PONY_DATA_DIR PONY_SESSIONS_DIR PONY_HOME
. "$PN_TEST_SRC/lib/tools.sh"
. "$PN_TEST_SRC/lib/session.sh"
. "$PN_TEST_SRC/lib/compact.sh"
hook_background() { printf 'BGHOOK=%s\n' "$1" >> "$PONY_DATA_DIR/hooks.log"; }
PN_SESSION_NAME=bgtest
PN_SESSION_FILE="$PONY_SESSIONS_DIR/bgtest.output.jsonl"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z"}' > "$PN_SESSION_FILE"
: > "$PN_CACHE/messages.jsonl"
cd "$T/bg/proj" || exit 1
run() { _n=$1; _j=$2; printf '%s' "$_j" > "$PN_CACHE/args.json"; "$_n" "$PN_CACHE/args.json"; }
echo '=== fg'
run tool_exec '{"command":"printf FG"}'; echo " rc=$?"
echo '=== bg-start'
_bgo=$(run tool_exec '{"command":"printf BGDONE","background":true}')
printf '%s\n' "$_bgo" | head -1
_id=$(printf '%s\n' "$_bgo" | sed -n 's/.*id=\(bg_[a-z0-9]*\).*/\1/p' | head -1)
_i=0; while [ ! -f "$PONY_DATA_DIR/bg/$_id/rc" ] && [ "$_i" -lt 50 ]; do sleep 0.05; _i=$((_i + 1)); done
bg_session_pending; echo "pending=$PN_BG_PENDING ready=$PN_BG_READY"
bg_collect; echo "collected=$PN_BG_COLLECTED"
printf 'BGEV=[%s]\n' "$PN_BG_EVENTS"
grep -o '<background-result[^"]*' "$PN_CACHE/messages.jsonl" | head -1
bg_collect; echo "collected2=$PN_BG_COLLECTED"
bg_session_pending; echo "after_pending=$PN_BG_PENDING after_ready=$PN_BG_READY"
echo '=== cancel'
_cout=$(run tool_exec '{"command":"sleep 5; printf NEVER","background":true}')
_cid=$(printf '%s\n' "$_cout" | sed -n 's/.*id=\(bg_[a-z0-9]*\).*/\1/p' | head -1)
_cpid=$(cat "$PONY_DATA_DIR/bg/$_cid/pid" 2>/dev/null)
run tool_cancel "{\"ids\":[\"$_cid\"]}"
_i=0
while kill -0 "$_cpid" 2>/dev/null && [ "$_i" -lt 20 ]; do sleep 0.05; _i=$((_i + 1)); done
if kill -0 "$_cpid" 2>/dev/null; then echo "CANCEL-CHILD-ALIVE"; else echo "CANCEL-CHILD-DEAD"; fi
bg_collect; echo "cancel-collected=$PN_BG_COLLECTED"
echo '=== cancel-missing'
run tool_cancel '{"ids":["bg_nope"]}'
echo '=== cancel-finished'
_fout=$(run tool_exec '{"command":"printf FAST","background":true}')
_fid=$(printf '%s\n' "$_fout" | sed -n 's/.*id=\(bg_[a-z0-9]*\).*/\1/p' | head -1)
_i=0; while [ ! -f "$PONY_DATA_DIR/bg/$_fid/rc" ] && [ "$_i" -lt 50 ]; do sleep 0.05; _i=$((_i + 1)); done
run tool_cancel "{\"ids\":[\"$_fid\"]}"
echo '=== bg-output-cap'
_bco=$(PONY_EXEC_MAX=5 run tool_exec '{"command":"printf 0123456789","background":true}')
_bcid=$(printf '%s\n' "$_bco" | sed -n 's/.*id=\(bg_[a-z0-9]*\).*/\1/p' | head -1)
_i=0; while [ ! -f "$PONY_DATA_DIR/bg/$_bcid/rc" ] && [ "$_i" -lt 50 ]; do sleep 0.05; _i=$((_i + 1)); done
printf 'bgcap-size=%s\n' "$(wc -c < "$PONY_DATA_DIR/bg/$_bcid/out" | tr -d ' ')"
bg_collect || :
echo '=== ps-bg'
_psout=$( (run tool_exec '{"command":"sleep 5","background":true}') )
_psid=$(printf '%s\n' "$_psout" | sed -n 's/.*id=\(bg_[a-z0-9]*\).*/\1/p' | head -1)
pn_ps_report > "$T/bg/ps.out"
grep -F 'sleep 5' "$T/bg/ps.out" >/dev/null && echo "PSBG-SLEEP=yes" || echo "PSBG-SLEEP=no"
if grep -F '(no child processes)' "$T/bg/ps.out" >/dev/null; then
	echo "PSBG-CHILD=no"
else
	echo "PSBG-CHILD=yes"
fi
bg_cancel_id "$_psid" >/dev/null 2>&1 || :
echo '=== ps-bg-detached'
_psdet=$( (run tool_exec '{"command":"nohup sleep 4 >/dev/null 2>&1 & echo $! > detached.pid","background":true}') )
_i=0; while [ ! -s "$T/bg/proj/detached.pid" ] && [ "$_i" -lt 50 ]; do sleep 0.05; _i=$((_i + 1)); done
_detpid=$(cat "$T/bg/proj/detached.pid" 2>/dev/null)
sleep 0.2
pn_ps_report > "$T/bg/ps-det.out"
grep -F 'sleep 4' "$T/bg/ps-det.out" >/dev/null && echo "PSDET-SLEEP=yes" || echo "PSDET-SLEEP=no"
kill "$_detpid" 2>/dev/null || :
bg_collect || :
echo '=== timeout-move'
_tout=$(run tool_exec '{"command":"sleep 2; echo LATE late-secret","timeout":1}')
printf '%s\n' "$_tout"
_tid=$(printf '%s\n' "$_tout" | sed -n 's/.*id=\(bg_[a-z0-9]*\).*/\1/p' | head -1)
_i=0; while [ ! -f "$PONY_DATA_DIR/bg/$_tid/rc" ] && [ "$_i" -lt 60 ]; do sleep 0.05; _i=$((_i + 1)); done
bg_collect; echo "timeout-collected=$PN_BG_COLLECTED"
grep -o 'LATE \*\*\*' "$PN_CACHE/messages.jsonl" | head -1
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/bg/unit.sh" > "$T/bg/unit.out" 2>&1
assert_contains "bg: foreground command still works" "$T/bg/unit.out" "FG"
assert_contains "bg: background start reports id" "$T/bg/unit.out" "started in the background: id=bg_"
assert_contains_fixed "bg: pending/ready status before collection" "$T/bg/unit.out" "pending=0 ready=1"
assert_contains "bg: collect delivers result once" "$T/bg/unit.out" "collected=1"
assert_contains_fixed "bg: collect exposes id/status/command summary" "$T/bg/unit.out" "BGEV=[bg_"
assert_contains_fixed "bg: event summary includes exit status" "$T/bg/unit.out" " exit=0 "
assert_contains "bg: second collect has nothing" "$T/bg/unit.out" "collected2=0"
assert_contains_fixed "bg: no pending/ready left after collection" "$T/bg/unit.out" "after_pending=0 after_ready=0"
assert_contains "bg: cancel reports cancelled" "$T/bg/unit.out" "Cancelled bg_"
assert_contains "bg: cancel kills child process" "$T/bg/unit.out" "CANCEL-CHILD-DEAD"
assert_contains "bg: cancelled job sends no notification" "$T/bg/unit.out" "cancel-collected=0"
assert_contains "bg: missing job reported" "$T/bg/unit.out" "No running background work with id bg_nope"
assert_contains "bg: finished job reported" "$T/bg/unit.out" "had already finished"
assert_contains "bg: background output capped while writing" "$T/bg/unit.out" "bgcap-size=5"
assert_contains "bg: timeout moves foreground command to background" "$T/bg/unit.out" "moved to the background: id=bg_"
assert_contains_fixed "hooks: hook_background start fired" "$T/bg/data/hooks.log" "BGHOOK=start"
assert_contains_fixed "hooks: hook_background finish fired" "$T/bg/data/hooks.log" "BGHOOK=finish"
assert_contains_fixed "hooks: hook_background cancel fired" "$T/bg/data/hooks.log" "BGHOOK=cancel"
assert_contains "bg: timeout result delivered later" "$T/bg/unit.out" "timeout-collected=1"
assert_contains "bg: timeout keeps output after secret scrub" "$T/bg/unit.out" "LATE ***"
assert_contains "bg: /ps lists orphaned background child process" "$T/bg/unit.out" "PSBG-SLEEP=yes"
assert_contains "bg: /ps does not report empty child list" "$T/bg/unit.out" "PSBG-CHILD=yes"
assert_contains "bg: /ps includes detached nohup child with owner marker" "$T/bg/unit.out" "PSDET-SLEEP=yes"

# ---------------------------------------------------------------------------
section "e2e: iteration limit stops after complete batches"

mkdir -p "$T/lim/conf" "$T/lim/data/sessions" "$T/lim/mock" "$T/lim/proj"
cat > "$T/lim/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_MAX_ITER="off"
EOF
for _li in 1 2 3 4; do
	cat > "$T/lim/mock/00${_li}.sse" <<SSE
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"LIMSTEP${_li}"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"lc${_li}","function":{"name":"exec","arguments":"{\"command\":\"printf LTOOL${_li}\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
done
(
	cd "$T/lim/proj" || exit 1
	PONY_HOME="$T/lim/conf" PONY_DATA_DIR="$T/lim/data" \
		PONY_SESSIONS_DIR="$T/lim/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --limit 2 --mock-dir "$T/lim/mock" \
		-p "limit test" > "$T/lim/out.txt" 2>&1
)
assert_eq "limit: exit 0" "0" "$?"
assert_contains "limit: stop note shown" "$T/lim/out.txt" "max iterations (2)"
if grep -q 'LIMSTEP3' "$T/lim/out.txt"; then
	ko "limit: third LLM iteration not called"
else
	ok "limit: third LLM iteration not called"
fi
_limsess=$(ls "$T"/lim/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_limstate="${_limsess%.output.jsonl}.state"
assert_contains_fixed "limit: total iterations recorded in state" "$_limstate" "PN_TOTAL_ITER='2'"
assert_contains_fixed "limit: total tool calls recorded in state" "$_limstate" "PN_TOTAL_TOOL_CALLS='2'"
_limt1=$(grep -c '"tool_call_id":"lc1"' "$_limsess" 2>/dev/null)
_limt2=$(grep -c '"tool_call_id":"lc2"' "$_limsess" 2>/dev/null)
_limt3=$(grep -c '"tool_call_id":"lc3"' "$_limsess" 2>/dev/null)
assert_eq "limit: first batch executed" "1" "$_limt1"
assert_eq "limit: second batch executed" "1" "$_limt2"
assert_eq "limit: no dangling third tool result" "0" "$_limt3"
if grep -q '"tool_calls":\[{"id":"lc2"' "$_limsess" && grep -q '"tool_call_id":"lc2"' "$_limsess"; then
	ok "limit: second tool_call has matching result"
else
	ko "limit: second tool_call has matching result"
fi

# ---------------------------------------------------------------------------
section "e2e: max-total limits over session counters"

mkdir -p "$T/mtotal/conf" "$T/mtotal/data/sessions" "$T/mtotal/mock" "$T/mtotal/proj" "$T/mtotal/tmp"
cat > "$T/mtotal/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
for _mi in 1 2 3; do
	cat > "$T/mtotal/mock/00${_mi}.sse" <<SSE
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"MTSTEP${_mi}"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"mt${_mi}","function":{"name":"exec","arguments":"{\"command\":\"printf MTTOOL${_mi}\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls","usage":{"prompt_tokens":10,"completion_tokens":1}}]}
data: [DONE]
SSE
done
cat > "$T/mtotal/mock/004.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"MT-FINAL"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":1}}
data: [DONE]
SSE
mt_run() {
	(
		cd "$T/mtotal/proj" || exit 1
		PONY_HOME="$T/mtotal/conf" PONY_DATA_DIR="$T/mtotal/data" \
			PONY_SESSIONS_DIR="$T/mtotal/data/sessions" TMPDIR="$T/mtotal/tmp" \
			$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/mtotal/mock" "$@"
	)
}
mt_run --max-total-iter 2 -p "total iter" > "$T/mtotal/iter.txt" 2>&1
assert_eq "max-total-iter: exit 0" "0" "$?"
assert_contains "max-total-iter: note shown" "$T/mtotal/iter.txt" "max total iterations (2)"
_mtsess=$(ls -t "$T"/mtotal/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_mtstate="${_mtsess%.output.jsonl}.state"
assert_contains_fixed "max-total-iter: total iter persisted" "$_mtstate" "PN_TOTAL_ITER='2'"
assert_contains_fixed "max-total-iter: CLI limit persisted" "$_mtstate" "export PONY_MAX_TOTAL_ITER='2'"
mt_run --max-total-tool-calls 1 -p "total calls" > "$T/mtotal/calls.txt" 2>&1
assert_eq "max-total-tool-calls: exit 0" "0" "$?"
assert_contains "max-total-tool-calls: note shown" "$T/mtotal/calls.txt" "max total tool calls (1)"
_mtcalls_sess=$(ls -t "$T"/mtotal/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_mtcalls_state="${_mtcalls_sess%.output.jsonl}.state"
assert_contains_fixed "max-total-tool-calls: total calls persisted" "$_mtcalls_state" "PN_TOTAL_TOOL_CALLS='1'"
mt_run --max-total-tokens-in 1 -p "total tin" > "$T/mtotal/tin.txt" 2>&1
assert_contains "max-total-tokens-in: note shown" "$T/mtotal/tin.txt" "max total tokens in (1)"
mt_run --max-total-tokens-out 1 -p "total tout" > "$T/mtotal/tout.txt" 2>&1
assert_contains "max-total-tokens-out: note shown" "$T/mtotal/tout.txt" "max total tokens out (1)"

# ---------------------------------------------------------------------------
section "e2e: max-tool-calls stops after reaching the limit"

mkdir -p "$T/tclim/conf" "$T/tclim/data/sessions" "$T/tclim/mock" "$T/tclim/proj"
cat > "$T/tclim/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_MAX_TOOL_CALLS="off"
EOF
for _ti in 1 2 3; do
	cat > "$T/tclim/mock/00${_ti}.sse" <<SSE
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"TSTEP${_ti}"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"tc${_ti}","function":{"name":"exec","arguments":"{\"command\":\"printf TTOOL${_ti}\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}
data: [DONE]
SSE
done
(
	cd "$T/tclim/proj" || exit 1
	PONY_HOME="$T/tclim/conf" PONY_DATA_DIR="$T/tclim/data" \
		PONY_SESSIONS_DIR="$T/tclim/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --max-tool-calls 1 --mock-dir "$T/tclim/mock" \
		-p "tool-call limit test" > "$T/tclim/out.txt" 2>&1
)
assert_eq "max-tool-calls: exit 0" "0" "$?"
assert_contains "max-tool-calls: stop note shown" "$T/tclim/out.txt" "max tool calls (1)"
if grep -q 'TSTEP2' "$T/tclim/out.txt"; then
	ko "max-tool-calls: second LLM iteration not called"
else
	ok "max-tool-calls: second LLM iteration not called"
fi

# ---------------------------------------------------------------------------
section "e2e: max-tokens limit and priority"

mkdir -p "$T/toklim/conf" "$T/toklim/data/sessions" "$T/toklim/mock" "$T/toklim/proj" "$T/toklim/tmp"
cat > "$T/toklim/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_MAX_ITER="off"
PONY_MAX_TOOL_CALLS="off"
EOF
cat > "$T/toklim/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"CAP"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"tk1","function":{"name":"exec","arguments":"{\"command\":\"printf TTOOL\"}"}}]}}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"length","usage":{"prompt_tokens":5,"completion_tokens":1}}]}
data: [DONE]
SSE
cat > "$T/toklim/mock/002.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"SHOULD-NOT-APPEAR"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/toklim/proj" || exit 1
	TMPDIR="$T/toklim/tmp" PONY_KEEP_TMP=1 \
		PONY_HOME="$T/toklim/conf" PONY_DATA_DIR="$T/toklim/data" \
		PONY_SESSIONS_DIR="$T/toklim/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --max-tokens-out 1 --max-tool-calls 1 \
		--max-iter 1 --mock-dir "$T/toklim/mock" \
		-p "token limit test" > "$T/toklim/out.txt" 2>&1
)
assert_eq "max-tokens-out: exit 0" "0" "$?"
assert_contains "max-tokens-out: stop note shown" "$T/toklim/out.txt" "max tokens out (1)"
assert_contains "max-tokens-out: priority over tool calls/iter" "$T/toklim/out.txt" "max tokens out (1)"
if grep -q 'max tool calls\|max iterations\|SHOULD-NOT-APPEAR' "$T/toklim/out.txt"; then
	ko "max-tokens-out: higher priority than other limits"
else
	ok "max-tokens-out: higher priority than other limits"
fi
_tokreq=$(ls -t "$T"/toklim/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains "max-tokens-out: max_tokens sent in request" "$_tokreq" '"max_tokens":1'

# finish_reason=length alone stops generation and an explicit limit overrides
# model maxTokens/max_completion_tokens parameters
mkdir -p "$T/tokfin/conf" "$T/tokfin/data/sessions" "$T/tokfin/mock" "$T/tokfin/proj" "$T/tokfin/tmp"
cat > "$T/tokfin/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
model_settings "m" '{"maxTokens":99,"maxCompletionTokens":77}'
EOF
cat > "$T/tokfin/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"FINISH-LENGTH"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"length","usage":{"prompt_tokens":5,"completion_tokens":2}}]}
data: [DONE]
SSE
(
	cd "$T/tokfin/proj" || exit 1
	TMPDIR="$T/tokfin/tmp" PONY_KEEP_TMP=1 \
		PONY_HOME="$T/tokfin/conf" PONY_DATA_DIR="$T/tokfin/data" \
		PONY_SESSIONS_DIR="$T/tokfin/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --max-tokens-out 100 \
		--mock-dir "$T/tokfin/mock" -p "finish length test" \
		> "$T/tokfin/out.txt" 2>&1
)
assert_contains "max-tokens-out: finish_reason=length stops" "$T/tokfin/out.txt" "max tokens out (100)"
_tokfinreq=$(ls -t "$T"/tokfin/conf/cache/*/req.json 2>/dev/null | head -1)
assert_contains "max-tokens-out: limit overrides model maxTokens" "$_tokfinreq" '"max_tokens":100'
if grep -q '"max_tokens":99\|"max_completion_tokens":77' "$_tokfinreq"; then
	ko "max-tokens-out: model token params dropped for explicit limit"
else
	ok "max-tokens-out: model token params dropped for explicit limit"
fi

# ---------------------------------------------------------------------------
section "e2e: max-tokens-in limit and priority"

mkdir -p "$T/tinlim/conf" "$T/tinlim/data/sessions" "$T/tinlim/mock" "$T/tinlim/proj"
cat > "$T/tinlim/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_MAX_TOKENS_IN="off"
PONY_MAX_TOKENS_OUT="off"
PONY_MAX_TOOL_CALLS="off"
PONY_MAX_ITER="off"
EOF
cat > "$T/tinlim/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"IN-STEP"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/tinlim/proj" || exit 1
	PONY_HOME="$T/tinlim/conf" PONY_DATA_DIR="$T/tinlim/data" \
		PONY_SESSIONS_DIR="$T/tinlim/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --max-tokens-in 1 --max-tokens-out 1 \
		--max-tool-calls 1 --max-iter 1 --mock-dir "$T/tinlim/mock" \
		-p "input token limit test" > "$T/tinlim/out.txt" 2>&1
)
assert_eq "max-tokens-in: exit 0" "0" "$?"
assert_contains "max-tokens-in: stop note shown" "$T/tinlim/out.txt" "max tokens in (1)"
if grep -q 'IN-STEP\|max tokens out\|max tool calls\|max iterations' "$T/tinlim/out.txt"; then
	ko "max-tokens-in: stops before generation with highest priority"
else
	ok "max-tokens-in: stops before generation with highest priority"
fi
_tinsess=$(ls "$T"/tinlim/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_incount=$(grep -c '"role":"assistant"' "$_tinsess" 2>/dev/null)
assert_eq "max-tokens-in: no assistant message generated" "0" "$_incount"

# provider usage (prompt_tokens) is checked after generation too
mkdir -p "$T/tinpost/conf" "$T/tinpost/data/sessions" "$T/tinpost/mock" "$T/tinpost/proj"
cat > "$T/tinpost/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_MAX_TOKENS_IN="off"
PONY_MAX_TOKENS_OUT="off"
PONY_MAX_TOOL_CALLS="off"
PONY_MAX_ITER="off"
EOF
cat > "$T/tinpost/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"USED-IN"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop","usage":{"prompt_tokens":200000,"completion_tokens":5}}]}
data: [DONE]
SSE
(
	cd "$T/tinpost/proj" || exit 1
	PONY_HOME="$T/tinpost/conf" PONY_DATA_DIR="$T/tinpost/data" \
		PONY_SESSIONS_DIR="$T/tinpost/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --max-tokens-in 100000 --max-tokens-out 1 \
		--max-tool-calls 1 --max-iter 1 --mock-dir "$T/tinpost/mock" \
		-p "input token usage test" > "$T/tinpost/out.txt" 2>&1
)
assert_contains "max-tokens-in: provider usage stops after response" "$T/tinpost/out.txt" "max tokens in (100000)"
if grep -q 'max tokens out\|max tool calls\|max iterations' "$T/tinpost/out.txt"; then
	ko "max-tokens-in: provider usage has highest priority"
else
	ok "max-tokens-in: provider usage has highest priority"
fi
_tinpostsess=$(ls "$T"/tinpost/data/sessions/*.output.jsonl 2>/dev/null | head -1)
assert_eq "max-tokens-in: post-usage assistant message persisted" "1" \
	"$(grep -c '"role":"assistant"' "$_tinpostsess" 2>/dev/null)"

# ---------------------------------------------------------------------------
section "unit: limits request scope and btw submit routing"

mkdir -p "$T/limunit/tmp" "$T/limunit/mock"
cat > "$T/limunit/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"ONE"},"finish_reason":null}]}
data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}
data: [DONE]
SSE
cp "$T/limunit/mock/001.sse" "$T/limunit/mock/002.sse"
cat > "$T/limunit/test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/mode.sh"
. "$PN_TEST_SRC/lib/llm.sh"
. "$PN_TEST_SRC/lib/tui.sh"
. "$PN_TEST_SRC/lib/agent.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/limunit/tmp"
PN_PROVIDER_KIND=mock
PONY_PROVIDER=mock
PONY_MODEL=m
PONY_SYSTEM_PROMPT=small
PONY_AGENTS=off
PONY_SKILLS=off
PONY_COMPACT=off
PONY_MOCK_DIR="$T/limunit/mock"
PONY_MAX_TOKENS_IN=off
PONY_MAX_TOKENS_OUT=off
PONY_MAX_TOOL_CALLS=off
PONY_MAX_ITER=off
export PN_AWK PN_CACHE PN_PROVIDER_KIND PONY_PROVIDER PONY_MODEL \
	PONY_SYSTEM_PROMPT PONY_AGENTS PONY_SKILLS PONY_COMPACT PONY_MOCK_DIR \
	PONY_MAX_TOKENS_IN PONY_MAX_TOKENS_OUT PONY_MAX_TOOL_CALLS PONY_MAX_ITER
model_params_write() { printf '{}\n' > "\$1"; }
compact_maybe() { return 1; }
bg_collect() { PN_BG_COLLECTED=0; return 0; }
compact_reset() { :; }
tui_note() { :; }
tui_turn_stats() { printf 'STATS in=%s out=%s\n' "\$PN_LAST_IN_TOKENS" "\$PN_LAST_OUT_TOKENS"; }
tui_stream_error() { :; }
msg_count() { wc -l < "\$PN_CACHE/messages.jsonl" | tr -d ' '; }
msg_append() { printf '%s\n' "\$1" >> "\$PN_CACHE/messages.jsonl"; }
agent_run_tools() { :; }
: > "\$PN_CACHE/messages.jsonl"
: > "\$PN_CACHE/tools.schemas.jsonl"
printf '%s\n' '{"role":"user","content":"hi"}' > "\$PN_CACHE/messages.jsonl"
PONY_MAX_TOKENS_OUT=5
agent_turn
printf 'MAX1=%s\n' "\$(grep -o '"max_tokens":[0-9]*' "\$PN_CACHE/req.json")"
printf 'STREAMOPT=%s\n' "\$(grep -o '"stream_options":{[^}]*}' "\$PN_CACHE/req.json" | head -1)"
PONY_MAX_TOKENS_OUT=off
agent_turn
if grep -q '"max_tokens"' "\$PN_CACHE/req.json"; then echo 'STALE_MAX=yes'; else echo 'STALE_MAX=no'; fi
printf '0\n' > "\$PN_CACHE/mock_turn"
PN_REQ_MAX_TOKENS=7
tui_btw "side question" >/dev/null 2>&1
if grep -q '"max_tokens"' "\$PN_CACHE/req.json"; then echo 'BTW_STALE=yes'; else echo 'BTW_STALE=no'; fi
EOF
$PN_SH "$T/limunit/test.sh" > "$T/limunit/out.txt" 2>&1
assert_contains_fixed "limits: agent request carries max_tokens" "$T/limunit/out.txt" 'MAX1="max_tokens":5'
assert_contains_fixed "limits: no stale max_tokens after limit off" "$T/limunit/out.txt" "STALE_MAX=no"
assert_contains_fixed "limits: btw ignores stale max_tokens override" "$T/limunit/out.txt" "BTW_STALE=no"
assert_contains_fixed "limits: openai request asks for stream usage" "$T/limunit/out.txt" 'STREAMOPT="stream_options":{"include_usage":true}'
if grep -qE 'STATS in=\?|out=\?' "$T/limunit/out.txt"; then
	ko "stats: counters work without provider usage"
else
	ok "stats: counters work without provider usage"
fi

cat > "$T/unit-tmp/submit-test.sh" <<EOF
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/tui.sh"
agent_user_message() { printf 'AGENT_USER:%s\n' "\$1"; }
agent_turn() { printf 'AGENT_TURN\n'; }
tui_btw() { printf 'BTW:%s\n' "\$1"; }
PONY_MODE=btw
tui_submit_line "hello"
PONY_MODE=build
tui_submit_line "world"
PONY_MODE=btw
tui_edit_message() { printf 'edited'; }
printf 'cmd:'
tui_cmd_editor "/editor"
EOF
$PN_SH "$T/unit-tmp/submit-test.sh" > "$T/unit-tmp/submit-test.out" 2>&1
assert_contains_fixed "tui: btw mode submit uses side question" "$T/unit-tmp/submit-test.out" "BTW:hello"
assert_contains_fixed "tui: build mode submit starts agent turn" "$T/unit-tmp/submit-test.out" "AGENT_USER:world"
assert_contains_fixed "tui: /editor in btw mode uses side question" "$T/unit-tmp/submit-test.out" "cmd:BTW:edited"

# ---------------------------------------------------------------------------
section "unit+e2e: system prompts registry, switching and state"

mkdir -p "$T/sys/conf/systems" "$T/sys/data/sessions" "$T/sys/proj" "$T/sys/tmp" "$T/sys/mock"
cat > "$T/sys/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
EOF
cat > "$T/sys/conf/systems/custom_one.md" <<'EOF'
CUSTOM SYSTEM PROMPT
EOF
cat > "$T/sys/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"SYS-OK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
sys_run() {
	(
		cd "$T/sys/proj" || exit 1
		PONY_HOME="$T/sys/conf" PONY_DATA_DIR="$T/sys/data" \
			PONY_SESSIONS_DIR="$T/sys/data/sessions" TMPDIR="$T/sys/tmp" \
			$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/sys/mock" "$@"
	)
}
sys_run --list-system-prompts > "$T/sys/list.txt" 2>&1
assert_contains_fixed "systems: list includes none at index 0" "$T/sys/list.txt" "0 | none | builtin |"
assert_contains_fixed "systems: list includes small at index 1" "$T/sys/list.txt" "1 | small | builtin |"
assert_contains_fixed "systems: list includes medium at index 2" "$T/sys/list.txt" "2 | medium | builtin |"
assert_contains_fixed "systems: list includes full at index 3" "$T/sys/list.txt" "3 | full | builtin |"
assert_contains_fixed "systems: list includes custom prompt" "$T/sys/list.txt" "4 | custom_one | custom |"
sys_run -lsp > "$T/sys/list-alias.txt" 2>&1
assert_contains_fixed "systems: -lsp alias lists prompts" "$T/sys/list-alias.txt" "1 | small | builtin |"
sys_run -sp 2 -p "select by index" > "$T/sys/out-index.txt" 2>&1
assert_eq "systems: -sp index exits 0" "0" "$?"
assert_contains "systems: -sp index answer delivered" "$T/sys/out-index.txt" "SYS-OK"
_syssess=$(ls -t "$T"/sys/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_sysstate="${_syssess%.output.jsonl}.state"
assert_contains_fixed "systems: selected prompt saved in state" "$_sysstate" "export PONY_SYSTEM_PROMPT='medium'"
_sysid=${_syssess##*/}
_sysid=${_sysid%.output.jsonl}
sys_run -s "$_sysid" -sp custom_one -p "select custom" > "$T/sys/out-custom.txt" 2>&1
assert_eq "systems: -sp custom rejects/accepts selection" "0" "$?"
assert_contains_fixed "systems: custom prompt saved in state" "$_sysstate" "export PONY_SYSTEM_PROMPT='custom_one'"
sys_run --state "$_sysid" > "$T/sys/state-show.txt" 2>&1
assert_contains_fixed "systems: selected prompt survives resume without flag" "$T/sys/state-show.txt" "export PONY_SYSTEM_PROMPT='custom_one'"
sys_run --system-prompt nope -p "bad" > "$T/sys/bad.txt" 2>&1
_badsys_rc=$?
if [ "$_badsys_rc" -eq 2 ] && grep -q 'unknown system prompt: nope' "$T/sys/bad.txt"; then
	ok "systems: invalid CLI prompt fails with rc 2"
else
	ko "systems: invalid CLI prompt fails with rc 2 (rc=$_badsys_rc)"
fi
cat > "$T/sys/tui.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/systems.sh"
. "$PN_TEST_SRC/lib/llm.sh"
. "$PN_TEST_SRC/lib/tui.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/sys/tmp"; PN_HOME="$PN_TEST_SRC"
PONY_HOME="$T/sys/conf"; PN_C_DIM=""; PN_C_RESET=""
export PN_AWK PN_CACHE PN_HOME PONY_HOME PN_C_DIM PN_C_RESET
pn_state_save_session() { :; }
pn_export_pony_env() { :; }
systems_list > "$PN_CACHE/tui-systems.txt"
tui_cmd_system "/system medium" > "$PN_CACHE/tui-system-out.txt" 2>&1
printf 'SEL=[%s] RT=%s\n' "$PONY_SYSTEM_PROMPT" "$PN_RT_SYSTEM_SET" >> "$PN_CACHE/tui-system-out.txt"
tui_cmd_system "/system 0" >> "$PN_CACHE/tui-system-out.txt" 2>&1
printf 'NONE=[%s]\n' "$PONY_SYSTEM_PROMPT" >> "$PN_CACHE/tui-system-out.txt"
llm_system_prompt > "$PN_CACHE/none-prompt.txt"
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/sys/tui.sh" > "$T/sys/tui-out.txt" 2>&1
assert_contains_fixed "systems: /system selects by id" "$T/sys/tmp/tui-system-out.txt" "SEL=[medium] RT=1"
assert_contains_fixed "systems: /system 0 selects none" "$T/sys/tmp/tui-system-out.txt" "NONE=[none]"
if grep -q 'Understand, act, verify' "$T/sys/tmp/none-prompt.txt"; then
	ko "systems: none omits built-in base prompt"
else
	ok "systems: none omits built-in base prompt"
fi
assert_contains_fixed "systems: /systems includes medium" "$T/sys/tmp/tui-systems.txt" "2 | medium | builtin |"

# ---------------------------------------------------------------------------
section "unit: prompts match builtin tools"

mkdir -p "$T/prompt-tools"
cat > "$T/prompt-tools/check.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/tools.sh"
. "$PN_TEST_SRC/lib/mode.sh"
. "$PN_TEST_SRC/lib/systems.sh"
. "$PN_TEST_SRC/lib/llm.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$T/prompt-tools"
PN_HOME="$PN_TEST_SRC"
PONY_HOME="$T/prompt-tools/home"
export PN_AWK PN_CACHE PN_HOME PONY_HOME
PONY_SYSTEM_PROMPT="small"
PONY_AGENTS=off
PONY_SKILLS=off
PONY_MODE=build
export PONY_SYSTEM_PROMPT PONY_AGENTS PONY_SKILLS PONY_MODE
tools_register_builtins
tools_finalize >/dev/null 2>&1
llm_system_prompt > "$PN_CACHE/effective-build.txt"
PN_TOOLS_ENABLED="read ls grep glob"
llm_system_prompt > "$PN_CACHE/effective-notools-disabled.txt"
PN_TOOLS_ENABLED=""
llm_system_prompt > "$PN_CACHE/effective-notools.txt"
PN_TOOLS_ENABLED="read write"
mkdir -p "$T/prompt-tools/home/systems"
printf 'CUSTOM BASE\n' > "$T/prompt-tools/home/systems/custom.md"
PONY_SYSTEM_PROMPT="custom"
llm_system_prompt > "$PN_CACHE/effective-custom.txt"
PONY_SYSTEM_PROMPT="full"
PONY_MODE=plan
llm_system_prompt > "$PN_CACHE/mode-plan.txt"
PONY_MODE=btw
llm_system_prompt > "$PN_CACHE/mode-btw.txt"
PONY_MODE=build
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/prompt-tools/check.sh" >/dev/null 2>&1
_missing_tools=""
for _ptool in $(cut -f1 "$T/prompt-tools/toolreg" 2>/dev/null); do
	if ! grep -qF "\"name\":\"$_ptool\"" "$T/prompt-tools/tools.schemas.jsonl" 2>/dev/null; then
		_missing_tools="$_missing_tools $_ptool"
	fi
done
if [ -z "$_missing_tools" ]; then
	ok "prompts: tool schemas include every builtin tool"
else
	ko "prompts: tool schemas missing tools:$_missing_tools"
fi
_eff_sz=$(wc -c < "$T/prompt-tools/effective-build.txt" | tr -d ' ')
_schema_sz=$(wc -c < "$T/prompt-tools/tools.schemas.jsonl" 2>/dev/null | tr -d ' ')
_plan_sz=$(wc -c < "$PN_TEST_SRC/prompts/plan.md" | tr -d ' ')
if [ "${_eff_sz:-0}" -gt 0 ] && [ "$_eff_sz" -le 1400 ] && [ "${_plan_sz:-0}" -le 700 ]; then
	ok "prompts: effective system/plan prompts stay compact"
else
	ko "prompts: effective system/plan prompts too large ($_eff_sz/$_plan_sz bytes)"
fi
if [ "${_schema_sz:-0}" -gt 0 ] && [ "$_schema_sz" -le 6600 ]; then
	ok "prompts: tool schemas stay compact (<= 6600 bytes)"
else
	ko "prompts: tool schemas too large ($_schema_sz bytes)"
fi
if ! grep -q '<tools>' "$T/prompt-tools/effective-notools-disabled.txt" && \
	grep -q '<rules>' "$T/prompt-tools/effective-notools.txt" && \
	! grep -q 'Verify edits with exec' "$T/prompt-tools/effective-notools.txt" && \
	! grep -q 'Messages: `message` tool' "$T/prompt-tools/effective-notools-disabled.txt"; then
	ok "prompts: disabled/empty tools omit tool-specific rules"
else
	ko "prompts: disabled/empty tool rules leak"
fi
if ! grep -q '<tools>' "$T/prompt-tools/effective-custom.txt" && \
	grep -q 'CUSTOM BASE' "$T/prompt-tools/effective-custom.txt" && \
	! grep -q 'Understand, act, verify' "$T/prompt-tools/effective-custom.txt"; then
	ok "prompts: custom system prompt replaces built-in base"
else
	ko "prompts: custom system prompt handling broken"
fi
if grep -qF 'Auto-create skills for repeatable multi-step workflows' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF 'Auto-create extensions when a reusable tool' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF 'Hot-reload yourself after editing the active system prompt' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF 'meta-harness' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF 'dsh' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF 'omp' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF 'bb' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF 'pony` itself is ultra-light, smart, self-modifying, max-portable' "$PN_TEST_SRC/prompts/full.md"; then
	ok "prompts: full template covers skill/extension auto-creation and hot reload"
else
	ko "prompts: full template covers skill/extension auto-creation and hot reload"
fi
if grep -qF 'Manage external harnesses' "$PN_TEST_SRC/prompts/medium.md" && \
	grep -qF 'ultra-light, smart, self-modifying, maximally portable harness' "$PN_TEST_SRC/prompts/medium.md" && \
	grep -qF 'For swarms' "$PN_TEST_SRC/prompts/medium.md" && \
	grep -qF 'dsh' "$PN_TEST_SRC/prompts/medium.md" && \
	grep -qF 'omp' "$PN_TEST_SRC/prompts/medium.md" && \
	grep -qF 'bb' "$PN_TEST_SRC/prompts/medium.md" && \
	! grep -qF 'Auto-create skills for repeatable' "$PN_TEST_SRC/prompts/medium.md" && \
	! grep -qF 'Auto-create extensions when a reusable' "$PN_TEST_SRC/prompts/medium.md"; then
	ok "prompts: medium matches full without skill/extension auto-creation"
else
	ko "prompts: medium matches full without skill/extension auto-creation"
fi
if grep -qF '$PONY_HOME/skills/<name>/SKILL.md' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF '$PONY_HOME/extensions/<name>.sh' "$PN_TEST_SRC/prompts/full.md" && \
	grep -qF '$PONY_HOME/skills/<name>/SKILL.md' "$PN_TEST_SRC/prompts/medium.md" && \
	grep -qF '$PONY_HOME/extensions/<name>.sh' "$PN_TEST_SRC/prompts/medium.md"; then
	ok "prompts: full and medium include skill/extension creation paths"
else
	ko "prompts: full and medium missing skill/extension creation paths"
fi
if grep -qF 'Manage external harnesses' "$T/prompt-tools/mode-plan.txt" && \
	grep -qF 'Current mode: PLAN' "$T/prompt-tools/mode-plan.txt" && \
	grep -qF 'Mode rules override conflicting base-prompt instructions' "$T/prompt-tools/mode-plan.txt"; then
	ok "prompts: plan mode keeps selected base with override rules"
else
	ko "prompts: plan mode keeps selected base with override rules"
fi
if grep -qF 'Manage external harnesses' "$T/prompt-tools/mode-btw.txt" && \
	grep -qF 'Current mode: BTW' "$T/prompt-tools/mode-btw.txt"; then
	ok "prompts: btw mode keeps selected base with btw override"
else
	ko "prompts: btw mode keeps selected base with btw override"
fi
if grep -q 'write.*edit.*patch' "$PN_TEST_SRC/prompts/plan.md" && \
	grep -q 'First clarify the goal' "$PN_TEST_SRC/prompts/plan.md" && \
	grep -q 'research code/docs/options' "$PN_TEST_SRC/prompts/plan.md" && \
	grep -q 'predict consequences' "$PN_TEST_SRC/prompts/plan.md" && \
	grep -q 'Mode rules override conflicting base-prompt instructions' "$PN_TEST_SRC/prompts/plan.md" && \
	grep -q 'No tools are available' "$PN_TEST_SRC/prompts/btw.md"; then
	ok "prompts: plan/btw prompts match disabled tools"
else
	ko "prompts: plan/btw prompts match disabled tools"
fi
if grep -q 'multimodal media' "$T/prompt-tools/tools.schemas.jsonl" && \
	grep -q 'image/audio/video/PDF' "$T/prompt-tools/effective-build.txt"; then
	ok "prompts: model is told read supports media modalities"
else
	ko "prompts: model is told read supports media modalities"
fi
if grep -q '`pony`: runtime control' "$T/prompt-tools/effective-build.txt"; then
	ok "prompts: internal pony tool rule present"
else
	ko "prompts: internal pony tool rule missing"
fi
if grep -q '"name":"message"' "$T/prompt-tools/tools.schemas.jsonl" && \
	grep -q '"name":"globals"' "$T/prompt-tools/tools.schemas.jsonl"; then
	ok "prompts: message/globals tools registered"
else
	ko "prompts: message/globals tools missing"
fi
if grep -Fq 'Messages: `message` tool targets self/id/index/latest' "$T/prompt-tools/effective-build.txt" && \
	grep -Fq 'Incoming events interrupt as `[from <id>] <text>`' "$T/prompt-tools/effective-build.txt" && \
	grep -Fq '`globals`: PONY_* variables' "$T/prompt-tools/effective-build.txt"; then
	ok "prompts: message/globals runtime rules present"
else
	ko "prompts: message/globals runtime rules missing"
fi
_pony_params=$(awk -F "$PN_TAB" '$1 == "pony" { print $3; exit }' "$T/prompt-tools/toolreg")
if printf '%s' "$_pony_params" | grep -q '"send"' && \
	printf '%s' "$_pony_params" | grep -q '"ps"'; then
	ok "prompts: pony tool schema exposes send/ps internal actions"
else
	ko "prompts: pony tool schema missing internal actions"
fi

# ---------------------------------------------------------------------------
section "unit: /reload and /title"

mkdir -p "$T/reload/conf/extensions" "$T/reload/data/sessions" "$T/reload/tmp" "$T/reload/proj"
cat > "$T/reload/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m1"
PONY_COLOR="never"
PONY_SKILLS="off"
provider_register mp mock "http://127.0.0.1:9/v1/chat/completions" "SECRET-KEY-XYZ" 5 "fast local mock"
model_register m1 mp "wire1" 1000 100 "compact model"
model_variant m1 low '{"reasoningEffort":"low"}'
EOF
cat > "$T/reload/conf/extensions/ext1.sh" <<'EOF'
tool_register foo "foo tool" '{"type":"object","properties":{},"required":[]}'
tool_foo() { printf 'foo\n'; }
hook_system_prompt() { printf '\n\nRELOAD-HOOK-ONE\n'; }
EOF
cat > "$T/reload/pony.conf.new" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m2"
PONY_COLOR="never"
PONY_SKILLS="off"
provider_register mp mock "http://127.0.0.1:9/v1/chat/completions" "SECRET-KEY-XYZ" 5 "fast local mock"
model_register m1 mp "wire1" 1000 100 "compact model"
model_register m2 mp "wire2" 1000 100 "second model"
model_variant m1 low '{"reasoningEffort":"low"}'
model_variant m1 high '{"reasoningEffort":"high"}'
model_variant m2 off '{"reasoningEffort":"none"}'
EOF
cat > "$T/reload/ext2.sh" <<'EOF'
tool_register bar "bar tool" '{"type":"object","properties":{},"required":[]}'
tool_bar() { printf 'bar\n'; }
hook_system_prompt() { printf '\n\nRELOAD-HOOK-TWO\n'; }
EOF
cat > "$T/reload/reload-test.sh" <<'EOF'
#!/bin/sh
T=${T:?}
PN_HOME=${PN_TEST_SRC:?}
PN_LIB="$PN_HOME/lib"
PN_AWK="$PN_LIB/awk"
PN_CACHE="$T/reload/tmp"
mkdir -p "$PN_CACHE"
PONY_HOME="$T/reload/conf"
PONY_DATA_DIR="$T/reload/data"
PONY_SESSIONS_DIR="$T/reload/data/sessions"
export PN_HOME PN_LIB PN_AWK PN_CACHE PONY_HOME PONY_DATA_DIR PONY_SESSIONS_DIR
for _f in util json systems config registry tools skills mode llm session compact goal tui agent; do
	. "$PN_LIB/$_f.sh"
done
config_load
llm_system_prompt > "$T/reload/hook-before.out"
tool_enabled pony && printf 'has_pony=yes\n'
printf 'initial=%s tools0=%s\n' "$PONY_MODEL" "$(tool_names)"
config_switch_model 1
config_switch_variant low
mode_set plan >/dev/null
limit_set_field max-iter 7
printf 'runtime=%s variant=%s mode=%s limit=%s\n' "$PONY_MODEL" "$PONY_VARIANT" "$PONY_MODE" "$PONY_MAX_ITER"
printf 'child_runtime=%s\n' "$(/bin/sh -c 'printf "%s|%s|%s|%s|%s" "$PONY_MODEL" "$PONY_PROVIDER" "$PONY_MODE" "${PONY_VARIANT:-}" "$PONY_MAX_ITER"')"
printf 'child_key=[%s]\n' "$(/bin/sh -c 'printf "%s" "${PONY_API_KEY:-}"')"
config_list_providers > "$T/reload/list-providers.out" 2>&1
config_list_models > "$T/reload/list-models.out" 2>&1
printf '%s' '{"action":"providers"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-providers.out" 2>&1
printf '%s' '{"action":"models"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-models.out" 2>&1
printf '%s' '{"action":"params"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-params.out" 2>&1
cp "$T/reload/pony.conf.new" "$T/reload/conf/pony.conf"
rm -f "$T/reload/conf/extensions/ext1.sh"
cp "$T/reload/ext2.sh" "$T/reload/conf/extensions/ext2.sh"
if config_reload; then
	printf 'reload_ok=1\n'
else
	printf 'reload_ok=0\n'
fi
llm_system_prompt > "$T/reload/hook-after.out"
printf 'after_model=%s variant=%s mode=%s limit=%s tools=%s\n' \
	"$PONY_MODEL" "$PONY_VARIANT" "$PONY_MODE" "$PONY_MAX_ITER" "$(tool_names)"
model_has_variant m2 off && printf 'm2_off=yes\n'
model_has_variant m1 high && printf 'm1_high=yes\n'
printf '%s' '{"action":"status"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-status.out" 2>&1
printf '%s' '{"action":"variant","value":"high"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-variant.out" 2>&1
printf 'tool_var=%s\n' "$PONY_VARIANT"
printf '%s' '{"action":"mode","value":"build"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-mode.out" 2>&1
printf 'tool_mode=%s\n' "$PONY_MODE"
printf '%s' '{"action":"model","value":"m2"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-model.out" 2>&1
printf 'tool_model=%s\n' "$PONY_MODEL"
printf '%s' '{"action":"reload"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-reload.out" 2>&1
printf 'tool_reload_ok=%s\n' "$?"
printf '%s' '{"action":"bogus"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-bogus.out" 2>&1
printf 'tool_bogus_rc=%s\n' "$?"
printf '%s' '{"action":"ps"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-ps.out" 2>&1
printf 'tool_ps_rc=%s\n' "$?"
printf '%s\n' '{"type":"meta","version":1,"cwd":"/tmp","title":"send"}' > "$PONY_SESSIONS_DIR/tsend1.output.jsonl"
printf '%s' '{"action":"send","value":"tsend1 {\"event\":\"signal.cont\"}"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-send.out" 2>&1
printf 'tool_send_rc=%s\n' "$?"
tui_dispatch_line "/reload" > "$T/reload/dispatch-reload.out" 2>&1
PN_SESSION_FILE="$T/reload/sess.output.jsonl"
PN_SESSION_NAME=sess
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":""}' > "$PN_SESSION_FILE"
printf '%s' '{"action":"title","value":"Tool Title"}' > "$T/reload/tool-args.json"
tool_pony "$T/reload/tool-args.json" > "$T/reload/tool-title.out" 2>&1
printf 'tool_title_var=%s\n' "$PONY_TITLE"
printf 'child_title=[%s]\n' "$(/bin/sh -c 'printf "%s" "${PONY_TITLE:-}"')"
tui_dispatch_line "/title New Title" > "$T/reload/title-set.out" 2>&1
tui_dispatch_line "/title" > "$T/reload/title-show.out" 2>&1
# syntax error aborts reload and keeps current state
cp "$T/reload/conf/pony.conf" "$T/reload/pony.conf.good"
printf 'if then\n' > "$T/reload/conf/pony.conf"
config_reload > "$T/reload/bad.out" 2>&1
printf 'bad_rc=%s bad_model=%s\n' "$?" "$PONY_MODEL"
cp "$T/reload/pony.conf.good" "$T/reload/conf/pony.conf"
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/reload/reload-test.sh" > "$T/reload/out.txt" 2>&1
assert_contains "reload: initial config loaded" "$T/reload/out.txt" "initial=m1"
assert_contains_fixed "reload: runtime model/variant/mode captured" "$T/reload/out.txt" "runtime=m1 variant=low mode=plan limit=7"
assert_contains_fixed "reload: reload succeeds" "$T/reload/out.txt" "reload_ok=1"
assert_contains_fixed "reload: preserves runtime model/variant/mode/limit" "$T/reload/out.txt" "after_model=m1 variant=low mode=plan limit=7"
assert_contains_fixed "reload: child env reflects runtime switches" "$T/reload/out.txt" "child_runtime=m1|mp|plan|low|7"
assert_contains_fixed "reload: child env hides API key" "$T/reload/out.txt" "child_key=[]"
_after_tools=$(sed -n 's/^after_model=.* tools=//p' "$T/reload/out.txt")
case " $_after_tools " in
	*" bar "*) _has_bar=1 ;;
	*) _has_bar=0 ;;
esac
case " $_after_tools " in
	*" foo "*) _has_foo=1 ;;
	*) _has_foo=0 ;;
esac
if [ "$_has_bar" = 1 ] && [ "$_has_foo" = 0 ]; then
	ok "reload: tools reloaded (new bar present, removed foo gone)"
else
	ko "reload: tools reloaded (new bar present, removed foo gone)"
fi
assert_contains_fixed "reload: new model variants registered" "$T/reload/out.txt" "m2_off=yes"
assert_contains_fixed "reload: changed model variants registered" "$T/reload/out.txt" "m1_high=yes"
if grep -qF 'RELOAD-HOOK-ONE' "$T/reload/hook-before.out" && \
	! grep -qF 'RELOAD-HOOK-TWO' "$T/reload/hook-before.out"; then
	ok "hook_system_prompt: initial extension hook active"
else
	ko "hook_system_prompt: initial extension hook active"
fi
if grep -qF 'RELOAD-HOOK-TWO' "$T/reload/hook-after.out" && \
	! grep -qF 'RELOAD-HOOK-ONE' "$T/reload/hook-after.out"; then
	ok "hook_system_prompt: reload replaces removed extension hook"
else
	ko "hook_system_prompt: reload replaces removed extension hook"
fi
assert_contains_fixed "/reload command reports reload" "$T/reload/dispatch-reload.out" "reloaded:"
assert_contains "/title sets session title" "$T/reload/sess.output.jsonl" '"title":"New Title"'
assert_contains_fixed "/title with no args shows current title" "$T/reload/title-show.out" "export PONY_TITLE='New Title'"
assert_contains_fixed "tool: pony registered as builtin tool" "$T/reload/out.txt" "has_pony=yes"
assert_contains_fixed "lists: provider comment exposed" "$T/reload/list-providers.out" "fast local mock"
assert_contains_fixed "lists: model comment exposed" "$T/reload/list-models.out" "compact model"
if grep -qF 'SECRET-KEY-XYZ' "$T/reload/list-providers.out" "$T/reload/list-models.out" "$T/reload/tool-providers.out" "$T/reload/tool-models.out" "$T/reload/tool-params.out" 2>/dev/null; then
	ko "lists: API key is not leaked"
else
	ok "lists: API key is not leaked"
fi
assert_contains_fixed "tool: provider list includes comment" "$T/reload/tool-providers.out" "fast local mock"
assert_contains_fixed "tool: model list includes comment" "$T/reload/tool-models.out" "compact model"
assert_contains_fixed "tool: params returns effective model parameters" "$T/reload/tool-params.out" '"reasoning_effort":"low"'
assert_contains_fixed "tool: status reports runtime state" "$T/reload/tool-status.out" "export PONY_MODEL='m1'"
assert_contains_fixed "tool: status reports variant" "$T/reload/tool-status.out" "export PONY_VARIANT='low'"
assert_contains_fixed "tool: switches variant" "$T/reload/out.txt" "tool_var=high"
assert_contains_fixed "tool: switches mode" "$T/reload/out.txt" "tool_mode=build"
assert_contains_fixed "tool: switches model" "$T/reload/out.txt" "tool_model=m2"
assert_contains_fixed "tool: reload succeeds" "$T/reload/out.txt" "tool_reload_ok=0"
assert_contains_fixed "tool: reload output reports counts" "$T/reload/tool-reload.out" "reloaded: models="
assert_contains_fixed "tool: unknown action fails" "$T/reload/out.txt" "tool_bogus_rc=1"
assert_contains_fixed "tool: ps action reports process table" "$T/reload/tool-ps.out" "PID"
assert_contains_fixed "tool: ps action succeeds" "$T/reload/out.txt" "tool_ps_rc=0"
assert_contains_fixed "tool: send action appends input event" "$T/reload/data/sessions/tsend1.input.jsonl" '"event":"signal.cont"'
assert_contains_fixed "tool: send action succeeds" "$T/reload/out.txt" "tool_send_rc=0"
assert_contains_fixed "tool: title changes session title" "$T/reload/tool-title.out" "export PONY_TITLE='Tool Title'"
assert_contains_fixed "reload: PONY_TITLE exported to child process" "$T/reload/out.txt" "child_title=[Tool Title]"
assert_contains_fixed "reload: syntax error aborts cleanly" "$T/reload/out.txt" "bad_rc=1 bad_model=m2"
assert_contains "reload: syntax error reported" "$T/reload/bad.out" "syntax error"

# ---------------------------------------------------------------------------
section "unit: message and globals internal tools"

mkdir -p "$T/msg/sessions" "$T/msg/tmp"
cat > "$T/msg/test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/session.sh"
. "$PN_TEST_SRC/lib/tools.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_CACHE="$T/msg/tmp"
PONY_SESSIONS_DIR="$T/msg/sessions"; PONY_HOME="$T/msg"
PONY_MODEL=m; PONY_PROVIDER=mock; PONY_MAX_ITER=off
PN_SESSION_NAME=self1
PN_SESSION_FILE="$PONY_SESSIONS_DIR/self1.output.jsonl"
export PN_AWK PN_CACHE PONY_SESSIONS_DIR PONY_HOME PN_SESSION_NAME PN_SESSION_FILE
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"self"}' > "$PN_SESSION_FILE"
printf '%s\n' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"other"}' > "$PONY_SESSIONS_DIR/other2.output.jsonl"
printf '%s' '{"target":"self","text":"PRIVET","from":"agent"}' > "$PN_CACHE/a1.json"
tool_message "$PN_CACHE/a1.json" > "$PN_CACHE/out1" 2>&1
printf 'MSG_SELF=%s\n' "$(cat "$PONY_SESSIONS_DIR/self1.input.jsonl" 2>/dev/null)"
printf '%s' '{"target":"other2","text":"SECOND"}' > "$PN_CACHE/a2.json"
tool_message "$PN_CACHE/a2.json" > "$PN_CACHE/out2" 2>&1
printf 'MSG_OTHER=%s\n' "$(cat "$PONY_SESSIONS_DIR/other2.input.jsonl" 2>/dev/null)"
PN_SESSION_FILE=""
PONY_OUTPUT_FILE="$PONY_SESSIONS_DIR/self1.output.jsonl"
printf '%s' '{"target":"self","text":"CHILD_SELF"}' > "$PN_CACHE/a3.json"
tool_message "$PN_CACHE/a3.json" > "$PN_CACHE/out3" 2>&1
printf 'MSG_CHILD=%s\n' "$(tail -n 1 "$PONY_SESSIONS_DIR/self1.input.jsonl" 2>/dev/null)"
printf '%s' '{"target":"self","text":"NOFROM"}' > "$PN_CACHE/a4.json"
tool_message "$PN_CACHE/a4.json" > "$PN_CACHE/out4" 2>&1
printf 'MSG_NOFROM=%s\n' "$(tail -n 1 "$PONY_SESSIONS_DIR/self1.input.jsonl" 2>/dev/null)"
printf '%s' '{"action":"list"}' > "$PN_CACHE/g1.json"
tool_globals "$PN_CACHE/g1.json" > "$PN_CACHE/glist" 2>&1
printf '%s' '{"action":"get","name":"model"}' > "$PN_CACHE/g2.json"
tool_globals "$PN_CACHE/g2.json" > "$PN_CACHE/gget" 2>&1
printf '%s' '{"action":"set","name":"PONY_TEST_FLAG","value":"hello world"}' > "$PN_CACHE/g3.json"
tool_globals "$PN_CACHE/g3.json" > "$PN_CACHE/gset" 2>&1
printf 'CHILD_GLOBAL=[%s]\n' "$(/bin/sh -c 'printf "%s" "$PONY_TEST_FLAG"')"
printf '%s' '{"action":"set","name":"PONY_MAX_ITER","value":"7"}' > "$PN_CACHE/g4.json"
tool_globals "$PN_CACHE/g4.json" > "$PN_CACHE/glimit" 2>&1
printf '%s' '{"action":"unset","name":"PONY_TEST_FLAG"}' > "$PN_CACHE/g5.json"
tool_globals "$PN_CACHE/g5.json" > "$PN_CACHE/gunset" 2>&1
printf '%s' '{"action":"get","name":"PONY_TEST_FLAG"}' > "$PN_CACHE/g6.json"
tool_globals "$PN_CACHE/g6.json" > "$PN_CACHE/gafter" 2>&1 || :
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/msg/test.sh" > "$T/msg/out.txt" 2>&1
assert_contains_fixed "message: self target appends message.created" "$T/msg/out.txt" 'MSG_SELF={"event":"message.created","from":"agent","data":"PRIVET"}'
assert_contains_fixed "message: other pony target appends message.created" "$T/msg/out.txt" 'MSG_OTHER={"event":"message.created","from":"self1","data":"SECOND"}'
assert_contains_fixed "message: child-env self target resolves via PONY_OUTPUT_FILE" "$T/msg/out.txt" 'MSG_CHILD={"event":"message.created","from":"self1","data":"CHILD_SELF"}'
assert_contains_fixed "message: missing from injected from current session" "$T/msg/out.txt" 'MSG_NOFROM={"event":"message.created","from":"self1","data":"NOFROM"}'
assert_contains_fixed "globals: list includes runtime PONY_* vars" "$T/msg/tmp/glist" "export PONY_MODEL='m'"
assert_contains_fixed "globals: get resolves short name" "$T/msg/tmp/gget" "export PONY_MODEL='m'"
assert_contains_fixed "globals: set exports custom PONY_* value" "$T/msg/out.txt" "CHILD_GLOBAL=[hello world]"
assert_contains_fixed "globals: set updates runtime limit" "$T/msg/tmp/glimit" "export PONY_MAX_ITER='7'"
assert_contains_fixed "globals: unset reports removal" "$T/msg/tmp/gunset" "unset PONY_TEST_FLAG"
assert_contains_fixed "globals: get after unset reports unknown" "$T/msg/tmp/gafter" "unknown variable"

# ---------------------------------------------------------------------------
section "skills: progressive disclosure and bundled resources"
mkdir -p "$T/skills/home/skills/demo/references" \
	"$T/skills/home/skills/demo/assets" \
	"$T/skills/home/skills/demo/scripts" \
	"$T/skills/home/skill/legacy" \
	"$T/skills/data/sessions" "$T/skills/tmp" "$T/skills/proj" "$T/skills/out"
cat > "$T/skills/home/skill/legacy/SKILL.md" <<'EOF'
---
name: legacy
description: Legacy singular skill directory
---
LEGACY-BODY
EOF
cat > "$T/skills/home/skills/demo/SKILL.md" <<'EOF'
---
name: demo
description: >
  Demo skill description
  loaded from a folded YAML block.
---

# Demo Instructions

BODY-MARKER: follow the on-demand resources.
Read `references/guide.md` when needed and run `scripts/run.sh`.
EOF
printf 'REFERENCE-CONTENT\n' > "$T/skills/home/skills/demo/references/guide.md"
printf 'ASSET-CONTENT\n' > "$T/skills/home/skills/demo/assets/template.txt"
cat > "$T/skills/home/skills/demo/scripts/run.sh" <<'EOF'
#!/bin/sh
printf 'RUN-OUT:%s:%s\n' "$1" "$2"
EOF
printf 'OUTSIDE-CONTENT\n' > "$T/skills/home/skills/outside.txt"
ln -s "$T/skills/home/skills/outside.txt" "$T/skills/home/skills/demo/references/escape.md" 2>/dev/null || :
cat > "$T/skills/home/skills/flat.md" <<'EOF'
---
name: flat
description: Flat skill without a directory.
---
FLAT-BODY
EOF
cat > "$T/skills/unit.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$TMP"
. "$PN_TEST_SRC/lib/registry.sh"
. "$PN_TEST_SRC/lib/media.sh"
. "$PN_TEST_SRC/lib/tools.sh"
. "$PN_TEST_SRC/lib/skills.sh"
skills_scan
skills_prompt > "$OUT/prompt.out"
skills_list > "$OUT/list-tui.out" 2>&1
skill_get demo > "$OUT/get.out" 2>&1
skill_resources demo > "$OUT/list.out" 2>&1
skill_read demo references/guide.md > "$OUT/read.out" 2>&1
printf '%s' '{"id":"demo","action":"read","file":"assets/template.txt"}' > "$TMP/args.json"
tool_skill "$TMP/args.json" > "$OUT/tool-read.out" 2>&1
printf '%s' '{"id":"demo","action":"run","script":"scripts/run.sh","args":"one two"}' > "$TMP/args.json"
tool_skill "$TMP/args.json" > "$OUT/tool-run.out" 2>&1
printf 'RUN_RC=%s\n' "$?" >> "$OUT/tool-run.out"
printf '%s' '{"id":"demo","action":"read","path":"../outside.txt"}' > "$TMP/args.json"
tool_skill "$TMP/args.json" > "$OUT/traversal.out" 2>&1
printf 'TRAVERSAL_RC=%s\n' "$?" >> "$OUT/traversal.out"
printf '%s' '{"id":"demo","action":"read","path":"references/escape.md"}' > "$TMP/args.json"
tool_skill "$TMP/args.json" > "$OUT/symlink.out" 2>&1
printf 'SYMLINK_RC=%s\n' "$?" >> "$OUT/symlink.out"
skill_get flat > "$OUT/flat.out" 2>&1
EOF
(
	cd "$T/skills/proj" || exit 1
	PN_TEST_SRC="$PN_TEST_SRC" TMP="$T/skills/tmp" OUT="$T/skills/out" \
	HOME="$T/skills/home" PONY_HOME="$T/skills/home" \
	PONY_DATA_DIR="$T/skills/data" PONY_SESSIONS_DIR="$T/skills/data/sessions" \
	PONY_SKILLS="auto" PONY_SKILLS_DIRS="" \
	$PN_SH "$T/skills/unit.sh" > "$T/skills/unit.log" 2>&1
)
assert_eq "skills: unit harness exit 0" "0" "$?"
assert_contains_fixed "skills: catalog lists folded description" "$T/skills/out/prompt.out" "- demo: Demo skill description loaded from a folded YAML block."
assert_contains_fixed "skills: catalog lists flat skill" "$T/skills/out/prompt.out" "- flat: Flat skill without a directory."
if ! grep -qF 'legacy' "$T/skills/out/prompt.out"; then
	ok "skills: PONY_HOME/skill singular is excluded"
else
	ko "skills: PONY_HOME/skill singular is excluded"
fi
if grep -qF 'BODY-MARKER' "$T/skills/out/prompt.out"; then
	ko "skills: catalog does not include SKILL.md body"
else
	ok "skills: catalog does not include SKILL.md body"
fi
if grep -qF 'REFERENCE-CONTENT' "$T/skills/out/prompt.out"; then
	ko "skills: catalog does not include resource contents"
else
	ok "skills: catalog does not include resource contents"
fi
_sl_desc=$(sed -n '1p' "$T/skills/out/list-tui.out" | cut -d'|' -f4 | sed 's/^ //; s/ $//')
assert_eq "skills: /skills truncates description to 30 chars" "Demo skill description loaded " "$_sl_desc"
if grep -qF 'folded YAML block' "$T/skills/out/list-tui.out"; then
	ko "skills: /skills hides description tail"
else
	ok "skills: /skills hides description tail"
fi
assert_contains "skills: load returns SKILL.md body" "$T/skills/out/get.out" "BODY-MARKER"
assert_contains_fixed "skills: load lists resource names" "$T/skills/out/get.out" "references/guide.md"
assert_contains_fixed "skills: load lists asset names" "$T/skills/out/get.out" "assets/template.txt"
assert_contains_fixed "skills: load lists script names" "$T/skills/out/get.out" "scripts/run.sh"
if grep -qF 'REFERENCE-CONTENT' "$T/skills/out/get.out"; then
	ko "skills: load does not eagerly read resources"
else
	ok "skills: load does not eagerly read resources"
fi
assert_contains_fixed "skills: list returns resource names" "$T/skills/out/list.out" "references/guide.md"
if grep -qF 'REFERENCE-CONTENT' "$T/skills/out/list.out"; then
	ko "skills: list does not return resource contents"
else
	ok "skills: list does not return resource contents"
fi
assert_contains_fixed "skills: action=read returns selected resource" "$T/skills/out/tool-read.out" "ASSET-CONTENT"
assert_contains_fixed "skills: action=run executes script" "$T/skills/out/tool-run.out" "RUN-OUT:one:two"
assert_contains_fixed "skills: action=run returns exit 0" "$T/skills/out/tool-run.out" "RUN_RC=0"
assert_contains_fixed "skills: rejects path traversal" "$T/skills/out/traversal.out" "TRAVERSAL_RC=1"
assert_contains_fixed "skills: rejects symlink escape" "$T/skills/out/symlink.out" "SYMLINK_RC=1"
assert_contains "skills: symlink resource not read" "$T/skills/out/symlink.out" "resource not found"
assert_contains_fixed "skills: flat skill still loads body" "$T/skills/out/flat.out" "FLAT-BODY"
assert_contains_fixed "skills: flat skill has no bundled resources" "$T/skills/out/flat.out" "<skill_resources>"

# ---------------------------------------------------------------------------
section "env: PONY_* exports and secret isolation"
mkdir -p "$T/env/conf/secrets" "$T/env/proj" "$T/env/data/sessions" "$T/env/tmp"
cat > "$T/env/conf/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="envmodel"
PONY_API_KEY="sk-inline-secret"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_READ_MAX=12345
PONY_MAX_ITER=7
EOF
printf 'STORE_SECRET=stored-secret\n' > "$T/env/conf/secrets/global.env"
(
	cd "$T/env/proj" || exit 1
	PONY_HOME="$T/env/conf" PONY_DATA_DIR="$T/env/data" PONY_INPUT_FILE="$T/env/input" \
		PONY_SESSIONS_DIR="$T/env/data/sessions" TMPDIR="$T/env/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --model cli-model --mode plan --limit 3 \
			--exec 'printf "MODEL=%s|PROVIDER=%s|MODE=%s|READ=%s|ITER=%s|VER=%s|PID=%s|SDIR=%s|INP=%s|SFILE=%s|KEY=%s|STORE=%s\n" "$PONY_MODEL" "$PONY_PROVIDER" "$PONY_MODE" "$PONY_READ_MAX" "$PONY_MAX_ITER" "$PONY_VERSION" "$PONY_PID" "$PONY_SESSION_DIR" "$PONY_INPUT_FILE" "${PONY_OUTPUT_FILE:-}" "${PONY_API_KEY:-}" "${STORE_SECRET:-}"' \
			> "$T/env/out.txt" 2>&1
)
assert_eq "env: --exec exit 0" "0" "$?"
assert_contains_fixed "env: PONY_* exported to child process" "$T/env/out.txt" "MODEL=cli-model|PROVIDER=mock|MODE=plan|READ=12345|ITER=3|"
assert_contains "env: PONY_VERSION exported" "$T/env/out.txt" "|VER=0\\."
assert_contains "env: PONY_PID exported" "$T/env/out.txt" "|PID=[0-9][0-9]*|"
assert_contains_fixed "env: PONY_SESSION_DIR exported" "$T/env/out.txt" "|SDIR=$T/env/proj|"
assert_contains_fixed "env: PONY_INPUT_FILE exported" "$T/env/out.txt" "|INP=$T/env/input|"
assert_contains_fixed "env: PONY_OUTPUT_FILE exported" "$T/env/out.txt" "|SFILE=|"
if grep -qF 'KEY=sk-inline-secret' "$T/env/out.txt"; then
	ko "env: PONY_API_KEY is not exported to children"
else
	ok "env: PONY_API_KEY is not exported to children"
fi
if grep -qF 'STORE=stored-secret' "$T/env/out.txt"; then
	ko "env: stored secret is not exported globally"
else
	ok "env: stored secret is not exported globally"
fi

# ---------------------------------------------------------------------------
section "session: /revert removes last/N messages"
mkdir -p "$T/rev/sessions" "$T/rev/tmp" "$T/rev/proj"
cat > "$T/rev/unit.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"
PN_CACHE="$REV_TMP"
PN_SESSION_FILE="$REV_SESSIONS/sess.output.jsonl"
PONY_SESSIONS_DIR="$REV_SESSIONS"
compact_reset() { :; }
. "$PN_TEST_SRC/lib/session.sh"
. "$PN_TEST_SRC/lib/tui.sh"
. "$PN_TEST_SRC/lib/llm.sh"
PONY_PROVIDER=mock; PN_PROVIDER_KIND=mock; PONY_MODEL=m
PN_REQ_SYS=SYS; PN_REQ_TOOLS=""
printf '%s
' '{"type":"meta","version":1,"model":"m","provider":"mock","cwd":"/tmp","created":"2026-01-01T00:00:00Z","title":"rev"}' \
	'{"role":"user","content":"one"}' \
	'{"role":"assistant","content":"two"}' \
	'{"role":"user","content":"three"}' > "$PN_SESSION_FILE"
printf '%s
' '{"role":"user","content":"one"}' \
	'{"role":"assistant","content":"two"}' \
	'{"role":"user","content":"three"}' > "$PN_CACHE/messages.jsonl"
tui_dispatch_line "/revert" > "$REV_OUT/one.out" 2>&1
printf 'SESS_AFTER_ONE=%s\n' "$(wc -l < "$PN_SESSION_FILE" | tr -d ' ')" >> "$REV_OUT/one.out"
tui_dispatch_line "/revert 2" > "$REV_OUT/two.out" 2>&1
printf 'SESS_AFTER_TWO=%s MSGS_AFTER_TWO=%s\n' "$(wc -l < "$PN_SESSION_FILE" | tr -d ' ')" "$(wc -l < "$PN_CACHE/messages.jsonl" | tr -d ' ')" >> "$REV_OUT/two.out"
tui_dispatch_line "/revert 5" > "$REV_OUT/empty.out" 2>&1
tui_dispatch_line "/revert nope" > "$REV_OUT/bad.out" 2>&1
printf '%s\n' '{"role":"user","content":"AFTER-REVERT"}' >> "$PN_CACHE/messages.jsonl"
llm_build_request >/dev/null 2>&1 || :
cp "$PN_CACHE/req.json" "$REV_OUT/req-after-revert.json" 2>/dev/null || :
EOF
(
	cd "$T/rev/proj" || exit 1
	PN_TEST_SRC="$PN_TEST_SRC" REV_TMP="$T/rev/tmp" REV_SESSIONS="$T/rev/sessions" REV_OUT="$T/rev" \
		$PN_SH "$T/rev/unit.sh" > "$T/rev/unit.log" 2>&1
)
assert_eq "/revert: unit harness exit 0" "0" "$?"
assert_contains_fixed "/revert: default removes last message" "$T/rev/one.out" "reverted 1 message(s), 2 remaining"
assert_contains "revert: remaining transcript re-rendered" "$T/rev/one.out" "two"
if grep -qF 'three' "$T/rev/one.out"; then
	ko "revert: reverted message removed from screen output"
else
	ok "revert: reverted message removed from screen output"
fi
assert_contains_fixed "/revert: session file keeps header + remaining" "$T/rev/one.out" "SESS_AFTER_ONE=3"
assert_contains_fixed "/revert: N removes N messages" "$T/rev/two.out" "reverted 2 message(s), 0 remaining"
assert_contains_fixed "/revert: live and session messages emptied" "$T/rev/two.out" "SESS_AFTER_TWO=1 MSGS_AFTER_TWO=0"
assert_contains_fixed "revert: model request keeps new message" "$T/rev/req-after-revert.json" '"content":"AFTER-REVERT"'
if grep -qE '"content":"(one|two|three)"' "$T/rev/req-after-revert.json" 2>/dev/null; then
	ko "revert: reverted messages excluded from model request"
else
	ok "revert: reverted messages excluded from model request"
fi
assert_contains_fixed "/revert: empty history reported" "$T/rev/empty.out" "no messages to remove"
assert_contains_fixed "/revert: invalid count rejected" "$T/rev/bad.out" "invalid count"

# ---------------------------------------------------------------------------
section "e2e: unified ~/.pony defaults"
mkdir -p "$T/unified/home" "$T/unified/proj" "$T/unified/tmp"
(
	cd "$T/unified/proj" || exit 1
	unset PONY_HOME PONY_DATA_DIR PONY_SESSIONS_DIR PONY_HISTORY_FILE PONY_BG_DIR \
		PONY_SECRETS_DIR PONY_INPUT_FILE
	HOME="$T/unified/home" TMPDIR="$T/unified/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --exec \
		'printf "%s|%s|%s|%s\n" "$PONY_HOME" "$PONY_DATA_DIR" "$PONY_SESSIONS_DIR" "$PONY_HISTORY_FILE"' \
		> "$T/unified/out.txt" 2>&1
)
assert_eq "unified: --exec exit 0" "0" "$?"
assert_contains_fixed "unified: defaults resolve under ~/.pony" "$T/unified/out.txt" \
	"$T/unified/home/.pony|$T/unified/home/.pony|$T/unified/home/.pony/sessions|$T/unified/home/.pony/history"
(
	cd "$T/unified/proj" || exit 1
	unset PONY_HOME PONY_DATA_DIR PONY_SESSIONS_DIR PONY_HISTORY_FILE PONY_BG_DIR \
		PONY_SECRETS_DIR PONY_INPUT_FILE
	HOME="$T/unified/home" TMPDIR="$T/unified/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --init > "$T/unified/init.txt" 2>&1
)
assert_eq "unified: --init exit 0" "0" "$?"
for _ud in extensions skills secrets systems bg exports cache sessions; do
	if [ -d "$T/unified/home/.pony/$_ud" ]; then
		ok "unified: --init creates ~/.pony/$_ud"
	else
		ko "unified: --init creates ~/.pony/$_ud"
	fi
done
if [ -f "$T/unified/home/.pony/history" ] && [ -f "$T/unified/home/.pony/pony.conf" ]; then
	ok "unified: --init creates pony.conf and history under ~/.pony"
else
	ko "unified: --init creates pony.conf and history under ~/.pony"
fi
_ud_modes=""
for _ud in . extensions skills secrets systems bg exports cache sessions; do
	_m=$(stat -c %a "$T/unified/home/.pony/$_ud" 2>/dev/null)
	[ "$_m" = "700" ] || _ud_modes="$_ud_modes $_ud=$_m"
done
assert_eq "unified: all layout dirs are private (700)" "" "$_ud_modes"
if [ -f "$T/unified/home/.pony/providers.conf" ] && [ -f "$T/unified/home/.pony/models.conf" ]; then
	ok "unified: --init creates providers.conf and models.conf"
else
	ko "unified: --init creates providers.conf and models.conf"
fi
if [ -f "$T/unified/home/.pony/AGENTS.md" ] && grep -q 'You are pony' "$T/unified/home/.pony/AGENTS.md"; then
	ok "unified: --init creates micro AGENTS.md template"
else
	ko "unified: --init creates micro AGENTS.md template"
fi
_uf_modes=""
for _uf in pony.conf providers.conf models.conf AGENTS.md history; do
	_m=$(stat -c %a "$T/unified/home/.pony/$_uf" 2>/dev/null)
	[ "$_m" = "600" ] || _uf_modes="$_uf_modes $_uf=$_m"
done
assert_eq "unified: layout files are private (600)" "" "$_uf_modes"

# ---------------------------------------------------------------------------
section "e2e: --init creates PONY_HOME layout"
mkdir -p "$T/init/proj"
(
	cd "$T/init/proj" || exit 1
	PONY_HOME="$T/init/home" PONY_DATA_DIR="$T/init/data" \
		PONY_SESSIONS_DIR="$T/init/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --init > "$T/init/out1.txt" 2>&1
)
assert_eq "--init: exit 0" "0" "$?"
assert_contains_fixed "--init: reports created config" "$T/init/out1.txt" "$T/init/home/pony.conf (created)"
if cmp -s "$PN_TEST_SRC/config/pony.conf" "$T/init/home/pony.conf"; then
	ok "--init: config template copied"
else
	ko "--init: config template copied"
fi
if cmp -s "$PN_TEST_SRC/config/AGENTS.md" "$T/init/home/AGENTS.md" && grep -q 'You are pony' "$T/init/home/AGENTS.md"; then
	ok "--init: micro AGENTS.md template copied"
else
	ko "--init: micro AGENTS.md template copied"
fi
assert_eq "--init: AGENTS.md mode 600" "600" "$(stat -c %a "$T/init/home/AGENTS.md" 2>/dev/null)"
for _init_dir in extensions skills secrets systems; do
	if [ -d "$T/init/home/$_init_dir" ]; then
		ok "--init: creates $_init_dir directory"
	else
		ko "--init: creates $_init_dir directory"
	fi
done
assert_contains_fixed "--init: reports extensions dir" "$T/init/out1.txt" "$T/init/home/extensions (created)"
assert_contains_fixed "--init: reports skills dir" "$T/init/out1.txt" "$T/init/home/skills (created)"
assert_contains_fixed "--init: reports secrets dir" "$T/init/out1.txt" "$T/init/home/secrets (created)"
assert_contains_fixed "--init: reports systems dir" "$T/init/out1.txt" "$T/init/home/systems (created)"
assert_contains_fixed "--init: reports history file" "$T/init/out1.txt" "$T/init/data/history (created)"
if grep -qE '^(already exists:|created |extensions dir:|history file:)' "$T/init/out1.txt"; then
	ko "--init: old status labels removed"
else
	ok "--init: old status labels removed"
fi
_init_secrets_mode=$(stat -c %a "$T/init/home/secrets" 2>/dev/null)
assert_eq "--init: secrets dir is private (700)" "700" "$_init_secrets_mode"
printf '\n# user-marker\n' >> "$T/init/home/pony.conf"
chmod 755 "$T/init/home/extensions" "$T/init/home/secrets"
chmod 644 "$T/init/home/pony.conf" "$T/init/data/history"
(
	cd "$T/init/proj" || exit 1
	PONY_HOME="$T/init/home" PONY_DATA_DIR="$T/init/data" \
		PONY_SESSIONS_DIR="$T/init/data/sessions" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --init > "$T/init/out2.txt" 2>&1
)
assert_eq "--init: rerun exit 0" "0" "$?"
assert_contains_fixed "--init: existing config reported" "$T/init/out2.txt" "$T/init/home/pony.conf (fixed)"
assert_contains_fixed "--init: unchanged config reported as exist" "$T/init/out2.txt" "$T/init/home/providers.conf (exist)"
assert_contains_fixed "--init: repaired dir reported as fixed" "$T/init/out2.txt" "$T/init/home/extensions (fixed)"
assert_contains_fixed "--init: repaired history reported as fixed" "$T/init/out2.txt" "$T/init/data/history (fixed)"
assert_contains_fixed "--init: existing config preserved" "$T/init/home/pony.conf" "# user-marker"
assert_eq "--init: rerun enforces dir mode 700" "700" "$(stat -c %a "$T/init/home/extensions" 2>/dev/null)"
assert_eq "--init: rerun enforces secrets mode 700" "700" "$(stat -c %a "$T/init/home/secrets" 2>/dev/null)"
assert_eq "--init: rerun enforces config mode 600" "600" "$(stat -c %a "$T/init/home/pony.conf" 2>/dev/null)"
assert_eq "--init: rerun enforces history mode 600" "600" "$(stat -c %a "$T/init/data/history" 2>/dev/null)"

# ---------------------------------------------------------------------------
section "e2e: session cache dir, agent temp dir and prompt guidance"

mkdir -p "$T/tmptest/home" "$T/tmptest/data/sessions" "$T/tmptest/proj" \
	"$T/tmptest/mock" "$T/tmptest/tdir"
cat > "$T/tmptest/home/pony.conf" <<'EOF'
PONY_PROVIDER="mock"
PONY_MODEL="m"
PONY_COLOR="never"
PONY_SKILLS="off"
PONY_TMP="./rel-tmp/"
EOF
cat > "$T/tmptest/mock/001.sse" <<'SSE'
data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"TMP-OK"},"finish_reason":"stop"}]}
data: [DONE]
SSE
(
	cd "$T/tmptest/proj" || exit 1
	PONY_HOME="$T/tmptest/home" PONY_DATA_DIR="$T/tmptest/data" \
		PONY_SESSIONS_DIR="$T/tmptest/data/sessions" TMPDIR="$T/tmptest/tdir" \
		PONY_KEEP_TMP=1 \
		$PN_SH "$PN_TEST_SRC/bin/pony" --mock-dir "$T/tmptest/mock" -p "temp test" \
		> "$T/tmptest/out.txt" 2>&1
)
assert_eq "tmp: run exits 0" "0" "$?"
assert_contains "tmp: model output" "$T/tmptest/out.txt" "TMP-OK"
_tmpsess=$(ls "$T"/tmptest/data/sessions/*.output.jsonl 2>/dev/null | head -1)
_tmpid=""
[ -n "$_tmpsess" ] && _tmpid=${_tmpsess##*/} && _tmpid=${_tmpid%.output.jsonl}
_tmpcache="$T/tmptest/home/cache/$_tmpid"
_tmpagent="$T/tmptest/proj/rel-tmp/pony.$_tmpid"
if [ -n "$_tmpid" ] && [ -f "$_tmpcache/req.json" ]; then
	ok "tmp: cache dir uses early session id"
else
	ko "tmp: cache dir uses early session id"
fi
if [ -n "$_tmpid" ] && [ -d "$_tmpagent" ]; then
	ok "tmp: agent session temp dir created under PONY_TMP"
else
	ko "tmp: agent session temp dir created under PONY_TMP"
fi
_tmpstate="${_tmpsess%.output.jsonl}.state"
assert_contains_fixed "tmp: relative PONY_TMP normalized to absolute in state" \
	"$_tmpstate" "export PONY_TMP='$T/tmptest/proj/rel-tmp'"
assert_contains_fixed "tmp: PN_TMP session path written to state" \
	"$_tmpstate" "PN_TMP='$T/tmptest/proj/rel-tmp/pony.$_tmpid'"
assert_contains_fixed "tmp: prompt includes temp dir placeholder" \
	"$_tmpcache/req.json" 'Temp dir: ${PN_TMP}'
if [ ! -e "$T/tmptest/tdir/pony.$_tmpid" ]; then
	ok "tmp: TMPDIR is not used for session temp"
else
	ko "tmp: TMPDIR is not used for session temp"
fi
for _tmp_pf in prompts/small.md prompts/medium.md prompts/full.md; do
	if grep -qF 'Temp dir: ${PN_TMP}' "$PN_TEST_SRC/$_tmp_pf"; then
		ok "tmp: prompt template $_tmp_pf has temp dir line"
	else
		ko "tmp: prompt template $_tmp_pf has temp dir line"
	fi
done
(
	cd "$T/tmptest/proj" || exit 1
	PONY_HOME="$T/tmptest/home" PONY_DATA_DIR="$T/tmptest/data" \
		PONY_SESSIONS_DIR="$T/tmptest/data/sessions" \
		PONY_TMP="$T/tmptest/exectmp" TMPDIR="$T/tmptest/tdir" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --exec 'printf "%s" "$PN_TMP"' \
		> "$T/tmptest/exec.out" 2>&1
)
if grep -qE "^$T/tmptest/exectmp/pony\.[0-9a-z]{6}$" "$T/tmptest/exec.out"; then
	ok "tmp: PN_TMP exported to child commands from PONY_TMP env"
else
	ko "tmp: PN_TMP exported to child commands from PONY_TMP env"
fi
mkdir -p "$T/tmptest/defhome"
(
	cd "$T/tmptest/proj" || exit 1
	unset PONY_TMP PN_TMP
	PONY_HOME="$T/tmptest/defhome" PONY_DATA_DIR="$T/tmptest/data" \
		PONY_SESSIONS_DIR="$T/tmptest/data/sessions" TMPDIR="$T/tmptest/tdir" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --exec \
		'printf "%s\n%s\n" "$PONY_TMP" "$PN_TMP"' > "$T/tmptest/default.out" 2>&1
)
assert_contains_fixed "tmp: default PONY_TMP lives under PONY_HOME/tmp" \
	"$T/tmptest/default.out" "$T/tmptest/defhome/tmp"
if grep -qE "^$T/tmptest/defhome/tmp/pony\.[0-9a-z]{6}$" "$T/tmptest/default.out"; then
	ok "tmp: default PN_TMP lives under PONY_HOME/tmp/pony.<id>"
else
	ko "tmp: default PN_TMP lives under PONY_HOME/tmp/pony.<id>"
fi

section "unit: reload temp path preserves old PN_TMP"
mkdir -p "$T/ptmpres/old/pony.aaaa11" "$T/ptmpres/new" "$T/ptmpres/proj"
printf 'keep\n' > "$T/ptmpres/old/pony.aaaa11/marker"
cat > "$T/ptmpres/test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
PN_START_PWD="$T/ptmpres/proj"
PN_SESSION_ID=aaaa11
PONY_TMP="$T/ptmpres/old"
PN_TMP="$PONY_TMP/pony.$PN_SESSION_ID"
export PN_START_PWD PN_SESSION_ID PONY_TMP PN_TMP
pn_tmp_session_init || exit 1
PONY_TMP="$T/ptmpres/new"
pn_tmp_session_init || exit 1
[ -f "$T/ptmpres/old/pony.aaaa11/marker" ] && echo 'oldkeep=yes' || echo 'oldkeep=no'
[ -d "$T/ptmpres/new/pony.aaaa11" ] && echo 'newdir=yes' || echo 'newdir=no'
[ "$PN_TMP" = "$T/ptmpres/new/pony.aaaa11" ] && echo 'newpath=yes' || echo 'newpath=no'
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/ptmpres/test.sh" > "$T/ptmpres/out.txt" 2>&1
assert_contains_fixed "reload tmp: old PN_TMP preserved" "$T/ptmpres/out.txt" "oldkeep=yes"
assert_contains_fixed "reload tmp: new PN_TMP created" "$T/ptmpres/out.txt" "newdir=yes"
assert_contains_fixed "reload tmp: PN_TMP switched" "$T/ptmpres/out.txt" "newpath=yes"

section "unit: safe rm helpers reject unsafe paths"
mkdir -p "$T/srm/safe/sub"
printf 'keep\n' > "$T/srm/keep.txt"
cat > "$T/srm/test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
pn_resolve_rm_path "" && echo empty=yes || echo empty=no
pn_resolve_rm_path "/" && echo root=yes || echo root=no
pn_resolve_rm_path "." && echo dot=yes || echo dot=no
pn_resolve_rm_path ".." && echo dotdot=yes || echo dotdot=no
pn_safe_rm_rf "$T/srm/safe/../safe/sub/" && echo nested=yes || echo nested=no
pn_safe_rm_f "$T/srm/missing/file" && echo missingparent=yes || echo missingparent=no
PN_CACHE=""
pn_cache_rm not-root-file && echo cacherm=yes || echo cacherm=no
PN_CACHE=/
pn_cache_rm not-root-file && echo cacheroot=yes || echo cacheroot=no
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/srm/test.sh" > "$T/srm/out.txt" 2>&1
assert_contains_fixed "safe rm: empty path rejected" "$T/srm/out.txt" "empty=no"
assert_contains_fixed "safe rm: root path rejected" "$T/srm/out.txt" "root=no"
assert_contains_fixed "safe rm: dot rejected" "$T/srm/out.txt" "dot=no"
assert_contains_fixed "safe rm: dotdot rejected" "$T/srm/out.txt" "dotdot=no"
assert_contains_fixed "safe rm: canonical nested dir removed" "$T/srm/out.txt" "nested=yes"
assert_contains_fixed "safe rm: missing parent is no-op" "$T/srm/out.txt" "missingparent=yes"
assert_contains_fixed "safe rm: empty PN_CACHE no-op" "$T/srm/out.txt" "cacherm=yes"
assert_contains_fixed "safe rm: root PN_CACHE no-op" "$T/srm/out.txt" "cacheroot=yes"
if [ -f "$T/srm/keep.txt" ] && [ ! -e "$T/srm/safe/sub" ]; then
	ok "safe rm: unrelated files preserved"
else
	ko "safe rm: unrelated files preserved"
fi

section "unit: cache dir and temp dir rebind on session id collision"
mkdir -p "$T/collide/home/cache/aaaa11" "$T/collide/tmp/pony.aaaa11" \
	"$T/collide/sessions"
printf 'cachemark\n' > "$T/collide/home/cache/aaaa11/marker"
printf 'tmpmark\n' > "$T/collide/tmp/pony.aaaa11/marker"
printf '%s\n' '{"type":"meta"}' > "$T/collide/sessions/aaaa11.output.jsonl"
cat > "$T/collide/test.sh" <<'EOF'
#!/bin/sh
. "$PN_TEST_SRC/lib/util.sh"
. "$PN_TEST_SRC/lib/json.sh"
. "$PN_TEST_SRC/lib/session.sh"
PN_AWK="$PN_TEST_SRC/lib/awk"; PN_HOME="$PN_TEST_SRC"
PN_CACHE="$T/collide/home/cache/aaaa11"
PN_TMP="$T/collide/tmp/pony.aaaa11"
PN_SESSION_ID=aaaa11
PONY_TMP="$T/collide/tmp"
PONY_SESSIONS_DIR="$T/collide/sessions"
export PN_AWK PN_HOME PN_CACHE PN_TMP PN_SESSION_ID PONY_TMP PONY_SESSIONS_DIR
session_alloc_name
[ "$PN_SESSION_NAME" != aaaa11 ] && echo 'newid=yes' || echo 'newid=no'
[ "$PN_CACHE" = "$T/collide/home/cache/$PN_SESSION_NAME" ] && echo 'cachemoved=yes' || echo 'cachemoved=no'
[ "$PN_TMP" = "$T/collide/tmp/pony.$PN_SESSION_NAME" ] && echo 'tmpmoved=yes' || echo 'tmpmoved=no'
[ -f "$PN_CACHE/marker" ] && echo 'cachemark=yes' || echo 'cachemark=no'
[ -f "$PN_TMP/marker" ] && echo 'tmpmark=yes' || echo 'tmpmark=no'
EOF
T="$T" PN_TEST_SRC="$PN_TEST_SRC" $PN_SH "$T/collide/test.sh" > "$T/collide/out.txt" 2>&1
assert_contains_fixed "collision: new id chosen" "$T/collide/out.txt" "newid=yes"
assert_contains_fixed "collision: cache dir rebound" "$T/collide/out.txt" "cachemoved=yes"
assert_contains_fixed "collision: agent temp dir rebound" "$T/collide/out.txt" "tmpmoved=yes"
assert_contains_fixed "collision: cache contents moved" "$T/collide/out.txt" "cachemark=yes"
assert_contains_fixed "collision: agent temp contents moved" "$T/collide/out.txt" "tmpmark=yes"

# ---------------------------------------------------------------------------
section "e2e: --clean removes runtime artifacts and preserves config"
mkdir -p "$T/purge/home/sessions" "$T/purge/home/bg" "$T/purge/home/exports" \
	"$T/purge/home/cache" "$T/purge/home/extensions" "$T/purge/home/skills" \
	"$T/purge/home/secrets" "$T/purge/home/systems" "$T/purge/proj"
printf 'CONFIG-KEEP\n' > "$T/purge/home/pony.conf"
printf 'PROVIDERS-KEEP\n' > "$T/purge/home/providers.conf"
printf 'MODELS-KEEP\n' > "$T/purge/home/models.conf"
printf 'AGENTS-KEEP\n' > "$T/purge/home/AGENTS.md"
printf 'SECRET-KEEP\n' > "$T/purge/home/secrets/global.env"
printf 'SKILL-KEEP\n' > "$T/purge/home/skills/keep.md"
printf 'EXT-KEEP\n' > "$T/purge/home/extensions/keep.sh"
printf 'SYS-KEEP\n' > "$T/purge/home/systems/keep.md"
printf '%s\n' '{"type":"meta"}' > "$T/purge/home/sessions/abc123.output.jsonl"
printf '%s\n' '{"event":"signal.int"}' > "$T/purge/home/sessions/abc123.input.jsonl"
mkdir -p "$T/purge/home/bg/bg_test"
printf '0\n' > "$T/purge/home/bg/bg_test/rc"
printf 'keep\n' > "$T/purge/home/exports/abc123.json"
printf 'cache\n' > "$T/purge/home/cache/item"
printf 'history\n' > "$T/purge/home/history"
mkdir -p "$T/purge/home/tmp/pony.stale"
printf 'keep\n' > "$T/purge/home/tmp/keep.txt"
printf 'stale\n' > "$T/purge/home/tmp/pony.stale/file"
mkdir -p "$T/purge/home/cache/oldid"
printf 'cache\n' > "$T/purge/home/cache/oldid/file"
(
	cd "$T/purge/proj" || exit 1
	PONY_HOME="$T/purge/home" PONY_DATA_DIR="$T/purge/home" \
		PONY_SESSIONS_DIR="$T/purge/home/sessions" TMPDIR="$T/purge" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --clean > "$T/purge/out.txt" 2>&1
)
assert_eq "--clean: exit 0" "0" "$?"
if [ ! -e "$T/purge/home/sessions" ] && [ ! -e "$T/purge/home/bg" ] && \
	[ ! -e "$T/purge/home/exports" ] && [ ! -e "$T/purge/home/cache" ] && \
	[ ! -e "$T/purge/home/cache" ] && [ ! -e "$T/purge/home/history" ]; then
	ok "--clean: removes runtime files/directories"
else
	ko "--clean: removes runtime files/directories"
fi
if [ ! -e "$T/purge/home/tmp/pony.stale" ] && [ -f "$T/purge/home/tmp/keep.txt" ]; then
	ok "--clean: removes Pony temp dirs only"
else
	ko "--clean: removes Pony temp dirs only"
fi
if [ -f "$T/purge/home/pony.conf" ] && [ -f "$T/purge/home/providers.conf" ] && \
	[ -f "$T/purge/home/models.conf" ] && [ -f "$T/purge/home/AGENTS.md" ] && \
	[ -f "$T/purge/home/secrets/global.env" ] && [ -f "$T/purge/home/skills/keep.md" ] && \
	[ -f "$T/purge/home/extensions/keep.sh" ] && \
	[ -f "$T/purge/home/systems/keep.md" ]; then
	ok "--clean: preserves config, secrets, skills, systems and extensions"
else
	ko "--clean: preserves config, secrets, skills, systems and extensions"
fi
grep -qF 'purged:' "$T/purge/out.txt" && ok "--clean: reports removed paths" || ko "--clean: reports removed paths"

# ---------------------------------------------------------------------------
section "e2e: --purge removes entire PONY_HOME and data dirs"
mkdir -p "$T/purgeall/home/sessions" "$T/purgeall/home/extensions" "$T/purgeall/data/bg" "$T/purgeall/proj"
printf 'CONFIG\n' > "$T/purgeall/home/pony.conf"
printf 'AGENTS\n' > "$T/purgeall/home/AGENTS.md"
printf 'job\n' > "$T/purgeall/data/bg/job"
printf 'sess\n' > "$T/purgeall/home/sessions/s1.output.jsonl"
printf 'keep\n' > "$T/purgeall/keep.txt"
mkdir -p "$T/purgeall/tmp/pony.stale"
printf 'stale\n' > "$T/purgeall/tmp/pony.stale/file"
(
	cd "$T/purgeall/proj" || exit 1
	PONY_HOME="$T/purgeall/home" PONY_DATA_DIR="$T/purgeall/data" \
		PONY_SESSIONS_DIR="$T/purgeall/home/sessions" TMPDIR="$T/purgeall" \
		PONY_TMP="$T/purgeall/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --purge > "$T/purgeall/out.txt" 2>&1
)
assert_eq "--purge: exit 0" "0" "$?"
if [ ! -e "$T/purgeall/home" ] && [ ! -e "$T/purgeall/data" ]; then
	ok "--purge: removes PONY_HOME and data directory"
else
	ko "--purge: removes PONY_HOME and data directory"
fi
grep -qF "purged: $T/purgeall/home" "$T/purgeall/out.txt" && ok "--purge: reports removed PONY_HOME" || ko "--purge: reports removed PONY_HOME"
if [ ! -e "$T/purgeall/tmp/pony.stale" ] && [ -f "$T/purgeall/keep.txt" ]; then
	ok "--purge: removes Pony temp dirs only"
else
	ko "--purge: removes Pony temp dirs only"
fi

# ---------------------------------------------------------------------------
section "e2e: project .pony config and extensions are ignored"

mkdir -p "$T/noproj/conf" "$T/noproj/proj/.pony/extensions" \
	"$T/noproj/proj/.pony/skills/foo" "$T/noproj/tmp"
printf 'PONY_PROVIDER="mock"\nPONY_MODEL="global-model"\nPONY_SKILLS="auto"\nPONY_COLOR="never"\n' > "$T/noproj/conf/pony.conf"
printf 'PONY_MODEL="project-model"\n' > "$T/noproj/proj/.pony/pony.conf"
printf 'PONY_MODEL="dotconf-model"\n' > "$T/noproj/proj/.pony.conf"
printf 'touch "%s"\n' "$T/noproj/ext-ran" > "$T/noproj/proj/.pony/extensions/x.sh"
printf 'name: foo\ndescription: foo\n' > "$T/noproj/proj/.pony/skills/foo/SKILL.md"
(
	cd "$T/noproj/proj" || exit 1
	PONY_HOME="$T/noproj/conf" PONY_DATA_DIR="$T/noproj/conf" \
		PONY_SESSIONS_DIR="$T/noproj/conf/sessions" TMPDIR="$T/noproj/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --exec 'printf "MODEL=%s\n" "$PONY_MODEL"' \
		> "$T/noproj/exec.out" 2> "$T/noproj/exec.err"
)
assert_eq "project .pony: ignored config exits 0" "0" "$?"
assert_contains_fixed "project .pony: ignored pony.conf and .pony.conf" "$T/noproj/exec.out" "MODEL=global-model"
if [ ! -e "$T/noproj/ext-ran" ]; then
	ok "project .pony: .pony/extensions ignored"
else
	ko "project .pony: .pony/extensions ignored"
fi
(
	cd "$T/noproj/proj" || exit 1
	PONY_HOME="$T/noproj/conf" PONY_DATA_DIR="$T/noproj/conf" \
		PONY_SESSIONS_DIR="$T/noproj/conf/sessions" TMPDIR="$T/noproj/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --list-skills > "$T/noproj/skills.out" 2>&1
)
if ! grep -q 'foo' "$T/noproj/skills.out"; then
	ok "project .pony: .pony/skills ignored"
else
	ko "project .pony: .pony/skills ignored"
fi

# ---------------------------------------------------------------------------
section "e2e: --bundle self-extracting archive"

mkdir -p "$T/bundle/src/secrets" "$T/bundle/src/skills" \
	"$T/bundle/src/extensions" "$T/bundle/src/systems" \
	"$T/bundle/src/sessions" "$T/bundle/src/bg" "$T/bundle/src/exports" \
	"$T/bundle/src/cache" "$T/bundle/tmp" "$T/bundle/proj" "$T/bundle/proj2" \
	"$T/bundle/target" "$T/bundle/target2"
chmod 700 "$T/bundle/src" "$T/bundle/src/secrets"
printf 'PONY_PROVIDER="mock"\nPONY_MODEL="m"\nPONY_SKILLS="off"\nPONY_COLOR="never"\n' > "$T/bundle/src/pony.conf"
printf '# providers\n' > "$T/bundle/src/providers.conf"
printf '# models\n' > "$T/bundle/src/models.conf"
printf 'SOURCE AGENTS\n' > "$T/bundle/src/AGENTS.md"
printf 'SECRET-ONE\n' > "$T/bundle/src/secrets/s.env"
printf 'SKILL-ONE\n' > "$T/bundle/src/skills/keep.md"
printf '# custom extension\n' > "$T/bundle/src/extensions/custom.sh"
printf 'SYSTEM-ONE\n' > "$T/bundle/src/systems/custom.md"
printf 'BAD-SESSION\n' > "$T/bundle/src/sessions/bad.output.jsonl"
printf 'BAD-HISTORY\n' > "$T/bundle/src/history"
printf 'BAD-BG\n' > "$T/bundle/src/bg/job"
printf 'BAD-EXPORT\n' > "$T/bundle/src/exports/x.json"
printf 'BAD-CACHE\n' > "$T/bundle/src/cache/x"
chmod 600 "$T/bundle/src/pony.conf" "$T/bundle/src/providers.conf" \
	"$T/bundle/src/models.conf" "$T/bundle/src/AGENTS.md" \
	"$T/bundle/src/secrets/s.env"
(
	cd "$T/bundle/proj" || exit 1
	PONY_HOME="$T/bundle/src" PONY_DATA_DIR="$T/bundle/src" \
		PONY_SESSIONS_DIR="$T/bundle/src/sessions" TMPDIR="$T/bundle/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --bundle "$T/bundle/archive" > "$T/bundle/build.out" 2> "$T/bundle/build.err"
)
assert_eq "bundle: build exits 0" "0" "$?"
if [ -x "$T/bundle/archive" ] && [ "$(stat -c %a "$T/bundle/archive" 2>/dev/null)" = "700" ] && \
	[ "$(head -n 1 "$T/bundle/archive" 2>/dev/null)" = "#!/bin/sh" ] && \
	grep -q '^h=' "$T/bundle/archive" 2>/dev/null; then
	ok "bundle: creates executable self-extracting script"
else
	ko "bundle: creates executable self-extracting script"
fi
_bundle_id=$(awk '{ for (i = 1; i <= NF; i++) if ($i == "id") { print $(i + 1); exit } }' "$T/bundle/build.out" 2>/dev/null)
_bundle_id=${_bundle_id%)}

(
	cd "$T/bundle/proj" || exit 1
	PONY_HOME="../src" PONY_DATA_DIR="../src" \
		PONY_SESSIONS_DIR="../src/sessions" TMPDIR="$T/bundle/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --bundle "$T/bundle/relative" \
		> "$T/bundle/relative.out" 2> "$T/bundle/relative.err"
)
assert_eq "bundle: relative PONY_HOME build exits 0" "0" "$?"
if [ -x "$T/bundle/relative" ]; then
	PONY_HOME="$T/bundle/relative-target" TMPDIR="$T/bundle/tmp" \
		$PN_SH "$T/bundle/relative" --version > "$T/bundle/relative-run.out" 2> "$T/bundle/relative-run.err"
fi
if [ -f "$T/bundle/relative-target/pony.conf" ] && \
	[ -f "$T/bundle/relative-target/extensions/custom.sh" ] && \
	[ -f "$T/bundle/relative-target/bin/pony" ]; then
	ok "bundle: relative PONY_HOME payload is included"
else
	ko "bundle: relative PONY_HOME payload is included"
fi
if [ -n "$_bundle_id" ] && grep -qF "i='$_bundle_id'" "$T/bundle/archive"; then
	ok "bundle: embeds unique bundle id"
else
	ko "bundle: embeds unique bundle id"
fi
PONY_HOME="$T/bundle/target" TMPDIR="$T/bundle/tmp" \
	$PN_SH "$T/bundle/archive" --version > "$T/bundle/run1.out" 2> "$T/bundle/run1.err"
assert_eq "bundle: first run exits 0" "0" "$?"
assert_contains_fixed "bundle: first run activates inner pony" "$T/bundle/run1.out" "pony "
if grep -qF "$T/bundle/target" "$T/bundle/run1.err" && \
	grep -qF "bin/pony" "$T/bundle/run1.err" && \
	grep -qF "secrets/s.env" "$T/bundle/run1.err" && \
	grep -qF "lib/bundle.sh" "$T/bundle/run1.err" && \
	grep -qF "prompts/full.md" "$T/bundle/run1.err"; then
	ok "bundle: first run extracts verbosely with target paths"
else
	ko "bundle: first run extracts verbosely with target paths"
fi
if [ -f "$T/bundle/target/pony.conf" ] && [ -f "$T/bundle/target/providers.conf" ] && \
	[ -f "$T/bundle/target/models.conf" ] && [ -f "$T/bundle/target/AGENTS.md" ] && \
	[ -f "$T/bundle/target/secrets/s.env" ] && [ -f "$T/bundle/target/skills/keep.md" ] && \
	[ -f "$T/bundle/target/extensions/custom.sh" ] && \
	[ -f "$T/bundle/target/systems/custom.md" ] && \
	[ -x "$T/bundle/target/bin/pony" ] && \
	[ -f "$T/bundle/target/lib/util.sh" ] && \
	[ -f "$T/bundle/target/prompts/full.md" ]; then
	ok "bundle: extracts code, config, AGENTS, secrets, skills, extensions and systems"
else
	ko "bundle: extracts code, config, AGENTS, secrets, skills, extensions and systems"
fi
if [ ! -e "$T/bundle/target/sessions" ] && [ ! -e "$T/bundle/target/history" ] && \
	[ ! -e "$T/bundle/target/bg" ] && [ ! -e "$T/bundle/target/exports" ] && \
	[ ! -e "$T/bundle/target/cache" ] && [ ! -e "$T/bundle/target/config" ] && \
	[ ! -e "$T/bundle/target/extensions/example.sh" ]; then
	ok "bundle: excludes sessions/history/bg/exports/cache and example config/extension"
else
	ko "bundle: excludes sessions/history/bg/exports/cache and example config/extension"
fi
if [ "$(stat -c %a "$T/bundle/target/secrets/s.env" 2>/dev/null)" = "600" ] && \
	[ -f "$T/bundle/target/.bundle-id" ] && \
	grep -qF "$_bundle_id" "$T/bundle/target/.bundle-id"; then
	ok "bundle: preserves secret mode and writes lock id"
else
	ko "bundle: preserves secret mode and writes lock id"
fi
PONY_HOME="$T/bundle/target" TMPDIR="$T/bundle/tmp" \
	$PN_SH "$T/bundle/archive" --version > "$T/bundle/run2.out" 2> "$T/bundle/run2.err"
assert_eq "bundle: second run exits 0" "0" "$?"
if [ ! -s "$T/bundle/run2.err" ] && grep -q '^pony ' "$T/bundle/run2.out"; then
	ok "bundle: second run executes directly without extraction"
else
	ko "bundle: second run executes directly without extraction"
fi
PONY_HOME="$T/bundle/target2" TMPDIR="$T/bundle/tmp" \
	$PN_SH "$T/bundle/archive" --version > "$T/bundle/run-target2.out" 2> "$T/bundle/run-target2.err"
assert_eq "bundle: explicit PONY_HOME target exits 0" "0" "$?"
if [ -f "$T/bundle/target2/.bundle-id" ] && [ -x "$T/bundle/target2/bin/pony" ] && \
	grep -qF "$T/bundle/target2" "$T/bundle/run-target2.err"; then
	ok "bundle: explicit PONY_HOME receives extraction"
else
	ko "bundle: explicit PONY_HOME receives extraction"
fi
printf '\n# updated config\n' >> "$T/bundle/src/pony.conf"
printf 'SKILL-TWO\n' > "$T/bundle/src/skills/keep.md"
printf 'SKILL-NEW\n' > "$T/bundle/src/skills/new.md"
(
	cd "$T/bundle/proj" || exit 1
	PONY_HOME="$T/bundle/src" PONY_DATA_DIR="$T/bundle/src" \
		PONY_SESSIONS_DIR="$T/bundle/src/sessions" TMPDIR="$T/bundle/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --bundle "$T/bundle/archive2" > "$T/bundle/build2.out" 2> "$T/bundle/build2.err"
)
assert_eq "bundle: rebuild exits 0" "0" "$?"
PONY_HOME="$T/bundle/target" TMPDIR="$T/bundle/tmp" \
	$PN_SH "$T/bundle/archive2" --version > "$T/bundle/run3.out" 2> "$T/bundle/run3.err"
assert_eq "bundle: changed lock id exits 0" "0" "$?"
if grep -qF "$T/bundle/target" "$T/bundle/run3.err" && \
	grep -qF "SKILL-TWO" "$T/bundle/target/skills/keep.md" && \
	[ -f "$T/bundle/target/skills/new.md" ] && \
	grep -qF "# updated config" "$T/bundle/target/pony.conf"; then
	ok "bundle: changed id re-extracts with overwrite and addition"
else
	ko "bundle: changed id re-extracts with overwrite and addition"
fi
printf 'OLD-BUNDLE\n' > "$T/bundle/overwrite"
(
	cd "$T/bundle/proj" || exit 1
	PONY_HOME="$T/bundle/src" PONY_DATA_DIR="$T/bundle/src" \
		PONY_SESSIONS_DIR="$T/bundle/src/sessions" TMPDIR="$T/bundle/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --bundle "$T/bundle/overwrite" > "$T/bundle/overwrite.out" 2> "$T/bundle/overwrite.err"
)
assert_eq "bundle: overwrite destination exits 0" "0" "$?"
if [ -x "$T/bundle/overwrite" ] && [ "$(head -n 1 "$T/bundle/overwrite" 2>/dev/null)" = "#!/bin/sh" ] && \
	grep -q '^h=' "$T/bundle/overwrite" 2>/dev/null; then
	ok "bundle: overwrites existing destination"
else
	ko "bundle: overwrites existing destination"
fi
(
	cd "$T/bundle/proj2" || exit 1
	PONY_HOME="$T/bundle/src" PONY_DATA_DIR="$T/bundle/src" \
		PONY_SESSIONS_DIR="$T/bundle/src/sessions" TMPDIR="$T/bundle/tmp" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --bundle > "$T/bundle/default.out" 2> "$T/bundle/default.err"
)
assert_eq "bundle: default destination exits 0" "0" "$?"
if [ -x "$T/bundle/proj2/pony" ] && [ "$(head -n 1 "$T/bundle/proj2/pony" 2>/dev/null)" = "#!/bin/sh" ] && \
	grep -q '^h=' "$T/bundle/proj2/pony" 2>/dev/null; then
	ok "bundle: default output is ./pony"
else
	ko "bundle: default output is ./pony"
fi
PONY_HOME="$T/bundle/target" TMPDIR="$T/bundle/tmp" \
	$PN_SH "$T/bundle/archive2" --exec 'printf "EXTRACTED_HOME=%s\n" "$PONY_HOME"' \
	> "$T/bundle/exec.out" 2> "$T/bundle/exec.err"
assert_eq "bundle: extracted runtime executes commands" "0" "$?"
assert_contains_fixed "bundle: extracted runtime uses target PONY_HOME" \
	"$T/bundle/exec.out" "EXTRACTED_HOME=$T/bundle/target"

(
	cd "$T/bundle/target" || exit 1
	PONY_HOME="$T/bundle/target" PONY_DATA_DIR="$T/bundle/target" \
		PONY_SESSIONS_DIR="$T/bundle/target/sessions" TMPDIR="$T/bundle/tmp" \
		$PN_SH "$T/bundle/target/bin/pony" --bundle "$T/bundle/repacked" \
		> "$T/bundle/repack.out" 2> "$T/bundle/repack.err"
)
assert_eq "bundle: repack from extracted runtime exits 0" "0" "$?"
PONY_HOME="$T/bundle/target3" TMPDIR="$T/bundle/tmp" \
	$PN_SH "$T/bundle/repacked" --version > "$T/bundle/repack-run.out" 2> "$T/bundle/repack-run.err"
assert_eq "bundle: repacked archive extracts and runs" "0" "$?"
if [ -f "$T/bundle/target3/extensions/custom.sh" ] && \
	[ -f "$T/bundle/target3/skills/new.md" ] && \
	[ -f "$T/bundle/target3/secrets/s.env" ] && \
	[ -f "$T/bundle/target3/systems/custom.md" ] && \
	[ -f "$T/bundle/target3/AGENTS.md" ] && \
	[ -x "$T/bundle/target3/bin/pony" ] && \
	[ -f "$T/bundle/target3/lib/bundle.sh" ] && \
	[ -f "$T/bundle/target3/prompts/full.md" ] && \
	[ ! -e "$T/bundle/target3/config" ] && \
	[ ! -e "$T/bundle/target3/extensions/example.sh" ]; then
	ok "bundle: repack preserves PONY_HOME payload and runtime"
else
	ko "bundle: repack preserves PONY_HOME payload and runtime"
fi

# ---------------------------------------------------------------------------
section "e2e: --install/--link creates a no-sudo PATH symlink"
mkdir -p "$T/link/home/.local/bin" "$T/link/bin" "$T/link/proj"
(
	cd "$T/link/proj" || exit 1
	HOME="$T/link/home" PONY_HOME="$T/link/home/.pony" \
		PONY_DATA_DIR="$T/link/home/.pony" PONY_SESSIONS_DIR="$T/link/home/.pony/sessions" \
		TMPDIR="$T/link" PATH="$T/link/bin:$T/link/home/.local/bin:/usr/bin:/bin" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --install > "$T/link/out1.txt" 2>&1
)
assert_eq "--install: exit 0" "0" "$?"
if [ -L "$T/link/home/.local/bin/pony" ] && \
	[ "$(readlink "$T/link/home/.local/bin/pony")" = "$PN_TEST_SRC/bin/pony" ]; then
	ok "--install: prefers writable ~/.local/bin over earlier PATH entries"
else
	ko "--install: prefers writable ~/.local/bin over earlier PATH entries"
fi
(
	cd "$T/link/proj" || exit 1
	HOME="$T/link/home" PONY_HOME="$T/link/home/.pony" \
		PONY_DATA_DIR="$T/link/home/.pony" PONY_SESSIONS_DIR="$T/link/home/.pony/sessions" \
		TMPDIR="$T/link" PATH="$T/link/bin:/usr/bin:/bin" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --link > "$T/link/out2.txt" 2>&1
)
assert_eq "--link: exit 0" "0" "$?"
_link_ver=""
[ -x "$T/link/bin/pony" ] && _link_ver=$("$T/link/bin/pony" --version 2>/dev/null)
case "$_link_ver" in
	"pony "[0-9]*)
		ok "--link: creates executable symlink in fallback writable PATH dir" ;;
	*)
		ko "--link: creates executable symlink in fallback writable PATH dir" ;;
esac
(
	cd "$T/link/proj" || exit 1
	HOME="$T/link/home" PONY_HOME="$T/link/home/.pony" \
		PONY_DATA_DIR="$T/link/home/.pony" PONY_SESSIONS_DIR="$T/link/home/.pony/sessions" \
		TMPDIR="$T/link" PATH="$T/link/bin:$T/link/home/.local/bin:/usr/bin:/bin" \
		$PN_SH "$PN_TEST_SRC/bin/pony" --purge > "$T/link/out3.txt" 2>&1
)
assert_eq "--purge: exit 0 after removing link" "0" "$?"
if [ ! -L "$T/link/bin/pony" ] && [ ! -L "$T/link/home/.local/bin/pony" ]; then
	ok "--purge: removes installed pony symlinks from PATH dirs"
else
	ko "--purge: removes installed pony symlinks from PATH dirs"
fi

# ---------------------------------------------------------------------------
printf '\n----------------------------\n'
printf 'passed: %d   failed: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
