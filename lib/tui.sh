if ! command -v media_attach_add >/dev/null 2>&1 && [ -n "${PN_AWK:-}" ]; then
	_mlib=${PN_AWK%/awk}
	[ -f "$_mlib/media.sh" ] && . "$_mlib/media.sh"
fi

# tui.sh — terminal UI: colors, banner, prompt loop, slash-commands, rendering.
#
# Deliberately line-oriented: works on any POSIX sh + a bare terminal (no
# raw mode, no tput requirements). Streaming deltas are printed by the awk
# parser as they arrive; this module renders everything around them.

# ---------------------------------------------------------------------------
# colors

tui_color_init() {
	PN_COLOR=0
	case "${PONY_NO_COLOR:-0}" in
		1 | true | yes | on) PN_COLOR=0 ;;
		*)
			case "${PONY_COLOR:-auto}" in
				always | on | yes | true) PN_COLOR=1 ;;
				never | off | no | 0 | false) PN_COLOR=0 ;;
				*)
					if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
						PN_COLOR=1
					fi
					;;
			esac
			;;
	esac
	if [ "$PN_COLOR" = 1 ]; then
		PN_C_RESET=$(printf '\033[0m')
		PN_C_BOLD=$(printf '\033[1m')
		PN_C_DIM=$(printf '\033[2m')
		PN_C_GRAY=$(printf '\033[90m')
		PN_C_RED=$(printf '\033[31m')
		PN_C_GREEN=$(printf '\033[32m')
		PN_C_YELLOW=$(printf '\033[33m')
		PN_C_BLUE=$(printf '\033[34m')
	else
		PN_C_RESET=""; PN_C_BOLD=""; PN_C_DIM=""; PN_C_GRAY=""
		PN_C_RED=""; PN_C_GREEN=""; PN_C_YELLOW=""
		PN_C_BLUE=""
	fi
}

# ---------------------------------------------------------------------------
# rendering

tui_note() { # MSG — dim status note on its own line
	{ pn_is_quiet || pn_is_raw; } && return 0
	printf '\n%s%s%s\n' "$PN_C_DIM" "  $*" "$PN_C_RESET"
}

tui_marker() { # MSG — dim marker line without leading blank/indent
	{ pn_is_quiet || pn_is_raw; } && return 0
	printf '%s%s%s\n' "$PN_C_DIM" "$*" "$PN_C_RESET"
}

tui_event() { # MSG — gray event marker without leading blank/indent
	{ pn_is_quiet || pn_is_raw; } && return 0
	printf '%s%s%s\n' "${PN_C_GRAY:-$PN_C_DIM}" "$*" "$PN_C_RESET"
}

tui_banner() {
	{ pn_is_quiet || pn_is_raw; } && return 0
	_ctx="${PONY_MODEL_CONTEXT:-${PN_MODEL_CTX:-0}}"
	pn_export_line PONY_COMPACT "${PONY_COMPACT:-auto}"
	pn_export_line PONY_INPUT_FILE "${PONY_INPUT_FILE:-}"
	pn_export_line PONY_MODE "${PONY_MODE:-build}"
	pn_export_line PONY_MODEL "$PONY_MODEL"
	pn_export_line PONY_MODEL_CONTEXT "$_ctx"
	pn_export_line PONY_PID "${PONY_PID:-$$}"
	pn_export_line PONY_PROVIDER "$PONY_PROVIDER"
	pn_export_line PONY_SESSION "${PN_SESSION_NAME:-}"
	pn_export_line PONY_SESSION_DIR "$PWD"
	pn_export_line PONY_OUTPUT_FILE "${PONY_OUTPUT_FILE:-${PN_SESSION_FILE:-}}"
	pn_export_line PONY_VARIANT "${PONY_VARIANT:-}"
	pn_export_line PONY_VERSION "${PONY_VERSION:-$PN_VERSION}"
	if [ -n "${PN_GOAL:-}" ]; then
		pn_export_line PONY_GOAL "$PN_GOAL_STATUS"
	fi
}

# tui_tool_call NAME ARGS_FILE
tui_tool_call() {
	{ pn_is_quiet || pn_is_raw; } && return 0
	_pv=$(pn_preview "$2" 90)
	printf ' %s%s%s %s%s%s\n' \
		"$PN_C_YELLOW" "$1" "$PN_C_RESET" "$PN_C_DIM" "$_pv" "$PN_C_RESET"
}

# tui_tool_result RC MS RESULT_FILE
tui_tool_result() {
	{ pn_is_quiet || pn_is_raw; } && return 0
	_rc=$1
	pn_file_size "$3"; _sz=$PN_SIZE
	if [ "$_rc" -eq 0 ]; then
		printf '   %s- %sok%s %s(%s ms, %s bytes)%s\n' \
			"$PN_C_DIM" "$PN_C_GREEN" "$PN_C_DIM" "$PN_C_DIM" "$2" "${_sz:-0}" "$PN_C_RESET"
	else
		printf '   %s- %serror%s %s(%s ms, rc=%s)%s\n' \
			"$PN_C_DIM" "$PN_C_RED" "$PN_C_DIM" "$PN_C_DIM" "$2" "$_rc" "$PN_C_RESET"
	fi
}

tui_turn_stats() { # MS ITER
	{ pn_is_quiet || pn_is_raw; } && return 0
	_stats_color=${PN_C_GRAY:-$PN_C_DIM}
	limit_value_show_set "${PONY_MAX_ITER:-off}"; _ts_iter=$PN_LIMIT_SHOW
	limit_value_show_set "${PONY_MAX_TOOL_CALLS:-off}"; _ts_tc=$PN_LIMIT_SHOW
	limit_value_show_set "${PONY_MAX_TOKENS_IN:-off}"; _ts_in=$PN_LIMIT_SHOW
	limit_value_show_set "${PONY_MAX_TOKENS_OUT:-off}"; _ts_out=$PN_LIMIT_SHOW
	printf '\n%s[end] %s ms | iter %s/%s | calls %s/%s | in %s/%s | out %s/%s%s\n' \
		"$_stats_color" "$1" \
		"$2" "$_ts_iter" \
		"${PN_TOOL_CALLS_TOTAL:-0}" "$_ts_tc" \
		"${PN_LAST_IN_TOKENS:-0}" "$_ts_in" \
		"${PN_LAST_OUT_TOKENS:-0}" "$_ts_out" "$PN_C_RESET"
}

