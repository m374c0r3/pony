if ! command -v media_prepare_request >/dev/null 2>&1 && [ -n "${PN_AWK:-}" ]; then
	_mlib=${PN_AWK%/awk}
	[ -f "$_mlib/media.sh" ] && . "$_mlib/media.sh"
fi

# llm.sh — provider layer: request building + streaming over curl/wget.
#
# Providers:
#   openai     OpenAI-compatible chat/completions (OpenAI, llama.cpp, Ollama,
#              vLLM, OpenRouter, DeepSeek, proxies...). Default.
#   anthropic  Anthropic Messages API (native SSE events).
#   mock       scripted SSE turns from $PONY_MOCK_DIR (NNN.sse, 1-based) —
#              for tests and offline development.
#
# Stream parsing happens inside awk (lib/awk/sse-*.awk), which writes:
#   $PN_TMP/content.txt      assistant text (exact bytes)
#   $PN_TMP/toolcalls.jsonl  completed tool calls
#   $PN_TMP/finish.txt       finish/stop reason
#   $PN_TMP/usage.txt        usage object
#   $PN_TMP/sse.raw          raw data: payloads (debug)
#   $PN_TMP/sse.err          curl/wget stderr
# and live-prints content deltas to stdout.

# llm_kind — wire protocol for the current provider profile (openai|anthropic|mock).
llm_kind() {
	printf '%s' "${PN_PROVIDER_KIND:-${PONY_PROVIDER:-openai}}"
}

# llm_flavor — build-request FORMAT for the current provider.
llm_flavor() {
	case "$(llm_kind)" in
		anthropic) printf 'anthropic' ;;
		*)         printf 'openai' ;;
	esac
}

# llm_parser — awk parser file for the current provider.
llm_parser() {
	case "$(llm_kind)" in
		anthropic) printf '%s' "$PN_AWK/sse-anthropic.awk" ;;
		*)         printf '%s' "$PN_AWK/sse-openai.awk" ;;
	esac
}

# llm_url
llm_url() {
	case "$(llm_kind)" in
		anthropic)
			printf '%s/messages' "${PONY_API_BASE:-https://api.anthropic.com}" ;;
		*)
			printf '%s/chat/completions' "${PONY_API_BASE:-https://api.openai.com/v1}" ;;
	esac
}

# llm_key
llm_key() {
	case "$(llm_kind)" in
		anthropic) printf '%s' "${PONY_API_KEY:-${ANTHROPIC_API_KEY:-}}" ;;
		*)         printf '%s' "${PONY_API_KEY:-${OPENAI_API_KEY:-}}" ;;
	esac
}

# llm_mode_prompt — append the active-mode prompt (plan mode is read-only).
llm_mode_prompt() {
	_mpf=$(mode_prompt_file)
	if [ -n "$_mpf" ]; then
		printf '\n\n'
		cat "$_mpf"
	fi
}

# llm_has_tool NAME — is NAME in the currently enabled tool list?
llm_has_tool() {
	case " ${PN_TOOLS_ENABLED:-} " in
		*" $1 "*) return 0 ;;
		*) return 1 ;;
	esac
}