# tui_btw_stats MS IN_TOKENS OUT_TOKENS — btw request summary line.
# Iteration/tool-call counters do not apply to btw and are rendered as -/-.
tui_btw_stats() {
	{ pn_is_quiet || pn_is_raw; } && return 0
	_stats_color=${PN_C_GRAY:-$PN_C_DIM}
	limit_value_show_set "${PONY_MAX_TOKENS_IN:-off}"; _ts_in=$PN_LIMIT_SHOW
	limit_value_show_set "${PONY_MAX_TOKENS_OUT:-off}"; _ts_out=$PN_LIMIT_SHOW
	printf '\n%s[end] %s ms | iter -/- | calls -/- | in %s/%s | out %s/%s%s\n' \
		"$_stats_color" "$1" "$2" "$_ts_in" "$3" "$_ts_out" "$PN_C_RESET"
}

tui_stream_error() {
	if [ -s "$PN_TMP/stream.error" ]; then
		printf '%s  error: %s%s\n' "$PN_C_RED" "$(cat "$PN_TMP/stream.error")" "$PN_C_RESET" >&2
	fi
	printf '%s\n' "${PN_C_RED}  last response:${PN_C_RESET}" >&2
	if [ -s "$PN_TMP/headers.h" ]; then
		head -3 "$PN_TMP/headers.h" | sed 's/^/  /' >&2
	fi
	if [ -s "$PN_TMP/sse.err" ]; then
		tail -5 "$PN_TMP/sse.err" | sed 's/^/  /' >&2
	fi
	if [ -s "$PN_TMP/sse.raw" ]; then
		tail -5 "$PN_TMP/sse.raw" | cut -c1-200 | sed 's/^/  /' >&2
	fi
}

# ---------------------------------------------------------------------------
# line editor / prompt loop

# tui_read_line PROMPT [INITIAL] — read one editable line from the terminal.
# Puts the tty in noncanonical/no-echo/no-isig mode, runs the POSIX-awk line
# editor (lib/awk/lineedit.awk) with per-byte reads via dd, restores the tty
# and returns the accepted line on stdout (status 0; 130 = Ctrl-C cancel,
# 1 = EOF/Ctrl-D; 11 = Shift+Tab mode toggle with current buffer returned;
# 12 = Ctrl-E editor request; 13 = Ctrl-R refresh request; 14 = Ctrl-T
# variant cycle request, current buffer returned).
# Falls back to plain `read` when there is no tty/stty/dd.
tui_read_line() {
	_rl_prompt=$1
	_rl_init=${2:-}
	if [ ! -t 0 ] || ! pn_have stty || ! pn_have dd; then
		printf '%s' "$_rl_prompt" >&2
		IFS= read -r _rl_line || { printf '\n' >&2; return 1; }
		printf '%s' "$_rl_init$_rl_line"
		return 0
	fi
	_rl_saved=$(stty -g 2>/dev/null) || _rl_saved=""
	if ! stty -icanon -echo -isig min 1 time 0 2>/dev/null; then
		printf '%s' "$_rl_prompt" >&2
		IFS= read -r _rl_line || { printf '\n' >&2; return 1; }
		printf '%s' "$_rl_init$_rl_line"
		return 0
	fi
	_rl_marker="$PN_TMP/tui_event.hit"
	rm -f "$_rl_marker" 2>/dev/null || :
	_rl_cols=${COLUMNS:-}
	if _rl_sz=$(stty size 2>/dev/null); then
		case "$_rl_sz" in
			*' '*) _rl_cols=${_rl_sz#* } ;;
		esac
	fi
	case "$_rl_cols" in '' | *[!0-9]* | 0 | 1 | 2 | 3) _rl_cols=80 ;; esac
	LC_ALL=C awk -f "$PN_AWK/lineedit.awk" \
		-v PROMPT="$_rl_prompt" -v INITIAL="$_rl_init" -v TTY="/dev/tty" \
		-v HISTORY="${PONY_HISTORY_FILE:-${PONY_DATA_DIR:-$PONY_HOME}/history}" \
		-v HMAX="${PONY_HISTORY_MAX:-500}" -v COLS="$_rl_cols" < /dev/tty &
	_rl_awk=$!
	(
		_rl_sleep=""
		trap 'kill "$_rl_sleep" 2>/dev/null; exit 0' TERM INT
		_rl_iv=${PONY_INPUT_POLL_INTERVAL:-10}
		case "$_rl_iv" in '' | *[!0-9.]*) _rl_iv=10 ;; esac
		while kill -0 "$_rl_awk" 2>/dev/null; do
			_rl_new=0
			if [ -n "${PONY_INPUT_FILE:-}" ] && [ -f "$PONY_INPUT_FILE" ]; then
				_rl_meta=$(stat -c '%s:%i:%y' "$PONY_INPUT_FILE" 2>/dev/null) || _rl_meta=""
				_rl_last=""; [ -f "$PN_TMP/input.meta" ] && { IFS= read -r _rl_last < "$PN_TMP/input.meta" 2>/dev/null || :; }
				_rl_off=0; [ -f "$PN_TMP/input.offset" ] && { IFS= read -r _rl_off < "$PN_TMP/input.offset" 2>/dev/null || :; }
				case "$_rl_off" in '' | *[!0-9]*) _rl_off=0 ;; esac
				_rl_sz=${_rl_meta%%:*}
				case "$_rl_sz" in '' | *[!0-9]*) _rl_sz=0 ;; esac
				if [ "$_rl_sz" -gt "$_rl_off" ]; then
					_rl_new=1
				elif [ -n "$_rl_meta" ] && [ "$_rl_meta" != "$_rl_last" ] && [ "$_rl_sz" -gt 0 ]; then
					_rl_new=1
				fi
			fi
			_rl_bg_active=0
			if command -v bg_session_pending >/dev/null 2>&1; then
				bg_session_pending
				[ "${PN_BG_READY:-0}" = 1 ] && _rl_new=1
				[ "${PN_BG_PENDING:-0}" = 1 ] && _rl_bg_active=1
			fi
			if [ "$_rl_new" = 1 ] || [ -f "$PN_TMP/sig.usr1" ] || [ -f "$PN_TMP/sig.usr2" ]; then
				: > "$_rl_marker" 2>/dev/null || :
				kill -TERM "$_rl_awk" 2>/dev/null || :
				break
			fi
			_rl_tick=$_rl_iv
			if [ "$_rl_bg_active" = 1 ]; then
				_rl_tick=0.25
				case "$_rl_iv" in 0.*) _rl_tick=$_rl_iv ;; esac
			fi
			sleep "$_rl_tick" 2>/dev/null &
			_rl_sleep=$!
			wait "$_rl_sleep" 2>/dev/null || :
			kill "$_rl_sleep" 2>/dev/null || :
			_rl_sleep=""
		done
	) &
	_rl_watch=$!
	wait "$_rl_awk" 2>/dev/null
	_rl_rc=$?
	if kill -0 "$_rl_awk" 2>/dev/null; then
		kill -TERM "$_rl_awk" 2>/dev/null || :
		wait "$_rl_awk" 2>/dev/null || :
		_rl_rc=15
		: > "$_rl_marker" 2>/dev/null || :
	fi
	kill "$_rl_watch" 2>/dev/null || :
	wait "$_rl_watch" 2>/dev/null || :
	if [ -n "${PN_INTERRUPTED:-0}" ] && [ "${PN_INTERRUPTED:-0}" = 1 ] && [ ! -f "$_rl_marker" ]; then
		PN_INTERRUPTED=0
		_rl_rc=130
	fi
	if [ -f "$_rl_marker" ]; then
		printf '\r\033[J' > /dev/tty 2>/dev/null || :
		rm -f "$_rl_marker" 2>/dev/null || :
		_rl_rc=15
	fi
	if [ -n "$_rl_saved" ]; then
		stty "$_rl_saved" 2>/dev/null || stty sane 2>/dev/null
	else
		stty sane 2>/dev/null
	fi
	return "$_rl_rc"
}

# tui_prompt_text — editable-input prompt: build (green) >, plan (yellow) >,
# btw (gray) >.
tui_prompt_text() {
	_pm_v="[${PONY_VARIANT:-(none)}] "
	case "${PONY_MODE:-build}" in
		plan) printf '🦄 %splan%s %s> ' "$PN_C_YELLOW" "$PN_C_RESET" "$_pm_v" ;;
		btw)  printf '🦄 %sbtw%s %s> ' "$PN_C_GRAY" "$PN_C_RESET" "$_pm_v" ;;
		*)    printf '🦄 %sbuild%s %s> ' "$PN_C_GREEN" "$PN_C_RESET" "$_pm_v" ;;
	esac
}

# tui_submit_line TEXT — send a normal input line: btw mode performs a
# side question (not saved), otherwise appends the user message and runs a turn.
tui_submit_line() {
	_tss_line=${1:-}
	[ -n "$_tss_line" ] || return 0
	if [ "${PONY_MODE:-build}" = btw ]; then
		tui_btw "$_tss_line"
	else
		agent_user_message "$_tss_line"
		agent_turn
	fi
}

# tui_history_add LINE — append a non-empty single-line input to the TUI
# history file (consecutive duplicates skipped, size capped).
tui_history_add() {
	_tha_line=$1
	[ -n "$_tha_line" ] || return 0
	case "$_tha_line" in *"$PN_NL"*) return 0 ;; esac
	_tha_file="${PONY_HISTORY_FILE:-${PONY_DATA_DIR:-$PONY_HOME}/history}"
	_tha_max=${PONY_HISTORY_MAX:-500}
	case "$_tha_max" in '' | *[!0-9]* | 0) _tha_max=500 ;; esac
	pn_path_dir "$_tha_file"
	( umask 077 && mkdir -p "$PN_DIR" 2>/dev/null )
	if [ -f "$_tha_file" ] && [ "$(tail -n 1 "$_tha_file" 2>/dev/null)" = "$_tha_line" ]; then
		return 0
	fi
	( umask 077 && printf '%s\n' "$_tha_line" >> "$_tha_file" ) 2>/dev/null || return 0
	pn_file_lines "$_tha_file"; _tha_n=$PN_LINES
	if [ "$_tha_n" -gt "$_tha_max" ]; then
		_tha_tmp=$(mktemp "${_tha_file}.XXXXXX" 2>/dev/null) || _tha_tmp=""
		if [ -n "$_tha_tmp" ]; then
			tail -n "$_tha_max" "$_tha_file" > "$_tha_tmp" 2>/dev/null && \
				mv "$_tha_tmp" "$_tha_file" 2>/dev/null || \
				rm -f "$_tha_tmp" 2>/dev/null
		fi
	fi
	return 0
}

# tui_capture_command CMD — run CMD in the exec shell (stdin from /dev/null so
# interactive programs cannot hang the TUI) and capture stdout+stderr; used by
# !!cmd to feed command output into the editable prompt.
tui_capture_command() {
	"${PONY_EXEC_SHELL:-/bin/sh}" -c "$1" </dev/null 2>&1
}

# tui_bang_command LINE — execute !!cmd / /!!cmd, show its output on screen
# (when a terminal is available) and put it into the prompt draft.
tui_bang_command() {
	_tbc_cmd=$1
	case "$_tbc_cmd" in
		/!!*) _tbc_cmd=${_tbc_cmd#/!!} ;;
		!!*)  _tbc_cmd=${_tbc_cmd#!!} ;;
	esac
	_tbc_out=$(tui_capture_command "$_tbc_cmd")
	_tbc_rc=$?
	if [ -n "$_tbc_out" ]; then
		if [ -w /dev/tty ]; then
			printf '%s\n' "$_tbc_out" > /dev/tty 2>/dev/null || printf '%s\n' "$_tbc_out" >&2
		else
			printf '%s\n' "$_tbc_out" >&2
		fi
	elif [ "$_tbc_rc" -ne 0 ]; then
		printf '!! exit %s\n' "$_tbc_rc" >&2
	fi
	_draft=$_tbc_out
	return 2
}