# llm_system_dynamic_sections — structured default prompt sections. Only
# active tools are listed and only rules for active tools are emitted; details
# and parameter contracts stay in the tool schemas (pi-style prompt layout).
llm_system_dynamic_sections() {
	printf '<tools>\n'
	if [ -n "${PN_TOOLS_ENABLED:-}" ]; then
		printf '%s\n' "$PN_TOOLS_ENABLED"
	else
		printf '(none)\n'
	fi
	printf '</tools>\n\n<rules>\n'
	if llm_has_tool read && { llm_has_tool edit || llm_has_tool write || llm_has_tool patch; }; then
		printf '%s\n' '- Read files before editing; prefer edit over write.'
	fi
	if { llm_has_tool edit || llm_has_tool write || llm_has_tool patch; } && llm_has_tool exec; then
		printf '%s\n' '- Verify edits with exec (build/test/lint) when available.'
	fi
	llm_has_tool todowrite && printf '%s\n' '- Use todowrite for multi-step work.'
	if llm_has_tool cancel; then
		printf '%s\n' '- Background results arrive as `<background-result>`; use cancel to stop jobs.'
	elif llm_has_tool exec; then
		printf '%s\n' '- Background results arrive as `<background-result>`.'
	fi
	llm_has_tool read && \
		printf '%s\n' '- `read` supports text files and attaching image/audio/video/PDF media; media are sent as model input.'
	if llm_has_tool skill; then
		printf '%s\n' '- Skills use progressive disclosure: call `skill` with an id to load SKILL.md; use `skill` action=list/read/run for bundled references/, assets/, scripts/ only when needed.'
	fi
	llm_has_tool request_secret && printf '%s\n' '- Use request_secret for missing secrets; never print secret values.'
	if [ -n "${PN_TOOLS_ENABLED:-}" ]; then
		printf '%s\n' '- Keep paths relative to the project root.'
	fi
	printf '%s\n' '- Batch independent tool calls in one message; results return in call order.'
	printf '%s\n' '- Be direct. No preamble, no restating the task.'
	printf '%s\n' '- Short answers; details belong in code and tool calls.'
	printf '%s\n' '- On failure, read the actual error before guessing.'
	printf '%s\n' '- Quote paths and arguments in shell commands when in doubt.'
	printf '</rules>\n'
}

# llm_system_prompt — resolve the system prompt text. The default base file is
# followed by dynamically generated tool/rule sections (active tools only), an
# optional append prompt, mode instructions, skills/todos and AGENTS.md.
llm_system_prompt() {
	_lsp_default=0
	if command -v system_prompt >/dev/null 2>&1; then
		system_prompt
	elif [ -n "${PONY_SYSTEM_PROMPT:-}" ]; then
		printf '%s' "$PONY_SYSTEM_PROMPT"
	elif [ -f "${PONY_SYSTEM_PROMPT_FILE:-}" ]; then
		cat "$PONY_SYSTEM_PROMPT_FILE"
		if [ "${PONY_SYSTEM_PROMPT_FILE:-}" = "${PN_HOME:-}/prompts/system.md" ]; then
			_lsp_default=1
		fi
	fi
	if [ "$_lsp_default" = 1 ]; then
		printf '\n\n'
		llm_system_dynamic_sections
	fi
	if [ -n "${PONY_APPEND_SYSTEM_PROMPT:-}" ]; then
		printf '\n\n%s' "$PONY_APPEND_SYSTEM_PROMPT"
	fi
	if [ -n "${PONY_APPEND_SYSTEM_PROMPT_FILE:-}" ] && [ -f "$PONY_APPEND_SYSTEM_PROMPT_FILE" ]; then
		printf '\n\n'
		cat "$PONY_APPEND_SYSTEM_PROMPT_FILE"
	fi

	llm_mode_prompt
	command -v skills_prompt >/dev/null 2>&1 && skills_prompt
	command -v todos_prompt >/dev/null 2>&1 && todos_prompt

	case "${PONY_AGENTS:-auto}" in
		off | no | 0 | false) return 0 ;;
	esac
	_ag_max="${PONY_AGENTS_MAX:-32768}"
	for _ag in "${PONY_HOME:-}/AGENTS.md" "./AGENTS.md"; do
		[ -f "$_ag" ] || continue
		_ag_sz=$(wc -c < "$_ag" | tr -d ' ')
		printf '\n\n## Instructions from %s\n\n' "$_ag"
		head -c "$_ag_max" "$_ag"
		if [ "$_ag_sz" -gt "$_ag_max" ] 2>/dev/null; then
			printf '\n... [truncated: %s bytes total]' "$_ag_sz"
		fi
		printf '\n'
	done
}

# llm_build_request — messages + tools + system -> req.json.
# PN_REQ_MSGS / PN_REQ_SYS / PN_REQ_TOOLS / PN_REQ_MODEL / PN_REQ_MAX_TOKENS
# may be preset by callers (used by compaction) to build a one-off request.
llm_build_request() {
	_req_msgs="${PN_REQ_MSGS:-$PN_TMP/messages.jsonl}"
	if [ "${PN_REQ_TOOLS+set}" = set ]; then
		_req_tools=$PN_REQ_TOOLS
	else
		_req_tools="$PN_TMP/tools.schemas.jsonl"
	fi
	# System prompt goes through a temp file: no env-size limit, no exported
	# PN_SYS, and awk reads exact bytes without -v backslash mangling.
	_req_sys_file="$PN_TMP/sys.txt"
	if [ -n "${PN_REQ_SYS_FILE:-}" ]; then
		cp "$PN_REQ_SYS_FILE" "$_req_sys_file"
	elif [ "${PN_REQ_SYS+set}" = set ]; then
		printf '%s' "$PN_REQ_SYS" > "$_req_sys_file"
	else
		llm_system_prompt > "$_req_sys_file"
	fi
	_req_model="${PN_REQ_MODEL:-${PN_MODEL_WIRE:-$PONY_MODEL}}"
	# Explicit output limit (one-shot override, PONY_MAX_TOKENS_OUT or the
	# deprecated PONY_MAX_TOKENS alias) takes precedence over model params.
	_req_max=""
	_req_force=0
	if [ -n "${PN_REQ_MAX_TOKENS:-}" ]; then
		_m=$(pn_limit_num "$PN_REQ_MAX_TOKENS")
		if [ "$_m" -gt 0 ]; then _req_max=$_m; _req_force=1; fi
	fi
	if [ "$_req_force" = 0 ]; then
		_m=$(pn_limit_num "${PONY_MAX_TOKENS_OUT:-off}")
		if [ "$_m" -gt 0 ]; then _req_max=$_m; _req_force=1; fi
	fi
	if [ "$_req_force" = 0 ]; then
		_m=$(pn_limit_num "${PONY_MAX_TOKENS:-off}")
		if [ "$_m" -gt 0 ]; then _req_max=$_m; _req_force=1; fi
	fi
	if [ "$_req_force" = 0 ] && [ "$(llm_flavor)" = anthropic ]; then
		_req_max=8192
	fi
	model_params_write "$PN_TMP/params.json" 2>/dev/null || printf '{}\n' > "$PN_TMP/params.json"
	_media_map="$PN_TMP/media.map"
	: > "$_media_map" 2>/dev/null || :
	if command -v media_prepare_request >/dev/null 2>&1; then
		media_prepare_request "$_req_msgs" "$_media_map" 2>/dev/null || :
	fi
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/build-request.awk" \
		-v MODEL="$_req_model" \
		-v FORMAT="$(llm_flavor)" \
		-v MAX_TOKENS="$_req_max" \
		-v FORCE_MAX="$_req_force" \
		-v TOOLS_FILE="$_req_tools" \
		-v SYS_FILE="$_req_sys_file" \
		-v PARAMS_FILE="$PN_TMP/params.json" \
		-v MEDIA_MAP="$_media_map" \
		"$_req_msgs" > "$PN_TMP/req.json"
	pn_debug "request built: $(wc -c < "$PN_TMP/req.json") bytes, model=$_req_model"
}

# llm_parse — pipe a raw SSE stream into the provider parser.
PN_HAVE_FFLUSH=""
llm_have_fflush() {
	[ -z "$PN_HAVE_FFLUSH" ] || return 0
	if awk 'BEGIN{fflush("")}' 2>/dev/null; then
		PN_HAVE_FFLUSH=1
	else
		PN_HAVE_FFLUSH=0
	fi
}

# mawk buffers stdin with fread, so a live stream only appears when the
# internal buffer fills or EOF arrives. `-W interactive` makes it line-buffered.
# busybox awk streams already (and warns on -W), gawk is handled with stdbuf
# when available.
PN_AWK_CMD=""
PN_AWK_CMD_SET=""
llm_awk_cmd() {
	[ -z "$PN_AWK_CMD_SET" ] || return 0
	if awk -W interactive 'BEGIN{}' 2>/dev/null && \
		! awk -W interactive 'BEGIN{}' 2>&1 | grep -q 'ignored'; then
		PN_AWK_CMD="awk -W interactive"
	elif pn_have stdbuf && awk --version 2>/dev/null | grep -qi 'GNU Awk'; then
		PN_AWK_CMD="stdbuf -i0 -o0 awk"
	else
		PN_AWK_CMD="awk"
	fi
	PN_AWK_CMD_SET=1
}