# tui_editor_cmd — pick the editor: PONY_EDITOR, $VISUAL, $EDITOR.
tui_editor_cmd() {
	if [ -n "${PONY_EDITOR:-}" ]; then
		printf '%s' "$PONY_EDITOR"
	elif [ -n "${VISUAL:-}" ]; then
		printf '%s' "$VISUAL"
	else
		printf '%s' "${EDITOR:-}"
	fi
}

# tui_edit_message [INITIAL] — edit INITIAL (or an empty buffer) in the
# external editor; prints the saved non-empty text on stdout. Status 1 when
# no editor is configured, the editor fails, or the buffer stays empty.
tui_edit_message() {
	_tem_init=${1:-}
	_tem_ed=$(tui_editor_cmd)
	if [ -z "$_tem_ed" ]; then
		pn_warn "no editor: set VISUAL or EDITOR (or PONY_EDITOR)"
		return 1
	fi
	_tem_file="$PN_TMP/editor.txt"
	printf '%s' "$_tem_init" > "$_tem_file" || return 1
	if [ -t 0 ] && [ -r /dev/tty ] && [ -w /dev/tty ]; then
		/bin/sh -c "$_tem_ed \"\$1\"" _ "$_tem_file" </dev/tty >/dev/tty 2>&1
	else
		/bin/sh -c "$_tem_ed \"\$1\"" _ "$_tem_file"
	fi || {
		pn_warn "editor failed: $_tem_ed"
		return 1
	}
	_tem_txt=$(cat "$_tem_file" 2>/dev/null)
	[ -n "$_tem_txt" ] || return 1
	printf '%s' "$_tem_txt"
	return 0
}

# tui_btw QUESTION — ask a side question that sees the current session
# context but is neither saved to the session nor given tools.
tui_btw() {
	_tb_q=$1
	if [ -z "$_tb_q" ]; then
		pn_warn "btw: empty question"
		return 1
	fi
	cp "$PN_TMP/messages.jsonl" "$PN_TMP/btw_msgs.jsonl" 2>/dev/null || : > "$PN_TMP/btw_msgs.jsonl"
	_tb_esc=$(printf '%s' "$_tb_q" | json_esc)
	_tb_att=""
	if command -v media_pending_field >/dev/null 2>&1; then
		_tb_att=$(media_pending_field)
	fi
	printf '{"role":"user","content":"[Side question about the conversation above. Answer it briefly; do not call tools or modify files. This exchange is not saved to the session.]\\n%s"%s}\n' \
		"$_tb_esc" "$_tb_att" >> "$PN_TMP/btw_msgs.jsonl"
	[ -n "$_tb_att" ] && command -v media_pending_reset >/dev/null 2>&1 && media_pending_reset
	if ! pn_is_quiet && ! pn_is_raw; then
		printf '%s[bwt]%s\n' "$PN_C_GRAY" "$PN_C_RESET"
	fi
	_tb_live=1
	pn_is_quiet && _tb_live=0
	llm_req_env_save
	PN_REQ_MSGS="$PN_TMP/btw_msgs.jsonl"
	PN_REQ_TOOLS=""
	PN_LIVE="$_tb_live"
	unset PN_REQ_MAX_TOKENS 2>/dev/null || :
	pn_now_ms_set
	_tb_t0=$PN_NOW_MS
	llm_build_request
	pn_file_size "$PN_TMP/req.json"
	_tb_in=$(((PN_SIZE + 3) / 4))
	llm_stream
	_tb_rc=$?
	pn_now_ms_set
	_tb_ms=$((PN_NOW_MS - _tb_t0))
	llm_req_env_restore
	pn_usage_read "$PN_TMP/usage.txt"
	[ "$PN_USAGE_IN" -ge 0 ] 2>/dev/null && _tb_in=$PN_USAGE_IN
	if [ "$PN_USAGE_OUT" -ge 0 ] 2>/dev/null; then
		_tb_out=$PN_USAGE_OUT
	else
		pn_file_size "$PN_TMP/content.txt"
		_tb_out=$(((PN_SIZE + 3) / 4))
	fi
	if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
		PN_INTERRUPTED=0
		tui_note "btw interrupted"
		return 130
	fi
	if pn_is_quiet; then
		if [ "$_tb_rc" -eq 0 ] && [ -s "$PN_TMP/content.txt" ]; then
			cat "$PN_TMP/content.txt"
			pn_ends_nl "$PN_TMP/content.txt" || printf '\n'
		fi
		return "$_tb_rc"
	fi
	if [ "$_tb_rc" -ne 0 ]; then
		printf '\n'
		tui_note "btw failed"
		tui_stream_error
		return 1
	fi
	tui_btw_stats "$_tb_ms" "$_tb_in" "$_tb_out"
	return 0
}

# tui_export [FILE] — export the current session JSON to FILE, or by default
# to ${PONY_DATA_DIR:-$PONY_HOME}/exports/<session>.json (~/.pony/exports).
tui_export() {
	_te_arg=${1:-}
	if [ -z "$_te_arg" ]; then
		_te_dir="${PONY_DATA_DIR:-$PONY_HOME}/exports"
		( umask 077 && mkdir -p "$_te_dir" ) 2>/dev/null
		_te_arg="$_te_dir/${PN_SESSION_NAME:-session}.json"
	else
		case "$_te_arg" in
			"~/"*) _te_arg="$HOME/${_te_arg#\~/}" ;;
		esac
		if [ -d "$_te_arg" ]; then
			_te_arg="$_te_arg/${PN_SESSION_NAME:-session}.json"
		fi
	fi
	if session_export "$_te_arg"; then
		printf '%sexported: %s%s\n' "$PN_C_DIM" "$_te_arg" "$PN_C_RESET"
		return 0
	fi
	return 1
}

# tui_import FILE — import an exported session file; cwd becomes $PWD.
tui_import() {
	_ti_file=$1
	if [ -z "$_ti_file" ]; then
		tui_note "usage: /import FILE"
		return 1
	fi
	case "$_ti_file" in
		"~/"*) _ti_file="$HOME/${_ti_file#\~/}" ;;
	esac
	if session_import "$_ti_file" "$PWD"; then
		printf '%simported: %s%s\n' "$PN_C_DIM" "$PN_IMPORTED_NAME" "$PN_C_RESET"
		return 0
	fi
	return 1
}