llm_parse() {
	llm_have_fflush
	llm_awk_cmd
	_live=${PN_LIVE:-1}
	_rawout=0
	if pn_is_raw; then
		_live=0
		_rawout=1
	fi
	_th_open=""
	_th_close=""
	if [ -n "${PN_C_GRAY:-}" ]; then
		_th_open=$PN_C_GRAY
		_th_close=$PN_C_RESET
	elif [ -n "${PN_C_DIM:-}" ]; then
		_th_open=$PN_C_DIM
		_th_close=$PN_C_RESET
	fi
	# shellcheck disable=SC2086
	LC_ALL=C $PN_AWK_CMD -f "$PN_AWK/jsonlib.awk" -f "$(llm_parser)" \
		-v OUT_CONTENT="$PN_TMP/content.txt" \
		-v OUT_THINK="$PN_TMP/thinking.txt" \
		-v OUT_TOOLS="$PN_TMP/toolcalls.jsonl" \
		-v OUT_FINISH="$PN_TMP/finish.txt" \
		-v OUT_USAGE="$PN_TMP/usage.txt" \
		-v OUT_RAW="$PN_TMP/sse.raw" \
		-v LIVE="$_live" \
		-v RAWOUT="$_rawout" \
		-v FLUSH="$PN_HAVE_FFLUSH" \
		-v THINK_OPEN="$_th_open" \
		-v THINK_CLOSE="$_th_close"
}

# llm_write_curl_cfg FILE MODE KEY — write curl -K config with auth headers.
# Keeps the API key out of the process command line (not visible in ps).
llm_write_curl_cfg() {
	_cfgf=$1
	_cfgmode=$2
	_cfgkey=$3
	_ck=$(printf '%s' "$_cfgkey" | tr -d '\r\n' | sed 's/\\/\\\\/g; s/"/\\"/g')
	(
		umask 077
		if [ "$_cfgmode" = anthropic ]; then
			printf 'header = "content-type: application/json"\nheader = "x-api-key: %s"\nheader = "anthropic-version: 2023-06-01"\n' "$_ck"
		else
			printf 'header = "content-type: application/json"\nheader = "authorization: Bearer %s"\n' "$_ck"
		fi > "$_cfgf"
	)
}

# _llm_wait_done — wait for a background parser wrapper to signal completion
# while polling for SIGINT and PONY_INPUT_FILE. Returns parser exit status, or
# 130 when stopped by signal/input (PN_INTERRUPTED is left set).
_llm_wait_done() {
	_lwd_stop=0
	while [ ! -f "$PN_TMP/sse.done" ]; do
		if [ "${PN_SIGNAL_USR1:-0}" = 1 ] || [ -f "$PN_TMP/sig.usr1" ]; then
			rm -f "$PN_TMP/sig.usr1" 2>/dev/null || :
			PN_SIGNAL_USR1=0
			PN_EVENT_USR1=1
			PN_INTERRUPTED=1
			_lwd_stop=1
			break
		fi
		if [ "${PN_SIGNAL_USR2:-0}" = 1 ] || [ -f "$PN_TMP/sig.usr2" ]; then
			rm -f "$PN_TMP/sig.usr2" 2>/dev/null || :
			PN_SIGNAL_USR2=0
			pn_event_poll force || :
		fi
		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			_lwd_stop=1
			break
		fi
		if [ "${PN_PAUSED:-0}" = 1 ]; then
			pn_wait_until_cont
			if [ "${PN_SIGNAL_USR1:-0}" = 1 ] || [ -f "$PN_TMP/sig.usr1" ]; then
				rm -f "$PN_TMP/sig.usr1" 2>/dev/null || :
				PN_SIGNAL_USR1=0
				PN_EVENT_USR1=1
				PN_INTERRUPTED=1
				_lwd_stop=1
				break
			fi
			if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
				_lwd_stop=1
				break
			fi
			if [ "${PN_PAUSED:-0}" = 1 ]; then
				pn_poll_sleep
				continue
			fi
		fi
		if command -v pn_event_poll >/dev/null 2>&1 && pn_event_poll; then
			if [ "${PN_PAUSED:-0}" = 1 ]; then
				pn_wait_until_cont
			fi
			if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
				_lwd_stop=1
				break
			fi
		fi
		if command -v pn_poll_sleep >/dev/null 2>&1; then
			pn_poll_sleep
		else
			sleep 10 2>/dev/null || sleep 10
		fi
	done
	if [ "${PN_EVENT_USR1:-0}" = 1 ]; then
		return 131
	fi
	if [ "$_lwd_stop" = 1 ]; then
		return 130
	fi
	if command -v pn_event_poll >/dev/null 2>&1; then
		pn_event_poll || :
	fi
	_lwd_rc=$(cat "$PN_TMP/sse.rc" 2>/dev/null)
	case "$_lwd_rc" in '' | *[!0-9]*) _lwd_rc=1 ;; esac
	return "$_lwd_rc"
}