# ---------------------------------------------------------------------------
# TUI command handlers (kept small; tui_dispatch_line routes each slash
# command and returns 0 handled, 1 normal prompt, 2 draft ready, 9 quit).

# tui_cmd_shell LINE — run a !cmd or /!cmd shell escape.
tui_cmd_shell() {
	_tcs_cmd=$1
	case "$_tcs_cmd" in
		/!*) _tcs_cmd=${_tcs_cmd#/!} ;;
		!*)  _tcs_cmd=${_tcs_cmd#\!} ;;
	esac
	"${PONY_EXEC_SHELL:-/bin/sh}" -c "$_tcs_cmd"
}

# tui_switch_report — print variables changed by the last pn_switch_run.
tui_switch_report() {
	[ -n "${PN_SWITCH_REPORT:-}" ] && printf '%s\n' "$PN_SWITCH_REPORT"
	return 0
}

# tui_cmd_mode LINE — /plan, /build, /btw and /mode [NAME].
tui_cmd_mode() {
	_tcm_line=$1
	case "$_tcm_line" in
		/mode) pn_export_line PONY_MODE "${PONY_MODE:-build}" ;;
		/plan)
			if pn_switch_run mode_set plan; then tui_switch_report; fi
			;;
		/build)
			if pn_switch_run mode_set build; then tui_switch_report; fi
			;;
		/btw)
			if pn_switch_run mode_set btw; then tui_switch_report; fi
			;;
		/mode\ *)
			if pn_switch_run mode_set "${_tcm_line#/mode }"; then tui_switch_report; fi
			;;
	esac
}

# tui_cmd_model ARG — show the active model or select a model/variant.
tui_cmd_model() {
	_tcm_arg=${1:-}
	if [ -z "$_tcm_arg" ]; then
		pn_export_line PONY_MODEL "$PONY_MODEL"
		pn_export_line PONY_MODEL_CONTEXT "${PONY_MODEL_CONTEXT:-${PN_MODEL_CTX:-0}}"
		pn_export_line PONY_MODEL_OUTPUT "${PONY_MODEL_OUTPUT:-${PN_MODEL_OUT:-0}}"
		pn_export_line PONY_MODEL_WIRE "${PONY_MODEL_WIRE:-${PN_MODEL_WIRE:-$PONY_MODEL}}"
		pn_export_line PONY_PROVIDER "$PONY_PROVIDER"
		pn_export_line PONY_VARIANT "${PONY_VARIANT:-}"
		return 0
	fi
	if pn_switch_run config_switch_model "$_tcm_arg"; then
		tui_switch_report
	fi
}

# tui_cmd_variant ARG — show or switch the model variant.
tui_cmd_variant() {
	_tcv_arg=${1:-}
	if [ -z "$_tcv_arg" ]; then
		pn_export_line PONY_VARIANT "${PONY_VARIANT:-}"
		return 0
	fi
	if pn_switch_run config_switch_variant "$_tcv_arg"; then
		tui_switch_report
	fi
}

# tui_cmd_provider ARG — show or switch the provider profile.
tui_cmd_provider() {
	_tcp_arg=${1:-}
	if [ -z "$_tcp_arg" ]; then
		pn_export_line PONY_API_BASE "$PONY_API_BASE"
		pn_export_line PONY_PROVIDER "$PONY_PROVIDER"
		pn_export_line PONY_PROVIDER_KIND "${PN_PROVIDER_KIND:-?}"
		return 0
	fi
	if pn_switch_run config_switch_provider "$_tcp_arg"; then
		tui_switch_report
	fi
}

# tui_cmd_editor LINE — /editor [TEXT]: edit in $VISUAL/$EDITOR and send.
tui_cmd_editor() {
	_tce_line=$1
	case "$_tce_line" in
		/editor\ *) _tce_init=${_tce_line#/editor } ;;
		*)          _tce_init="" ;;
	esac
	if _tce_txt=$(tui_edit_message "$_tce_init"); then
		tui_submit_line "$_tce_txt"
	fi
}

# tui_cmd_rename LINE — /rename [TITLE].
tui_cmd_rename() {
	_tcr_line=$1
	case "$_tcr_line" in
		/rename)
			if session_rename ""; then
				pn_export_line PONY_TITLE "$PONY_TITLE"
			fi
			;;
		/rename\ *)
			if session_rename "${_tcr_line#/rename }"; then
				pn_export_line PONY_TITLE "$PONY_TITLE"
			fi
			;;
	esac
}

# tui_cmd_reload — /reload: re-source configs/extensions preserving runtime.
tui_cmd_reload() {
	if ! config_reload; then
		return 1
	fi
	_rl_m=$(pn_count_lines "$PN_TMP/modelreg")
	_rl_p=$(pn_count_lines "$PN_TMP/provreg")
	_rl_s=$(pn_count_lines "$PN_TMP/skills.tsv")
	set -- $PN_TOOLS_ENABLED
	_rl_t=$#
	printf '%sreloaded: models=%s providers=%s tools=%s skills=%s%s\n' \
		"$PN_C_DIM" "$_rl_m" "$_rl_p" "$_rl_t" "$_rl_s" "$PN_C_RESET"
}

# tui_cmd_title LINE — /title [TEXT]: show or change the session title.
tui_cmd_title() {
	_tct_line=$1
	case "$_tct_line" in
		/title\ *) _tct_arg=${_tct_line#/title } ;;
		*)          _tct_arg="" ;;
	esac
	if [ -z "$_tct_arg" ]; then
		pn_export_line PONY_TITLE "${PONY_TITLE:-}"
		return 0
	fi
	if session_rename "$_tct_arg"; then
		pn_export_line PONY_TITLE "$PONY_TITLE"
	fi
}

# tui_cmd_vars LINE — /vars [NAME]: list PONY_* runtime variables
# or one variable as an export assignment.
tui_cmd_vars() {
	_tv_line=$1
	case "$_tv_line" in
		/vars\ *) _tv_arg=${_tv_line#/vars } ;;
		*)        _tv_arg="" ;;
	esac
	pn_vars_show "$_tv_arg"
}

# tui_cmd_revert LINE — /revert [N]: remove the last N messages (default 1)
# and redraw the remaining transcript on screen.
tui_cmd_revert() {
	_tr_line=$1
	case "$_tr_line" in
		/revert\ *) _tr_arg=${_tr_line#/revert } ;;
		*)          _tr_arg=1 ;;
	esac
	_tr_out=$(session_revert "$_tr_arg")
	_tr_rc=$?
	if [ "$_tr_rc" -ne 0 ]; then
		[ -n "$_tr_out" ] && printf '%s\n' "$_tr_out"
		return "$_tr_rc"
	fi
	if ! pn_is_quiet && ! pn_is_raw; then
		if [ -t 1 ] && [ "${TERM:-dumb}" != dumb ]; then
			printf '\033[H\033[2J'
		fi
		if [ -s "$PN_TMP/messages.jsonl" ]; then
			session_render_file "$PN_TMP/messages.jsonl" 0 "${PONY_RESUME_TOOL_MAX:-400}"
		fi
	fi
	[ -n "$_tr_out" ] && printf '%s\n' "$_tr_out"
	return 0
}

# tui_cmd_delete LINE — /delete [ID] or /rm [ID]: delete a session; without an
# argument show a numbered current-directory list and prompt for a choice.
tui_cmd_delete() {
	_tcd_line=$1
	case "$_tcd_line" in
		/delete\ *) _tcd_id=${_tcd_line#/delete } ;;
		/rm\ *)     _tcd_id=${_tcd_line#/rm } ;;
		*)          _tcd_id="" ;;
	esac
	if [ -z "$_tcd_id" ]; then
		session_list cwd
		printf '%sindex or id to delete> %s' "$PN_C_DIM" "$PN_C_RESET"
		IFS= read -r _tcd_id || return 0
		[ -n "$_tcd_id" ] || return 0
	fi
	_tcd_was=${PN_SESSION_FILE:-}
	if _tcd_del=$(session_delete "$_tcd_id"); then
		if [ -n "$_tcd_was" ] && [ "$_tcd_was" != "${PN_SESSION_FILE:-}" ]; then
			printf '%sdeleted: %s (new session: %s)%s\n' \
				"$PN_C_DIM" "$_tcd_del" "${PN_SESSION_NAME:-?}" "$PN_C_RESET"
		else
			printf '%sdeleted: %s%s\n' "$PN_C_DIM" "$_tcd_del" "$PN_C_RESET"
		fi
	fi
}

# tui_cmd_limit LINE — /limit [FIELD VALUE | off]: show or set per-turn limits.
tui_cmd_limit() {
	_tcl_line=$1
	case "$_tcl_line" in
		/limit\ *) _tcl_arg=${_tcl_line#/limit } ;;
		*)         _tcl_arg="" ;;
	esac
	_tcl_show() {
		limits_show_env
	}
	if [ -z "$_tcl_arg" ]; then
		_tcl_show
		return 0
	fi
	_tcl_before=$(pn_switch_snapshot)
	case "$_tcl_arg" in
		off | none | unlimited | 0)
			limit_set_field max-tokens-in off
			limit_set_field max-tokens-out off
			limit_set_field max-tool-calls off
			limit_set_field max-iter off
			;;
		*' '*)
			_tcl_field=${_tcl_arg%% *}
			_tcl_val=${_tcl_arg#* }
			if ! limit_set_field "$_tcl_field" "$_tcl_val"; then
				return 1
			fi
			;;
		*)
			if ! limit_set_field max-iter "$_tcl_arg"; then
				return 1
			fi
			;;
	esac
	PN_SWITCH_REPORT=$(pn_switch_changes "$_tcl_before" "$(pn_switch_snapshot)")
	tui_switch_report
	return 0
}

# tui_cmd_tools — list active tools.
tui_cmd_tools() {
	for _tct_name in $(tool_names); do
		printf '  %s\n' "$_tct_name"
	done
}

# tui_cmd_stats — session/context summary.
tui_cmd_stats() {
	_tcst_est=$(compact_context_estimate)
	_tcst_ctx=$(compact_ctx_limit)
	printf 'mode:     %s\ntools:    %s\ngoal:     %s\nmodel:    %s (wire %s)\nprovider: %s (%s)\nbase:     %s\nsession:  %s\nmessages: %s\ncontext:  ~%s / %s tokens\ncompact:  %s (reserve %s, keep %s)\n' \
		"${PONY_MODE:-build}" "$(tool_names)" \
		"${PN_GOAL:+${PN_GOAL_STATUS:-—} ${PN_GOAL_ROUNDS:-0}/${PONY_GOAL_MAX_ROUNDS:-50}}" \
		"${PONY_MODEL}${PONY_VARIANT:+#$PONY_VARIANT}" "${PN_MODEL_WIRE:-$PONY_MODEL}" \
		"$PONY_PROVIDER" "${PN_PROVIDER_KIND:-?}" \
		"$(llm_url)" "${PN_SESSION_NAME:-—}" \
		"$(msg_count)" "$_tcst_est" "$_tcst_ctx" \
		"${PONY_COMPACT:-auto}" \
		"${PONY_COMPACT_RESERVE:-16384}" \
		"${PONY_COMPACT_KEEP_TOKENS:-20000}"
	printf 'tokens in: %s\ntokens out: %s\nsteps: %s\ntool calls: %s\n' \
		"${PN_LAST_IN_TOKENS:-0}" "${PN_LAST_OUT_TOKENS:-0}" \
		"${PN_ITER:-0}" "${PN_TOOL_CALLS_TOTAL:-0}"
	limits_show
}