# llm_stream_exec CMD... — run a streaming producer into llm_parse. When a
# FIFO is available both producer and parser run in the background while the
# main shell polls for completion, SIGINT (PONY_PID) and PONY_INPUT_FILE.
llm_stream_exec() {
	rm -f "$PN_TMP/sse.done" "$PN_TMP/sse.rc" 2>/dev/null || :
	if command -v mkfifo >/dev/null 2>&1; then
		_lse_fifo="$PN_TMP/sse.fifo"
		rm -f "$_lse_fifo" 2>/dev/null || :
		if mkfifo "$_lse_fifo" 2>/dev/null; then
			"$@" > "$_lse_fifo" 2>> "$PN_TMP/sse.err" &
			_lse_pid=$!
			(
				llm_parse < "$_lse_fifo" 2>> "$PN_TMP/sse.err"
				_lse_prc=$?
				printf '%s\n' "$_lse_prc" > "$PN_TMP/sse.rc"
				: > "$PN_TMP/sse.done"
				kill -USR2 "$$" 2>/dev/null || :
			) &
			_lse_ppid=$!
			_llm_wait_done
			_lse_rc=$?
			if [ "${PN_PAUSED:-0}" = 1 ]; then
				pn_children_signal CONT
				PN_PAUSED=0
			fi
			if [ "${PN_INTERRUPTED:-0}" = 1 ] || [ "${PN_EVENT_USR1:-0}" = 1 ]; then
				if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
					if command -v pn_kill_tree >/dev/null 2>&1; then
						pn_kill_tree "$_lse_ppid" TERM 2>/dev/null || :
						pn_kill_tree "$_lse_pid" TERM 2>/dev/null || :
					else
						kill "$_lse_ppid" 2>/dev/null || :
						kill "$_lse_pid" 2>/dev/null || :
					fi
				elif [ "${PN_EVENT_KILL:-0}" = 1 ]; then
					if command -v pn_kill_tree >/dev/null 2>&1; then
						pn_kill_tree "$_lse_ppid" KILL 2>/dev/null || :
						pn_kill_tree "$_lse_pid" KILL 2>/dev/null || :
					else
						kill -KILL "$_lse_ppid" 2>/dev/null || :
						kill -KILL "$_lse_pid" 2>/dev/null || :
					fi
				else
					# Stop the producer, then let the parser drain what was already
					# written before killing it so partial output is not lost.
					if command -v pn_kill_tree >/dev/null 2>&1; then
						pn_kill_tree "$_lse_pid" KILL 2>/dev/null || :
					else
						kill -KILL "$_lse_pid" 2>/dev/null || :
					fi
					_lse_w=0
					while kill -0 "$_lse_ppid" 2>/dev/null && [ ! -f "$PN_TMP/sse.done" ] && [ "$_lse_w" -lt 40 ]; do
						sleep 0.05 2>/dev/null || sleep 1
						_lse_w=$((_lse_w + 1))
					done
					if kill -0 "$_lse_ppid" 2>/dev/null && [ ! -f "$PN_TMP/sse.done" ]; then
						if command -v pn_kill_tree >/dev/null 2>&1; then
							pn_kill_tree "$_lse_ppid" KILL 2>/dev/null || :
						else
							kill -KILL "$_lse_ppid" 2>/dev/null || :
						fi
					fi
				fi
				wait "$_lse_ppid" 2>/dev/null || :
				wait "$_lse_pid" 2>/dev/null || :
				rm -f "$_lse_fifo" "$PN_TMP/sse.done" "$PN_TMP/sse.rc" 2>/dev/null || :
				if [ "${PN_EVENT_KILL:-0}" = 1 ]; then
					command -v pn_exit_kill >/dev/null 2>&1 && pn_exit_kill
				fi
				if [ "${PN_EVENT_USR1:-0}" = 1 ]; then
					return 131
				fi
				return 130
			fi
			if command -v pn_kill_tree >/dev/null 2>&1; then
				pn_kill_tree "$_lse_pid" TERM 2>/dev/null || :
			else
				kill "$_lse_pid" 2>/dev/null || :
			fi
			wait "$_lse_ppid" 2>/dev/null || :
			wait "$_lse_pid" 2>/dev/null || :
			rm -f "$_lse_fifo" "$PN_TMP/sse.done" "$PN_TMP/sse.rc" 2>/dev/null || :
			return "$_lse_rc"
		fi
	fi
	(
		"$@" 2>> "$PN_TMP/sse.err" | llm_parse 2>> "$PN_TMP/sse.err"
		_lse_prc=$?
		printf '%s\n' "$_lse_prc" > "$PN_TMP/sse.rc"
		: > "$PN_TMP/sse.done"
		kill -USR2 "$$" 2>/dev/null || :
	) &
	_lse_ppid=$!
	_llm_wait_done
	_lse_rc=$?
	if [ "${PN_PAUSED:-0}" = 1 ]; then
		pn_children_signal CONT
		PN_PAUSED=0
	fi
	if [ "${PN_INTERRUPTED:-0}" = 1 ] || [ "${PN_EVENT_USR1:-0}" = 1 ]; then
		if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
			if command -v pn_kill_tree >/dev/null 2>&1; then
				pn_kill_tree "$_lse_ppid" TERM 2>/dev/null || :
			else
				kill "$_lse_ppid" 2>/dev/null || :
			fi
		else
			if command -v pn_kill_tree >/dev/null 2>&1; then
				pn_kill_tree "$_lse_ppid" KILL 2>/dev/null || :
			else
				kill -KILL "$_lse_ppid" 2>/dev/null || :
			fi
		fi
		wait "$_lse_ppid" 2>/dev/null || :
		rm -f "$PN_TMP/sse.done" "$PN_TMP/sse.rc" 2>/dev/null || :
		if [ "${PN_EVENT_KILL:-0}" = 1 ]; then
			command -v pn_exit_kill >/dev/null 2>&1 && pn_exit_kill
		fi
		if [ "${PN_EVENT_USR1:-0}" = 1 ]; then
			return 131
		fi
		return 130
	fi
	wait "$_lse_ppid" 2>/dev/null || :
	rm -f "$PN_TMP/sse.done" "$PN_TMP/sse.rc" 2>/dev/null || :
	return "$_lse_rc"
}