# tui_cmd_attach LINE — queue media file for the next user prompt (type auto).
tui_cmd_attach() {
	_tca_line=$1
	case "$_tca_line" in
		/attach\ *) _tca_arg=${_tca_line#/attach } ;;
		*)          _tca_arg="" ;;
	esac
	if [ -z "$_tca_arg" ] || ! command -v media_attach_add >/dev/null 2>&1; then
		printf '%susage: /attach <file>%s\n' "$PN_C_DIM" "$PN_C_RESET"
		return 1
	fi
	_tca_path=$_tca_arg
	case "$_tca_path" in
		\"*\" | \'*\') _tca_path=${_tca_path#?}; _tca_path=${_tca_path%?} ;;
	esac
	if media_attach_add auto "$_tca_path"; then
		printf '%sattached: %s%s\n' "$PN_C_DIM" "$_tca_path" "$PN_C_RESET"
	else
		return 1
	fi
}

# tui_cmd_send LINE — /send <session_id/index> <event_json>: append to session input.
tui_cmd_send() {
	_tcs_line=$1
	case "$_tcs_line" in
		/send\ *) _tcs_rest=${_tcs_line#/send } ;;
		*) _tcs_rest="" ;;
	esac
	case "$_tcs_rest" in
		*" "*) _tcs_sid=${_tcs_rest%% *}; _tcs_ev=${_tcs_rest#* } ;;
		*) _tcs_sid=$_tcs_rest; _tcs_ev="" ;;
	esac
	while :; do
		case "$_tcs_ev" in ' '*) _tcs_ev=${_tcs_ev#?} ;; *) break ;; esac
	done
	if [ -z "$_tcs_sid" ] || [ -z "$_tcs_ev" ]; then
		pn_warn "usage: /send <session_id/index> <event_json>"
		return 1
	fi
	if [ "$_tcs_ev" = "-" ]; then
		IFS= read -r _tcs_ev || _tcs_ev=""
	fi
	if [ -z "$_tcs_ev" ]; then
		pn_warn "send: empty event"
		return 1
	fi
	if session_send_event "$_tcs_sid" "$_tcs_ev"; then
		tui_note "sent event to $_tcs_sid"
	else
		return 1
	fi
}

# tui_cmd_ps — list current pony process and its subprocesses.
tui_cmd_ps() {
	pn_ps_report
}

# tui_dispatch_line LINE — handle one accepted input line.
# Status: 0 handled (stay in loop), 1 = send as a normal prompt,
# 2 handled (draft was updated), 9 = quit.
tui_dispatch_line() {
	_tdl_line=$1
	case "$_tdl_line" in
		/help)                tui_help ;;
		/quit | /exit | /q)   return 9 ;;
		/mode | /plan | /build | /btw | /mode\ *) tui_cmd_mode "$_tdl_line" ;;
		/limit | /limit\ *)   tui_cmd_limit "$_tdl_line" ;;
		/model)               tui_cmd_model "" ;;
		/model\ *)            tui_cmd_model "${_tdl_line#/model }" ;;
		/models)              config_list_models ;;
		/variants)            config_list_variants ;;
		/variant)             tui_cmd_variant "" ;;
		/variant\ *)          tui_cmd_variant "${_tdl_line#/variant }" ;;
		/provider)            tui_cmd_provider "" ;;
		/provider\ *)         tui_cmd_provider "${_tdl_line#/provider }" ;;
		/providers)           config_list_providers ;;
		/compact)
			compact_run || :
			PN_INTERRUPTED=0
			;;
		/goal)                goal_command "" ;;
		/goal\ *)             goal_command "${_tdl_line#/goal }" ;;
		/btw\ *)              tui_btw "${_tdl_line#/btw }" ;;
		/attach | /attach\ *) tui_cmd_attach "$_tdl_line" ;;
		/send | /send\ *) tui_cmd_send "$_tdl_line" ;;
		/ps) tui_cmd_ps ;;
		/skills)              skills_list ;;
		/skill)               tui_note "usage: /skill <id> (see /skills)" ;;
		/skill\ *)            skill_get "${_tdl_line#/skill }" ;;
		/editor | /editor\ *) tui_cmd_editor "$_tdl_line" ;;
		/refresh)             session_refresh || : ;;
		/rename | /rename\ *) tui_cmd_rename "$_tdl_line" ;;
		/title | /title\ *)   tui_cmd_title "$_tdl_line" ;;
		/vars | /vars\ *)     tui_cmd_vars "$_tdl_line" ;;
		/revert | /revert\ *) tui_cmd_revert "$_tdl_line" ;;
		/reload)              tui_cmd_reload ;;
		/export)              tui_export ;;
		/export\ *)           tui_export "${_tdl_line#/export }" ;;
		/import)              tui_import "" ;;
		/import\ *)           tui_import "${_tdl_line#/import }" ;;
		/tools)               tui_cmd_tools ;;
		/system)              llm_system_prompt ;;
		/stats)               tui_cmd_stats ;;
		/sessions | /lsa)     session_list all ;;
		/ls)                  session_list cwd ;;
		/new)
			session_new
			: > "$PN_TMP/attachments.jsonl" 2>/dev/null || :
			printf '%snew session: %s%s\n' "$PN_C_DIM" "$PN_SESSION_NAME" "$PN_C_RESET"
			;;
		/clear)
			session_clear
			printf '%scleared%s\n' "$PN_C_DIM" "$PN_C_RESET"
			;;
		/delete | /delete\ * | /rm | /rm\ *) tui_cmd_delete "$_tdl_line" ;;
		/!!* | !!*) tui_bang_command "$_tdl_line" ;;
		/!* | !*) tui_cmd_shell "$_tdl_line" ;;
		*) return 1 ;;
	esac
	return 0
}

# tui_handle_idle_events — process input-file events and SIGUSR1/SIGUSR2
# while pony is waiting for terminal input. Returns 9 when signal.term
# requests exiting the loop.
tui_handle_idle_events() {
	while :; do
		if command -v pn_process_signals >/dev/null 2>&1; then
			pn_process_signals || :
		fi
		if [ "${PN_EVENT_KILL:-0}" = 1 ]; then
			command -v pn_exit_kill >/dev/null 2>&1 && pn_exit_kill
			return 9
		fi
		if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
			PN_EVENT_TERM=0
			PN_INTERRUPTED=0
			return 9
		fi
		if [ "${PN_INPUT_RECEIVED:-0}" = 1 ]; then
			_tie_text=$PN_INPUT_TEXT
			PN_INPUT_RECEIVED=0
			PN_INPUT_TEXT=""
			PN_INPUT_FROM=""
			PN_INTERRUPTED=0
			PN_EVENT_MESSAGE=0
			tui_submit_line "$_tie_text"
			if [ "${PN_EVENT_KILL:-0}" = 1 ]; then
				command -v pn_exit_kill >/dev/null 2>&1 && pn_exit_kill
				return 9
			fi
			if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
				PN_EVENT_TERM=0
				PN_INTERRUPTED=0
				return 9
			fi
			return 0
		fi
		if [ "${PN_EVENT_INT:-0}" = 1 ]; then
			PN_EVENT_INT=0
			PN_INTERRUPTED=0
			return 0
		fi
		if [ "${PN_EVENT_CONT:-0}" = 1 ]; then
			PN_EVENT_CONT=0
			PN_INTERRUPTED=0
			return 0
		fi
		if command -v pn_event_poll >/dev/null 2>&1 && pn_event_poll; then
			continue
		fi
		break
	done
	return 0
}

tui_prompt_loop() {
	tui_banner
	_draft=""
	while :; do
		tui_handle_idle_events
		[ "$?" = 9 ] && break
		if command -v bg_collect >/dev/null 2>&1; then
			bg_collect || :
			if [ "${PN_BG_COLLECTED:-0}" -gt 0 ]; then
				if [ -n "${PN_BG_EVENTS:-}" ]; then
					while IFS= read -r _tbg_ev || [ -n "$_tbg_ev" ]; do
						[ -n "$_tbg_ev" ] || continue
						tui_event "[background] $_tbg_ev"
					done <<EOF
$PN_BG_EVENTS
EOF
				fi
				PN_BG_EVENTS=""
				agent_turn
				[ "${PN_EVENT_KILL:-0}" = 1 ] || [ "${PN_EVENT_TERM:-0}" = 1 ] && break
				continue
			fi
		fi
		_prompt=$(tui_prompt_text)
		_line=$(tui_read_line "$_prompt" "$_draft")
		_rl_rc=$?
		case "$_rl_rc" in
			15)
				tui_handle_idle_events
				[ "$?" = 9 ] && break
				continue
				;;
			11)
				_draft=$_line
				mode_toggle >/dev/null || :
				continue
				;;
			12)
				_draft=""
				if _le_txt=$(tui_edit_message "$_line"); then
					tui_history_add "$_le_txt"
					tui_submit_line "$_le_txt"
					[ "${PN_EVENT_KILL:-0}" = 1 ] || [ "${PN_EVENT_TERM:-0}" = 1 ] && break
				fi
				continue
				;;
			13)
				_draft=$_line
				session_refresh || :
				continue
				;;
			14)
				_draft=$_line
				if pn_switch_run config_cycle_variant; then
					tui_switch_report
				fi
				continue
				;;
			130)
				_draft=""
				continue
				;;
			0) ;;
			*) break ;;
		esac
		_draft=""
		[ -n "$_line" ] || continue
		tui_history_add "$_line"
		tui_dispatch_line "$_line"
		_tdl_rc=$?
		case "$_tdl_rc" in
			9) break ;;
			1)
				tui_submit_line "$_line"
				[ "${PN_EVENT_KILL:-0}" = 1 ] || [ "${PN_EVENT_TERM:-0}" = 1 ] && break
				;;
		esac
	done
}


tui_help() {
	cat <<EOF
  ${PN_C_BOLD}commands${PN_C_RESET}
    !!cmd             run cmd, show its output and insert it into the input line
    !cmd              run cmd in a shell
    /attach <file>    queue a media attachment for the next prompt (type auto)
    /btw              side-question mode (no tools; answer not saved)
    /btw <question>   one-off side question about context, not saved to session
    /build            build mode (all tools enabled)
    /clear            clear history (session stays)
    /compact          compact history into a summary (manual)
    /delete [N|id], /rm  delete a session (without argument: list and prompt)
    /editor [text]    edit text in \$VISUAL/\$EDITOR and send it
    /exit, /quit      exit
    /export [file]    export the session to a JSON file
    /goal <objective> autonomous work until the goal is reached (reviewer check)
    /goal [pause|resume|clear]  manage/show goal status
    /help             show this help
    /import <file>    import a session from JSON/JSONL
    /limit [max-tokens-in|max-tokens-out|max-tool-calls|max-iter] [N|off]  show/set limits
    /ls               sessions in the current directory (numbered)
    /lsa, /sessions   full list of all sessions
    /mode [build|plan|btw] show or switch mode
    /model [name|N|name#var] show or switch model or model#variant
    /models           list models (an index can be passed to /model N)
    /new              new session
    /plan             planning mode (read-only; write/edit/patch disabled)
    /provider [name]  show or switch provider
    /providers        list providers (an index can be passed to /provider N)
    /ps               list pony process and subprocesses
    /refresh          reload the session from disk
    /reload           reload configs and plugins (runtime selections preserved)
    /rename [title]   rename the session (without argument: auto title)
    /revert [N]       remove the last N messages (default 1)
    /send <session> <event_json>  append JSONL event to session input
    /skill <id|N>     show skill instructions by id or index
    /skills           list available skills
    /stats            session and context statistics
    /system           show system prompt
    /title [title]    change session title (without argument: show it)
    /tools            list tools
    /variant [name|N|off] select/reset variant
    /variants         list variants of the current model (numbers for /variant N)
    /vars [NAME]      list PONY_* runtime variables

  ${PN_C_BOLD}keys${PN_C_RESET}
    Backspace/Delete  delete character left/right
    Ctrl-C            interrupt the agent stream/turn / cancel the input line
    Ctrl-D            exit (on an empty line)
    Ctrl-E            edit current input in \$VISUAL/\$EDITOR
    Ctrl-R            reload the session from disk (/refresh)
    Ctrl-T            cycle variant (next in the list)
    Ctrl-U/Ctrl-K/Ctrl-W  kill before cursor / after cursor / word
    Home/End, Ctrl-A  beginning/end of line
    Left/Right        move the cursor in the input line
    Shift+Tab         switch mode build / plan / btw (draft is preserved)
    Up/Down           command history (in multiline input: move between lines)
EOF
}