# llm_stream — one LLM call. Live-prints deltas; fills the output files.
# Returns non-zero on empty stream, HTTP error, or a stream that ended
# without a finish/stop marker.
llm_stream() {
	: > "$PN_TMP/content.txt"
	: > "$PN_TMP/thinking.txt"
	: > "$PN_TMP/toolcalls.jsonl"
	: > "$PN_TMP/finish.txt"
	: > "$PN_TMP/usage.txt"
	: > "$PN_TMP/sse.raw"
	: > "$PN_TMP/sse.err"
	: > "$PN_TMP/headers.h"
	: > "$PN_TMP/stream.error"
	: > "$PN_TMP/tool_content"

	_provider=$(llm_kind)
	_timeout=$(pn_limit_num "${PONY_REQUEST_TIMEOUT:-0}")

	case "$_provider" in
	mock)
		_turn=$(cat "$PN_TMP/mock_turn" 2>/dev/null || printf '0')
		_turn=$((_turn + 1))
		printf '%s' "$_turn" > "$PN_TMP/mock_turn"
		_mfile=""
		for _ext in sse txt; do
			_cand="$PONY_MOCK_DIR/$(printf '%03d' "$_turn").$_ext"
			[ -f "$_cand" ] && { _mfile=$_cand; break; }
		done
		if [ -z "$_mfile" ]; then
			pn_warn "mock: turn $_turn not found in $PONY_MOCK_DIR"
			return 1
		fi
		llm_parse < "$_mfile"
		;;
	*)
		_url=$(llm_url)
		_key=$(llm_key | tr -d '\r\n')
		if [ "$_provider" = anthropic ]; then _mode=anthropic; else _mode=openai; fi
		_idle=$(pn_limit_num "${PONY_STREAM_IDLE_TIMEOUT:-300}")
		if pn_have curl; then
			llm_write_curl_cfg "$PN_TMP/curl.cfg" "$_mode" "$_key"
			set -- -sS -N -X POST "$_url" \
				-K "$PN_TMP/curl.cfg" \
				--data-binary "@$PN_TMP/req.json" \
				-D "$PN_TMP/headers.h"
			_connect=$(pn_limit_num "${PONY_CONNECT_TIMEOUT:-30}")
			[ "$_connect" -gt 0 ] && set -- "$@" --connect-timeout "$_connect"
			[ "$_timeout" -gt 0 ] && set -- "$@" --max-time "$_timeout"
			[ "$_idle" -gt 0 ] && set -- "$@" --speed-limit 1 --speed-time "$_idle"
			llm_stream_exec curl "$@"
		elif pn_have wget; then
			set -- -q -O -
			if [ "$_timeout" -gt 0 ]; then
				set -- "$@" --read-timeout="$_timeout"
			elif [ "$_idle" -gt 0 ]; then
				set -- "$@" --read-timeout="$_idle"
			fi
			if [ "$_mode" = anthropic ]; then
				set -- "$@" \
					--header='content-type: application/json' \
					--header="x-api-key: $_key" \
					--header='anthropic-version: 2023-06-01'
			else
				set -- "$@" \
					--header='content-type: application/json' \
					--header="authorization: Bearer $_key"
			fi
			set -- "$@" --post-file="$PN_TMP/req.json" "$_url"
			llm_stream_exec wget "$@"
		else
			pn_die "no curl or wget found"
		fi
		;;
	esac

	# normalize: parser may not create the file when there were no tool calls
	[ -f "$PN_TMP/toolcalls.jsonl" ] || : > "$PN_TMP/toolcalls.jsonl"

	# HTTP error status?
	if [ -s "$PN_TMP/headers.h" ]; then
		_http=$(LC_ALL=C awk 'NR == 1 { print $2 }' "$PN_TMP/headers.h" 2>/dev/null)
		case "$_http" in
			4[0-9][0-9] | 5[0-9][0-9])
				printf 'HTTP %s\n' "$_http" > "$PN_TMP/stream.error"
				return 1
				;;
		esac
	fi

	# did anything come back?
	if [ ! -s "$PN_TMP/finish.txt" ] && [ ! -s "$PN_TMP/content.txt" ] \
		&& [ ! -s "$PN_TMP/toolcalls.jsonl" ]; then
		printf 'empty stream (no finish/content)\n' > "$PN_TMP/stream.error"
		return 1
	fi

	# A complete stream must carry a finish/stop marker. A connection cut
	# mid-answer leaves partial content without finish_reason; treating that
	# as success would persist a truncated assistant message.
	if [ ! -s "$PN_TMP/finish.txt" ]; then
		printf 'stream ended without finish_reason\n' > "$PN_TMP/stream.error"
		return 1
	fi
	_finish_val=$(cat "$PN_TMP/finish.txt" 2>/dev/null)
	case "$_finish_val" in
		error)
			printf 'stream error (finish_reason=error)\n' > "$PN_TMP/stream.error"
			return 1
			;;
	esac
	return 0
}