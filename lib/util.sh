# util.sh — portable helpers (POSIX sh, no bashisms).

PN_TAB=$(printf '\t')
PN_CR=$(printf '\r')
PN_BS=$(printf '\b')
PN_FF=$(printf '\f')
PN_US=$(printf '\037')
PN_NL='
'

: "${PN_STATE_LOADING:=0}"
: "${PN_STATE_STATUS:=idle}"
: "${PN_STATE_IDLE:=1}"
: "${PN_STATE_REASONING:=0}"
: "${PN_STATE_TOOL:=0}"
: "${PN_STATE_CONTENT:=0}"
: "${PN_INPUT_OFFSET:=0}"
: "${PN_INPUT_META:=}"
: "${PN_INPUT_SIG:=}"
: "${PN_LAST_IN_TOKENS:=0}"
: "${PN_LAST_OUT_TOKENS:=0}"
: "${PN_ITER:=0}"
: "${PN_TOOL_CALLS_TOTAL:=0}"
: "${PN_MSG_COUNT:=0}"
: "${PN_CONTEXT_TOKENS:=0}"
: "${PN_GOAL:=}"
: "${PN_GOAL_STATUS:=}"
: "${PN_GOAL_ROUNDS:=0}"
: "${PN_GOAL_REASON:=}"
: "${PN_GOAL_NEXT:=}"

pn_have() { command -v -- "$1" >/dev/null 2>&1; }

pn_warn() { printf 'pony: %s\n' "$1" >&2; }
pn_die()  { printf 'pony: %s\n' "$1" >&2; exit 1; }

pn_path_dir() {
	case "$1" in
		*/*) PN_DIR=${1%/*}; [ -n "$PN_DIR" ] || PN_DIR=/ ;;
		*)   PN_DIR=. ;;
	esac
}
pn_path_base() {
	PN_BASE=${1##*/}
	[ -n "$PN_BASE" ] || PN_BASE=$1
}

PN_DATE_MS=""
PN_NOW_MS=""
pn_now_ms_set() {
	if [ -r /proc/uptime ]; then
		IFS=' .' read -r _pn_s _pn_f _pn_r < /proc/uptime 2>/dev/null
		case "${_pn_s:-}" in
			'' | *[!0-9]*) ;;
			*)
				case "${_pn_f:-0}" in
					'' | *[!0-9]*) _pn_f=00 ;;
					?) _pn_f="${_pn_f}0" ;;
					???*) _pn_f=${_pn_f%"${_pn_f#??}"} ;;
				esac
				while :; do
					case "$_pn_f" in
						0?*) _pn_f=${_pn_f#0} ;;
						*) break ;;
					esac
				done
				[ -n "$_pn_f" ] || _pn_f=0
				PN_NOW_MS=$((_pn_s * 1000 + _pn_f * 10))
				return 0
				;;
		esac
	fi
	if [ -z "$PN_DATE_MS" ]; then
		_t=$(date +%s%3N 2>/dev/null)
		case "$_t" in
			"" | *[!0-9]*) PN_DATE_MS=0 ;;
			*)             PN_DATE_MS=1 ;;
		esac
	fi
	if [ "$PN_DATE_MS" = 1 ]; then
		PN_NOW_MS=$(date +%s%3N)
	else
		PN_NOW_MS="$(date +%s)000"
	fi
}
pn_now_ms() { pn_now_ms_set; printf '%s' "$PN_NOW_MS"; }

# pn_ends_nl FILE — does FILE end with a newline? (0 = yes)
pn_ends_nl() {
	[ -s "$1" ] || return 1
	[ -z "$(tail -c 1 "$1" 2>/dev/null)" ]
}

# pn_trunc FILE MAX — truncate FILE in place to MAX bytes. Never cuts inside
# a UTF-8 sequence: inspect the last up-to-4 kept bytes, locate the lead byte
# of the final character and, if its sequence is incomplete, drop those bytes.
pn_trunc() {
	_pn_file=$1
	_sz=$(wc -c < "$_pn_file" 2>/dev/null)
	if [ "${_sz:-0}" -gt "$2" ]; then
		_n=$2
		if [ "$_n" -gt 0 ]; then
			set -- $(head -c "$_n" "$_pn_file" | tail -c 4 | LC_ALL=C od -An -tu1 2>/dev/null)
			_cnt=$#
			_pos=$_cnt
			while [ "$_pos" -ge 1 ]; do
				eval "_b=\${$_pos}"
				case "$_b" in
					12[89] | 1[3-8][0-9] | 19[01]) _pos=$((_pos - 1)) ;; # continuation
					*) break ;;
				esac
			done
			if [ "$_pos" -ge 1 ]; then
				eval "_b=\${$_pos}"
				case "$_b" in
					19[2-9] | 2[01][0-9] | 22[0-3]) _need=2 ;;
					22[4-9] | 2[3-8][0-9]) _need=3 ;;
					24[0-7]) _need=4 ;;
					*) _need=1 ;;
				esac
				_avail=$((_cnt - _pos + 1))
				if [ "$_avail" -lt "$_need" ]; then
					_n=$((_n - _avail))
				fi
			fi
		fi
		head -c "$_n" "$_pn_file" > "$_pn_file.hrtrunc" && mv "$_pn_file.hrtrunc" "$_pn_file"
	fi
}

pn_cap() { head -c "$2" "$1"; }

# pn_reg_remove FILE KEY — drop the TSV row whose first field == KEY.
# Used to upsert entries in tool/provider/model registries (last wins).
pn_reg_remove() {
	[ -f "$1" ] || return 0
	_prr_present=0
	while IFS= read -r _prr_line || [ -n "$_prr_line" ]; do
		[ "${_prr_line%%"$PN_TAB"*}" = "$2" ] && { _prr_present=1; break; }
	done < "$1"
	[ "$_prr_present" = 1 ] || return 0
	: > "$1.tmp" 2>/dev/null || return 0
	while IFS= read -r _prr_line || [ -n "$_prr_line" ]; do
		[ "${_prr_line%%"$PN_TAB"*}" = "$2" ] || printf '%s\n' "$_prr_line"
	done < "$1" > "$1.tmp" 2>/dev/null && mv "$1.tmp" "$1"
}

# pn_reg_row FILE KEY — set PN_REG_ROW to the last TSV row whose first field
# equals KEY (last registration wins). Returns 1 when no such row exists.
# Pure shell (no awk fork), so registry lookups on hot paths stay cheap.
pn_reg_row() {
	PN_REG_ROW=""
	[ -f "$1" ] || return 1
	_prr_k=$2
	_prr_found=0
	while IFS= read -r _prr_l || [ -n "$_prr_l" ]; do
		[ "${_prr_l%%"$PN_TAB"*}" = "$_prr_k" ] || continue
		PN_REG_ROW=$_prr_l
		_prr_found=1
	done < "$1"
	[ "$_prr_found" = 1 ]
}

# pn_tsv_col ROW COL — set PN_TSV_VAL to the COL-th TAB-separated field of ROW.
pn_tsv_col() {
	_ptc_rest=$1
	_ptc_i=1
	while [ "$_ptc_i" -lt "$2" ]; do
		case "$_ptc_rest" in
			*"$PN_TAB"*) _ptc_rest=${_ptc_rest#*"$PN_TAB"} ;;
			*) _ptc_rest=""; break ;;
		esac
		_ptc_i=$((_ptc_i + 1))
	done
	PN_TSV_VAL=${_ptc_rest%%"$PN_TAB"*}
}

# pn_reg_get FILE KEY COL — last TSV row's COL where first field == KEY.
# Returns 1 when no such row exists (an empty column still counts as found).
pn_reg_get() {
	pn_reg_row "$1" "$2" || return 1
	pn_tsv_col "$PN_REG_ROW" "$3"
	printf '%s' "$PN_TSV_VAL"
}

limit_set_field() {
	_lf_field=$1
	_lf_val=$2
	case "$_lf_field" in
		max-iter | max_iter | iter | iterations) _lf_kind=max_iter ;;
		max-tool-calls | max_tool_calls | tool-calls | tools | calls) _lf_kind=max_tool_calls ;;
		max-tokens-in | max_tokens_in | tokens-in) _lf_kind=max_tokens_in ;;
		max-tokens-out | max_tokens_out | tokens-out | max-tokens) _lf_kind=max_tokens_out ;;
		*) pn_warn "limit: unknown field: $_lf_field (expected max-tokens-in, max-tokens-out, max-tool-calls or max-iter)"; return 1 ;;
	esac
	case "$_lf_val" in
		'' | off | none | unlimited | 0) _lf_val=off ;;
		*[!0-9]*) pn_warn "limit: invalid value: $_lf_val (expected non-negative integer or off)"; return 1 ;;
	esac
	case "$_lf_kind" in
		max_iter)
			PONY_MAX_ITER=$_lf_val
			PN_RT_LIMIT_SET=1
			;;
		max_tool_calls)
			PONY_MAX_TOOL_CALLS=$_lf_val
			PN_RT_TOOL_CALLS_SET=1
			;;
		max_tokens_in)
			PONY_MAX_TOKENS_IN=$_lf_val
			PN_RT_TOKENS_IN_SET=1
			;;
		max_tokens_out)
			PONY_MAX_TOKENS_OUT=$_lf_val
			PN_RT_TOKENS_OUT_SET=1
			;;
	esac
	pn_export_pony_env
	command -v pn_state_save_session >/dev/null 2>&1 && pn_state_save_session
	return 0
}

# limit_set VALUE — compatibility wrapper: sets max-iter.
limit_set() {
	limit_set_field max-iter "$1"
}

limit_value_show() {
	limit_value_show_set "$1"
	printf '%s' "$PN_LIMIT_SHOW"
}

# pn_limit_num_set VALUE — set PN_LIMIT_NUM to the numeric limit (0 for
# off/none/unlimited/invalid) without a subshell fork.
pn_limit_num_set() {
	case "${1:-off}" in
		'' | off | none | unlimited | *[!0-9]*) PN_LIMIT_NUM=0 ;;
		*) PN_LIMIT_NUM=$1 ;;
	esac
}

# pn_limit_num VALUE — numeric per-turn limit (0 for off/none/unlimited/invalid).
pn_limit_num() {
	pn_limit_num_set "$1"
	printf '%s' "$PN_LIMIT_NUM"
}

max_tokens_in_show() { limit_value_show "${PONY_MAX_TOKENS_IN:-off}"; }
max_tokens_out_show() { limit_value_show "${PONY_MAX_TOKENS_OUT:-off}"; }
tool_calls_show() { limit_value_show "${PONY_MAX_TOOL_CALLS:-off}"; }
limit_show() { limit_value_show "${PONY_MAX_ITER:-off}"; }

pn_vars_show() {
	_pvs_arg=${1:-}
	if [ -z "$_pvs_arg" ]; then
		pn_print_exported_pony_env
		return 0
	fi
	_pvs_up=$(printf '%s' "$_pvs_arg" | tr 'a-z' 'A-Z')
	case "$_pvs_up" in
		PONY_*) _pvs_name=$_pvs_up ;;
		*)      _pvs_name=PONY_$_pvs_up ;;
	esac
	case "$_pvs_name" in
		*[!A-Za-z0-9_]*) printf 'pony: invalid variable: %s\n' "$_pvs_arg"; return 1 ;;
	esac
	eval "_pvs_set=\${$_pvs_name+x}"
	if [ "$_pvs_set" != x ]; then
		printf 'pony: unknown variable: %s\n' "$_pvs_arg"
		return 1
	fi
	eval "_pvs_val=\${$_pvs_name-}"
	pn_export_line "$_pvs_name" "$_pvs_val"
}

limits_show() {
	limit_value_show_set "${PONY_MAX_TOKENS_IN:-off}"; _ls_in=$PN_LIMIT_SHOW
	limit_value_show_set "${PONY_MAX_TOKENS_OUT:-off}"; _ls_out=$PN_LIMIT_SHOW
	limit_value_show_set "${PONY_MAX_TOOL_CALLS:-off}"; _ls_tc=$PN_LIMIT_SHOW
	limit_value_show_set "${PONY_MAX_ITER:-off}"; _ls_it=$PN_LIMIT_SHOW
	printf 'max-tokens-in: %s\nmax-tokens-out: %s\nmax-tool-calls: %s\nmax-iter: %s\n' \
		"$_ls_in" "$_ls_out" "$_ls_tc" "$_ls_it"
}

limits_show_env() {
	limit_value_show_set "${PONY_MAX_TOKENS_IN:-off}"; pn_export_line PONY_MAX_TOKENS_IN "$PN_LIMIT_SHOW"
	limit_value_show_set "${PONY_MAX_TOKENS_OUT:-off}"; pn_export_line PONY_MAX_TOKENS_OUT "$PN_LIMIT_SHOW"
	limit_value_show_set "${PONY_MAX_TOOL_CALLS:-off}"; pn_export_line PONY_MAX_TOOL_CALLS "$PN_LIMIT_SHOW"
	limit_value_show_set "${PONY_MAX_ITER:-off}"; pn_export_line PONY_MAX_ITER "$PN_LIMIT_SHOW"
}

pn_is_quiet() {
	case "${PONY_QUIET:-0}" in
		1 | true | yes | on) return 0 ;;
		*) return 1 ;;
	esac
}

pn_is_raw() {
	case "${PONY_RAW:-0}" in
		1 | true | yes | on) return 0 ;;
		*) return 1 ;;
	esac
}

pn_mtime() {
	_hm=$(stat -c %Y "$1" 2>/dev/null) || _hm=$(stat -f %m "$1" 2>/dev/null) || \
		_hm=$(date -r "$1" +%s 2>/dev/null)
	case "$_hm" in '' | *[!0-9]*) _hm=0 ;; esac
	printf '%s' "$_hm"
}

pn_fmt_utc() {
	date -u -d "@$1" '+%Y-%m-%d %H:%M' 2>/dev/null || printf '%s' '-'
}

# pn_rand_id — random 6-character id from [a-z0-9], POSIX-safe.
pn_rand_id() {
	if [ -r /dev/urandom ] && command -v od >/dev/null 2>&1; then
		_rid=$(od -An -N6 -tu1 /dev/urandom 2>/dev/null | LC_ALL=C awk '
			BEGIN { ch = "0123456789abcdefghijklmnopqrstuvwxyz" }
			{
				for (i = 1; i <= NF; i++)
					printf "%s", substr(ch, ($i % 36) + 1, 1)
			}')
		case "$_rid" in
			[0-9a-z][0-9a-z][0-9a-z][0-9a-z][0-9a-z][0-9a-z])
				printf '%s' "$_rid"
				return 0
				;;
		esac
	fi
	LC_ALL=C awk -v seed="$(date +%s)$$" 'BEGIN {
		srand(seed + 0)
		ch = "0123456789abcdefghijklmnopqrstuvwxyz"
		out = ""
		for (i = 0; i < 6; i++) out = out substr(ch, int(rand() * 36) + 1, 1)
		printf "%s", out
	}'
}

pn_slug_set() {
	if [ "${PN_SLUG_SRC:-}" = "$1" ]; then
		return 0
	fi
	_sl_in=$1
	_sl_out=""
	_sl_n=0
	while [ -n "$_sl_in" ] && [ "$_sl_n" -lt 40 ]; do
		_sl_c=${_sl_in%"${_sl_in#?}"}
		_sl_in=${_sl_in#?}
		case "$_sl_c" in
			[A-Za-z0-9._-]) ;;
			*) _sl_c=- ;;
		esac
		_sl_out="$_sl_out$_sl_c"
		_sl_n=$((_sl_n + 1))
	done
	PN_SLUG_SRC=$1
	PN_SLUG=$_sl_out
}

pn_slug() {
	pn_slug_set "$1"
	printf '%s' "$PN_SLUG"
}

# pn_preview FILE BYTES — first BYTES characters of FILE on one line.
# Reads only a small prefix (enough bytes for BYTES UTF-8 characters) so large
# tool arguments (e.g. write content) are not scanned just for a TUI preview;
# truncation is UTF-8-safe because previews go straight to the terminal.
pn_preview() {
	_bytes=$((${2:-70} * 4 + 8))
	head -c "$_bytes" "$1" 2>/dev/null | \
		LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/utf8-trunc.awk" \
			-v MAX="${2:-70}" 2>/dev/null
}

# pn_count_lines FILE — number of lines in FILE (0 when missing).
pn_count_lines() {
	if [ -s "$1" ]; then
		LC_ALL=C awk 'END { print NR + 0 }' "$1" 2>/dev/null
	else
		printf '0'
	fi
}

# pn_debug MSG — append to debug log when PONY_DEBUG is set.
pn_debug() {
	[ -n "${PONY_DEBUG:-}" ] || return 0
	printf '[%s] %s\n' "$(date +%H:%M:%S)" "$1" >> "${PN_TMP:-/tmp}/debug.log"
}

# pn_kill_tree PID [SIGNAL] — iteratively signal a process and all its
# descendants (children first), using Linux /proc children when available.
pn_kill_tree() {
	_pkt_pid=$1
	_pkt_sig=${2:-TERM}
	case "$_pkt_pid" in '' | *[!0-9]*) return 0 ;; esac
	_pkt_queue=$_pkt_pid
	_pkt_order=""
	while [ -n "$_pkt_queue" ]; do
		set -- $_pkt_queue
		_pkt_cur=$1
		shift
		_pkt_queue=$*
		_pkt_order="$_pkt_cur $_pkt_order"
		_pkt_kids=""
		if [ -r "/proc/$_pkt_cur/task/$_pkt_cur/children" ]; then
			IFS= read -r _pkt_kids < "/proc/$_pkt_cur/task/$_pkt_cur/children" 2>/dev/null || :
		fi
		for _pkt_c in $_pkt_kids; do
			_pkt_queue="$_pkt_queue $_pkt_c"
		done
	done
	for _pkt_cur in $_pkt_order; do
		kill -"$_pkt_sig" "$_pkt_cur" 2>/dev/null || :
	done
	return 0
}

# pn_bg_stop_dir DIR — stop active job trees recorded in a background job dir.
pn_bg_stop_dir() {
	_pbsd_dir=$1
	[ -d "$_pbsd_dir" ] || return 0
	[ -f "$_pbsd_dir/rc" ] && return 0
	for _pbsd_f in "$_pbsd_dir"/child "$_pbsd_dir"/pid; do
		[ -f "$_pbsd_f" ] || continue
		_pbsd_p=$(cat "$_pbsd_f" 2>/dev/null)
		case "$_pbsd_p" in '' | *[!0-9]*) continue ;; esac
		if command -v pn_kill_tree >/dev/null 2>&1; then
			pn_kill_tree "$_pbsd_p" TERM
		else
			kill "$_pbsd_p" 2>/dev/null || :
		fi
	done
	return 0
}

# pn_children_signal SIGNAL — recursively signal all child processes of the
# current pony process without signaling the shell itself.
pn_children_signal() {
	_pcs_sig=${1:-TERM}
	_pcs_kids=""
	if [ -r "/proc/$$/task/$$/children" ]; then
		IFS= read -r _pcs_kids < "/proc/$$/task/$$/children" 2>/dev/null || :
	fi
	for _pcs_c in $_pcs_kids; do
		pn_kill_tree "$_pcs_c" "$_pcs_sig"
	done
	# Also signal any active background job processes for this session.
	if command -v bg_dir_set >/dev/null 2>&1; then
		bg_dir_set
		for _pcs_d in "$PN_BG_DIR_PATH"/bg_*; do
			[ -d "$_pcs_d" ] || continue
			[ -f "$_pcs_d/rc" ] && continue
			_pcs_bsfile=$(cat "$_pcs_d/session_file" 2>/dev/null)
			[ "$_pcs_bsfile" = "${PN_SESSION_FILE:-~$$}" ] || continue
			_pcs_bp=$(cat "$_pcs_d/pid" 2>/dev/null)
			case "$_pcs_bp" in '' | *[!0-9]*) continue ;; esac
			pn_kill_tree "$_pcs_bp" "$_pcs_sig"
		done
	fi
	return 0
}

# pn_exit_kill — kill all subprocesses and self-terminate with SIGKILL (137).
pn_exit_kill() {
	pn_children_signal KILL
	if [ -n "${PN_PID_FILE:-}" ] && [ -f "$PN_PID_FILE" ]; then
		rm -f "$PN_PID_FILE" 2>/dev/null || :
	fi
	kill -s 9 "$$"
	exit 137
}

# pn_state_path_for FILE — set PN_STATE_PATH to the session state file
# (<id>.state) derived from an output/input session file.
pn_state_path_for() {
	case "${1:-}" in
		*.output.jsonl) PN_STATE_PATH="${1%.output.jsonl}.state" ;;
		*.input.jsonl)  PN_STATE_PATH="${1%.input.jsonl}.state" ;;
		'')             PN_STATE_PATH="" ;;
		*)              PN_STATE_PATH="${1}.state" ;;
	esac
}

# pn_state_status NAME — set the live phase marker (idle|reasoning|tool|content).
pn_state_status() {
	case "$1" in
		idle | reasoning | tool | content) ;;
		*) return 1 ;;
	esac
	PN_STATE_STATUS=$1
	PN_STATE_IDLE=0; PN_STATE_REASONING=0; PN_STATE_TOOL=0; PN_STATE_CONTENT=0
	case "$1" in
		idle)      PN_STATE_IDLE=1 ;;
		reasoning) PN_STATE_REASONING=1 ;;
		tool)      PN_STATE_TOOL=1 ;;
		content)   PN_STATE_CONTENT=1 ;;
	esac
	return 0
}

# pn_input_state_mirror — keep the small per-process cursor cache in PN_TMP
# in sync with the canonical PN_INPUT_* variables (used by the TUI watcher).
pn_input_state_mirror() {
	[ -n "${PN_TMP:-}" ] && [ -d "$PN_TMP" ] || return 0
	printf '%s\n' "${PN_INPUT_OFFSET:-0}" > "$PN_TMP/input.offset" 2>/dev/null || :
	printf '%s' "${PN_INPUT_META:-}" > "$PN_TMP/input.meta" 2>/dev/null || :
	printf '%s' "${PN_INPUT_SIG:-}" > "$PN_TMP/input.sig" 2>/dev/null || :
	return 0
}

# pn_input_state_load FILE — reset the process cursor when the active input
# path changes and mirror the current cursor for the TUI watcher.
pn_input_state_load() {
	_pisl_f=${1:-}
	[ -n "${PN_TMP:-}" ] && [ -d "$PN_TMP" ] || return 0
	if [ "${PN_INPUT_LAST_PATH:-}" != "$_pisl_f" ]; then
		PN_INPUT_LAST_PATH=$_pisl_f
		PN_INPUT_OFFSET=0
		PN_INPUT_META=""
		PN_INPUT_SIG=""
	fi
	pn_input_state_mirror
	return 0
}

# pn_input_state_save FILE OFFSET META SIG — update the input cursor and
# persist it into the active session state file (<id>.state).
pn_input_state_save() {
	_piss_f=$1
	PN_INPUT_OFFSET=${2:-0}
	case "$PN_INPUT_OFFSET" in '' | *[!0-9]*) PN_INPUT_OFFSET=0 ;; esac
	PN_INPUT_META=${3:-}
	PN_INPUT_SIG=${4:-}
	pn_input_state_mirror
	if [ -e "${_piss_f}.state" ]; then
		rm -f "${_piss_f}.state" 2>/dev/null || :
	fi
	if [ -n "${PN_SESSION_FILE:-}" ]; then
		pn_state_save_session
	fi
	return 0
}

# pn_state_save_session — write runtime/model/counter/input state
# to <id>.state as shell assignments (PONY_* exported, PN_* plain). Called
# only at key points (request/tool/turn boundaries, runtime switches, input
# cursor updates) so streaming itself stays zero-write.
pn_state_save_session() {
	[ "${PN_STATE_LOADING:-0}" = 1 ] && return 0
	[ -z "${PN_NO_SESSION_OUTPUT:-}" ] || return 0
	[ -n "${PN_SESSION_FILE:-}" ] || return 0
	pn_state_path_for "$PN_SESSION_FILE"
	_pss_file=$PN_STATE_PATH
	[ -n "$_pss_file" ] || return 0
	if [ -n "${PN_TMP:-}" ] && [ -f "$PN_TMP/context_tokens" ]; then
		IFS= read -r _pss_ctx < "$PN_TMP/context_tokens" 2>/dev/null || :
		case "$_pss_ctx" in '' | *[!0-9]*) _pss_ctx=${PN_CONTEXT_TOKENS:-0} ;; esac
		case "$_pss_ctx" in '' | *[!0-9]*) _pss_ctx=0 ;; esac
		PN_CONTEXT_TOKENS=$_pss_ctx
	fi
	case "${PN_INPUT_OFFSET:-0}" in '' | *[!0-9]*) PN_INPUT_OFFSET=0 ;; esac
	case "${PN_LAST_IN_TOKENS:-0}" in '' | *[!0-9]*) PN_LAST_IN_TOKENS=0 ;; esac
	case "${PN_LAST_OUT_TOKENS:-0}" in '' | *[!0-9]*) PN_LAST_OUT_TOKENS=0 ;; esac
	case "${PN_ITER:-0}" in '' | *[!0-9]*) PN_ITER=0 ;; esac
	case "${PN_TOOL_CALLS_TOTAL:-0}" in '' | *[!0-9]*) PN_TOOL_CALLS_TOTAL=0 ;; esac
	case "${PN_MSG_COUNT:-0}" in '' | *[!0-9]*) PN_MSG_COUNT=0 ;; esac
	_pss_old="${PN_SESSION_FILE%.output.jsonl}.input.jsonl.state"
	[ -e "$_pss_old" ] && rm -f "$_pss_old" 2>/dev/null || :
	_pss_umask=""
	if [ -n "${PN_TMP:-}" ] && [ -d "$PN_TMP" ]; then
		umask > "$PN_TMP/.state.umask" 2>/dev/null || :
		IFS= read -r _pss_umask < "$PN_TMP/.state.umask" 2>/dev/null || :
	fi
	umask 077
	{
			printf '# pony session state v1\n'
			pn_export_line PONY_SESSION "${PN_SESSION_NAME:-}"
			pn_var_line PN_SESSION_NAME "${PN_SESSION_NAME:-}"
			pn_export_line PONY_MODE "${PONY_MODE:-build}"
			pn_export_line PONY_MODEL "${PONY_MODEL:-}"
			pn_export_line PONY_MODEL_WIRE "${PN_MODEL_WIRE:-${PONY_MODEL:-}}"
			pn_export_line PONY_MODEL_CONTEXT "${PN_MODEL_CTX:-${PONY_MODEL_CONTEXT:-0}}"
			pn_export_line PONY_MODEL_OUTPUT "${PN_MODEL_OUT:-${PONY_MODEL_OUTPUT:-0}}"
			pn_export_line PONY_PROVIDER "${PONY_PROVIDER:-}"
			pn_export_line PONY_API_BASE "${PONY_API_BASE:-}"
			pn_export_line PONY_VARIANT "${PONY_VARIANT:-}"
			pn_export_line PONY_TITLE "${PONY_TITLE:-}"
			pn_export_line PONY_COMPACT "${PONY_COMPACT:-auto}"
			pn_export_line PONY_COMPACT_RESERVE "${PONY_COMPACT_RESERVE:-16384}"
			pn_export_line PONY_COMPACT_KEEP_TOKENS "${PONY_COMPACT_KEEP_TOKENS:-20000}"
			pn_export_line PONY_MAX_TOKENS_IN "${PONY_MAX_TOKENS_IN:-off}"
			pn_export_line PONY_MAX_TOKENS_OUT "${PONY_MAX_TOKENS_OUT:-off}"
			pn_export_line PONY_MAX_TOOL_CALLS "${PONY_MAX_TOOL_CALLS:-off}"
			pn_export_line PONY_MAX_ITER "${PONY_MAX_ITER:-off}"
			pn_export_line PONY_TOOLS_ENABLE "${PONY_TOOLS_ENABLE:-}"
			pn_export_line PONY_TOOLS_DISABLE "${PONY_TOOLS_DISABLE:-}"
			pn_var_line PN_STATE_STATUS "${PN_STATE_STATUS:-idle}"
			pn_var_line PN_STATE_IDLE "${PN_STATE_IDLE:-1}"
			pn_var_line PN_STATE_REASONING "${PN_STATE_REASONING:-0}"
			pn_var_line PN_STATE_TOOL "${PN_STATE_TOOL:-0}"
			pn_var_line PN_STATE_CONTENT "${PN_STATE_CONTENT:-0}"
			pn_var_line PN_INPUT_OFFSET "${PN_INPUT_OFFSET:-0}"
			pn_var_line PN_INPUT_META "${PN_INPUT_META:-}"
			pn_var_line PN_INPUT_SIG "${PN_INPUT_SIG:-}"
			pn_var_line PN_LAST_IN_TOKENS "${PN_LAST_IN_TOKENS:-0}"
			pn_var_line PN_LAST_OUT_TOKENS "${PN_LAST_OUT_TOKENS:-0}"
			pn_var_line PN_ITER "${PN_ITER:-0}"
			pn_var_line PN_TOOL_CALLS_TOTAL "${PN_TOOL_CALLS_TOTAL:-0}"
			pn_var_line PN_MSG_COUNT "${PN_MSG_COUNT:-0}"
			pn_var_line PN_CONTEXT_TOKENS "${PN_CONTEXT_TOKENS:-0}"
			pn_var_line PN_GOAL "${PN_GOAL:-}"
			pn_var_line PN_GOAL_STATUS "${PN_GOAL_STATUS:-}"
			pn_var_line PN_GOAL_ROUNDS "${PN_GOAL_ROUNDS:-0}"
			pn_var_line PN_GOAL_REASON "${PN_GOAL_REASON:-}"
			pn_var_line PN_GOAL_NEXT "${PN_GOAL_NEXT:-}"
			pn_var_line PN_TOOLS_ENABLED "${PN_TOOLS_ENABLED:-}"
			pn_var_line PN_MODEL_WIRE "${PN_MODEL_WIRE:-}"
			pn_var_line PN_MODEL_CTX "${PN_MODEL_CTX:-0}"
			pn_var_line PN_MODEL_OUT "${PN_MODEL_OUT:-0}"
			pn_var_line PN_MODEL_PROVIDER "${PN_MODEL_PROVIDER:-}"
			pn_var_line PN_PROVIDER_KIND "${PN_PROVIDER_KIND:-}"
			pn_var_line PN_RT_MODE_SET "${PN_RT_MODE_SET:-}"
			pn_var_line PN_RT_MODEL_SET "${PN_RT_MODEL_SET:-}"
			pn_var_line PN_RT_PROVIDER_SET "${PN_RT_PROVIDER_SET:-}"
			pn_var_line PN_RT_VARIANT_SET "${PN_RT_VARIANT_SET:-}"
			pn_var_line PN_RT_LIMIT_SET "${PN_RT_LIMIT_SET:-}"
			pn_var_line PN_RT_TOOL_CALLS_SET "${PN_RT_TOOL_CALLS_SET:-}"
			pn_var_line PN_RT_TOKENS_IN_SET "${PN_RT_TOKENS_IN_SET:-}"
			pn_var_line PN_RT_TOKENS_OUT_SET "${PN_RT_TOKENS_OUT_SET:-}"
			if [ -n "${PN_TMP:-}" ] && [ -f "$PN_TMP/global_names" ]; then
				while IFS= read -r _pss_gn; do
					case "$_pss_gn" in '' | PONY_API_KEY) continue ;; PONY_*) ;; *) continue ;; esac
					eval "_pss_gset=\${$_pss_gn+x}"
					[ "$_pss_gset" = x ] || continue
					eval "_pss_gval=\${$_pss_gn-}"
					pn_export_line "$_pss_gn" "$_pss_gval"
				done < "$PN_TMP/global_names"
			fi
	} > "$_pss_file" 2>/dev/null || :
	umask "${_pss_umask:-022}"
	return 0
}

# pn_export_pony_env — export configured PONY_* variables to subprocesses.
# Credentials (PONY_API_KEY) are intentionally kept out of the exported env.
pn_export_pony_env() {
	[ -n "${_PN_ENV_VARS:-}" ] || return 0
	for _epe_n in $_PN_ENV_VARS; do
		[ "$_epe_n" = PONY_API_KEY ] && continue
		export "$_epe_n" 2>/dev/null || :
	done
	PONY_SESSION=${PN_SESSION_NAME:-}
	PONY_SESSION_DIR=$PWD
	PONY_OUTPUT_FILE=${PN_SESSION_FILE:-}
	if [ "${PN_NO_SESSION_INPUT:-0}" = 1 ]; then
		PONY_INPUT_FILE=""
	elif [ -n "${PN_SESSION_FILE:-}" ]; then
		_pe_base=${PN_SESSION_FILE%.output.jsonl}
		PONY_INPUT_FILE="${_pe_base}.input.jsonl"
	else
		PONY_INPUT_FILE=${PONY_INPUT_FILE:-${PN_TMP:-/tmp}/input.jsonl}
	fi
	if [ "${PN_NO_SESSION_INPUT:-0}" != 1 ] && [ "${PONY_INPUT_FILE:-}" != "${PN_INPUT_LAST_PATH:-}" ]; then
		PN_INPUT_NEXT_POLL_MS=0
		pn_input_state_load "$PONY_INPUT_FILE"
	fi
	PONY_TITLE=${PONY_TITLE:-}
	[ -n "${PN_VERSION:-}" ] && PONY_VERSION=$PN_VERSION
	[ -n "${PONY_PID:-}" ] || PONY_PID=$$
	PONY_MODEL_WIRE=${PN_MODEL_WIRE:-$PONY_MODEL}
	export PONY_SESSION PONY_SESSION_DIR PONY_OUTPUT_FILE PONY_TITLE PONY_PID PONY_MODEL_WIRE 2>/dev/null || :
	export PONY_INPUT_FILE 2>/dev/null || :
	[ -n "${PONY_VERSION:-}" ] && export PONY_VERSION 2>/dev/null || :
	return 0
}

# pn_input_init — ensure the session input event file exists (mode 600 dir)
# and initialize the incremental-read cursor state when absent.
pn_input_init() {
	[ "${PN_NO_SESSION_INPUT:-0}" = 1 ] && return 0
	_pii_f=${PONY_INPUT_FILE:-}
	[ -n "$_pii_f" ] || return 0
	pn_path_dir "$_pii_f"
	( umask 077 && mkdir -p "$PN_DIR" ) 2>/dev/null || :
	if [ ! -f "$_pii_f" ]; then
		( umask 077 && : > "$_pii_f" ) 2>/dev/null || :
	fi
	pn_input_state_load "$_pii_f"
	return 0
}

# pn_poll_sleep — wait one low-frequency input poll step (default 10 s).
# Background sleep + wait lets SIGUSR1/SIGUSR2 interrupt the wait promptly.
pn_poll_sleep() {
	_poll_t=${PONY_INPUT_POLL_INTERVAL:-10}
	case "$_poll_t" in
		'' | *[!0-9.]*) _poll_t=10 ;;
	esac
	# A signal trap may have already fired before this call; return promptly.
	if [ "${PN_POLL_WAKE:-0}" = 1 ]; then
		PN_POLL_WAKE=0
		return 0
	fi
	sleep "$_poll_t" 2>/dev/null &
	_poll_pid=$!
	PN_POLL_PID=$_poll_pid
	if [ "${PN_POLL_WAKE:-0}" != 1 ]; then
		wait "$_poll_pid" 2>/dev/null || :
	fi
	PN_POLL_PID=""
	PN_POLL_WAKE=0
	kill "$_poll_pid" 2>/dev/null || :
	wait "$_poll_pid" 2>/dev/null || :
	return 0
}

pn_poll_due() {
	[ "${PN_NO_SESSION_INPUT:-0}" = 1 ] && return 1
	update_next=${1:-1}
	pn_now_ms_set
	_pd_now=$PN_NOW_MS
	_pd_next=${PN_INPUT_NEXT_POLL_MS:-0}
	_pd_iv=${PONY_INPUT_POLL_INTERVAL:-10}
	case "$_pd_iv" in '' | *[!0-9.]*) _pd_iv=10 ;; esac
	_pd_ms=0
	case "$_pd_iv" in
		*.*)
			_pd_i=${_pd_iv%%.*}
			_pd_f=${_pd_iv#*.}
			case "$_pd_i" in '' | *[!0-9]*) _pd_i=0 ;; esac
			_pd_f=${_pd_f}000
			_pd_f=${_pd_f%"${_pd_f#???}"}
			case "$_pd_f" in '' | *[!0-9]*) _pd_f=0 ;; esac
			_pd_ms=$((_pd_i * 1000 + 1$_pd_f - 1000))
			;;
		*) _pd_ms=$((_pd_iv * 1000)) ;;
	esac
	[ "$_pd_ms" -gt 0 ] || _pd_ms=10000
	if [ "$_pd_now" -ge "$_pd_next" ]; then
		[ "$update_next" = 1 ] && PN_INPUT_NEXT_POLL_MS=$((_pd_now + _pd_ms))
		return 0
	fi
	return 1
}

pn_event_display() {
	if command -v pn_is_quiet >/dev/null 2>&1 && { pn_is_quiet || pn_is_raw; }; then
		return 0
	fi
	if [ -n "${2:-}" ]; then
		_msg="[event] $1 $2"
	else
		_msg="[event] $1"
	fi
	if command -v tui_event >/dev/null 2>&1; then
		tui_event "$_msg"
	elif command -v tui_note >/dev/null 2>&1; then
		tui_note "$_msg"
	else
		printf '%s\n' "$_msg"
	fi
}

# pn_wait_until_cont — while paused by signal.stop, wait for signal.cont
# while still polling input and system signals. Keeps children stopped until
# resumed or another event interrupts the wait.
pn_wait_until_cont() {
	while [ "${PN_PAUSED:-0}" = 1 ]; do
		if [ "${PN_SIGNAL_USR2:-0}" = 1 ] || [ -f "${PN_TMP:-}/sig.usr2" ]; then
			rm -f "${PN_TMP:-}/sig.usr2" 2>/dev/null || :
			PN_SIGNAL_USR2=0
			pn_event_poll force || :
			continue
		fi
		if [ "${PN_EVENT_KILL:-0}" = 1 ] || [ "${PN_EVENT_TERM:-0}" = 1 ] || \
			[ "${PN_EVENT_INT:-0}" = 1 ] || [ "${PN_INPUT_RECEIVED:-0}" = 1 ]; then
			break
		fi
		if [ "${PN_SIGNAL_USR1:-0}" = 1 ] || [ -f "${PN_TMP:-}/sig.usr1" ]; then
			break
		fi
		pn_event_poll force || :
		pn_poll_sleep
	done
	return 0
}

# pn_event_poll [force] — consume the next JSONL event from PONY_INPUT_FILE.
# Incremental: tracks file metadata (size/inode/mtime) and a byte offset, reads
# only newly appended bytes, and never truncates the input log. One event is
# handled per call; remaining lines stay pending at the updated offset.
# Supported events:
#   {"event":"signal.term"}
#   {"event":"signal.stop"}
#   {"event":"signal.cont"}
#   {"event":"signal.kill"}
#   {"event":"signal.int"}
#   {"event":"message.created","from":"...","data":"..."}
# Unknown events and malformed lines are ignored.
pn_event_poll() {
	[ "${PN_NO_SESSION_INPUT:-0}" = 1 ] && return 1
	_evp_force=${1:-0}
	_evp_f=${PONY_INPUT_FILE:-}
	[ -n "$_evp_f" ] && [ -f "$_evp_f" ] || return 1
	[ -n "${PN_TMP:-}" ] || return 1
	if [ "${PN_INPUT_LAST_PATH:-}" != "$_evp_f" ]; then
		PN_INPUT_NEXT_POLL_MS=0
		pn_input_state_load "$_evp_f"
	fi
	_evp_off=${PN_INPUT_OFFSET:-0}
	case "$_evp_off" in '' | *[!0-9]*) _evp_off=0 ;; esac
	_evp_prev_off=$_evp_off
	_evp_prev_meta=${PN_INPUT_META:-}
	_evp_old_sig=${PN_INPUT_SIG:-}
	if [ "$_evp_force" = 1 ] || [ "${PN_INPUT_LAST_PATH:-}" != "$_evp_f" ] || [ -z "${PN_INPUT_META:-}" ]; then
		_evp_meta_check=1
	else
		_evp_prev_size=${PN_INPUT_META%%:*}
		case "$_evp_prev_size" in '' | *[!0-9]*) _evp_prev_size=0 ;; esac
		if [ "$_evp_off" -lt "$_evp_prev_size" ]; then
			_evp_meta_check=0
			_evp_meta=$PN_INPUT_META
		else
			_evp_meta_check=1
		fi
	fi
	if [ "$_evp_meta_check" = 1 ]; then
		_evp_meta=$(stat -c '%s:%i:%y' "$_evp_f" 2>/dev/null) || {
			_evp_sz=$(wc -c < "$_evp_f" 2>/dev/null)
			case "$_evp_sz" in '' | *[!0-9]*) _evp_sz=0 ;; esac
			_evp_meta="${_evp_sz}:0:$(pn_mtime "$_evp_f")"
		}
		_evp_size=${_evp_meta%%:*}
		case "$_evp_size" in '' | *[!0-9]*) _evp_size=0 ;; esac
		if [ "${PN_INPUT_META:-}" != "$_evp_meta" ] && [ "$_evp_off" -gt 0 ]; then
			if [ "$_evp_size" -le "$_evp_off" ]; then
				_evp_off=0
				_evp_old_sig=""
			elif [ -n "$_evp_old_sig" ]; then
				IFS=: read -r _evp_sl _evp_sf _evp_ss <<EOF
$_evp_old_sig
EOF
				case "$_evp_sl" in '' | *[!0-9]*) _evp_sl=0 ;; esac
				if [ "$_evp_sl" -gt 0 ]; then
					_evp_curf=$(head -c "$_evp_sl" "$_evp_f" 2>/dev/null | cksum | { read -r _a _b; printf '%s' "$_a"; })
					_evp_curs=$(tail -c +"$((_evp_off - _evp_sl + 1))" "$_evp_f" 2>/dev/null | head -c "$_evp_sl" | cksum | { read -r _a _b; printf '%s' "$_a"; })
					if [ "$_evp_curf" != "$_evp_sf" ] || [ "$_evp_curs" != "$_evp_ss" ]; then
						_evp_off=0
						_evp_old_sig=""
					fi
				fi
			fi
		fi
		PN_INPUT_META=$_evp_meta
		PN_INPUT_LAST_PATH=$_evp_f
	else
		_evp_size=${PN_INPUT_META%%:*}
		case "$_evp_size" in '' | *[!0-9]*) _evp_size=0 ;; esac
	fi
	if [ "$_evp_size" -le "$_evp_off" ]; then
		PN_INPUT_OFFSET=$_evp_off
		if [ "$_evp_off" != "$_evp_prev_off" ] || [ "${PN_INPUT_META:-}" != "$_evp_prev_meta" ]; then
			if [ "$_evp_off" -eq 0 ]; then
				_evp_new_sig=""
			else
				_evp_new_sig=$_evp_old_sig
			fi
			pn_input_state_save "$_evp_f" "$_evp_off" "$PN_INPUT_META" "$_evp_new_sig"
		fi
		return 1
	fi
	_evp_table="$PN_TMP/input.table.$$"
	_evp_chunk_size=$((_evp_size - _evp_off))
	tail -c +"$((_evp_off + 1))" "$_evp_f" 2>/dev/null | \
		LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/events-parse.awk" > "$_evp_table" 2>/dev/null
	_evp_handled=0
	_evp_consumed=0
	while IFS="$PN_US" read -r _evp_ev _evp_from_e _evp_data_e _evp_len || [ -n "$_evp_ev" ]; do
		case "$_evp_len" in '' | *[!0-9]*) _evp_len=0 ;; esac
		_evp_consumed=$_evp_len
		[ -n "$_evp_ev" ] || continue
		if command -v json_unesc >/dev/null 2>&1; then
			case "$_evp_from_e" in
				*\\*) _evp_from=$(printf '%s' "$_evp_from_e" | json_unesc) ;;
				*) _evp_from=$_evp_from_e ;;
			esac
			case "$_evp_data_e" in
				*\\*) _evp_data=$(printf '%s' "$_evp_data_e" | json_unesc) ;;
				*) _evp_data=$_evp_data_e ;;
			esac
		else
			_evp_from=$_evp_from_e
			_evp_data=$_evp_data_e
		fi
		case "$_evp_ev" in
			signal.kill)
				pn_event_display signal.kill
				PN_EVENT_KILL=1
				PN_INTERRUPTED=1
				_evp_handled=1
				break
				;;
			signal.term)
				pn_event_display signal.term
				PN_EVENT_TERM=1
				PN_INTERRUPTED=1
				_evp_handled=1
				break
				;;
			signal.int)
				pn_event_display signal.int
				PN_EVENT_INT=1
				PN_INTERRUPTED=1
				_evp_handled=1
				break
				;;
			signal.stop)
				pn_event_display signal.stop
				PN_PAUSED=1
				if [ "${PN_IN_AGENT_TURN:-0}" = 1 ]; then
					pn_children_signal STOP
				fi
				_evp_handled=1
				break
				;;
			signal.cont)
				pn_event_display signal.cont
				PN_PAUSED=0
				if [ "${PN_IN_AGENT_TURN:-0}" = 1 ]; then
					pn_children_signal CONT
				fi
				PN_EVENT_CONT=1
				_evp_handled=1
				break
				;;
			message.created)
				[ -n "$_evp_data" ] || continue
				pn_event_display message.created "$_evp_data"
				PN_INPUT_TEXT=$_evp_data
				PN_INPUT_FROM=$_evp_from
				PN_INPUT_RECEIVED=1
				PN_INTERRUPTED=1
				PN_EVENT_MESSAGE=1
				_evp_handled=1
				break
				;;
			*) continue ;;
		esac
	done < "$_evp_table"
	[ "$_evp_consumed" -gt "$_evp_chunk_size" ] && _evp_consumed=$_evp_chunk_size
	_evp_off=$((_evp_off + _evp_consumed))
	_evp_new_sig=""
	if [ "$_evp_off" -gt 0 ]; then
		_evp_sl=128
		[ "$_evp_off" -lt "$_evp_sl" ] && _evp_sl=$_evp_off
		_evp_sf=$(head -c "$_evp_sl" "$_evp_f" 2>/dev/null | cksum | { read -r _a _b; printf '%s' "$_a"; })
		_evp_ss=$(tail -c +"$((_evp_off - _evp_sl + 1))" "$_evp_f" 2>/dev/null | head -c "$_evp_sl" | cksum | { read -r _a _b; printf '%s' "$_a"; })
		_evp_new_sig="${_evp_sl}:${_evp_sf}:${_evp_ss}"
	fi
	pn_input_state_save "$_evp_f" "$_evp_off" "$PN_INPUT_META" "$_evp_new_sig"
	rm -f "$_evp_table" 2>/dev/null || :
	[ "$_evp_handled" = 1 ] && return 0
	return 1
}

# Backwards-compatible name used by older callers.
pn_input_poll() { pn_event_poll; }

# pn_process_signals — handle asynchronous SIGUSR1 (reload config) and
# SIGUSR2 (poll input events) at a safe point outside an LLM stream.
pn_process_signals() {
	_ps_done=0
	if [ "${PN_SIGNAL_USR2:-0}" = 1 ] || [ -f "${PN_TMP:-}/sig.usr2" ]; then
		rm -f "${PN_TMP:-}/sig.usr2" 2>/dev/null || :
		PN_SIGNAL_USR2=0
		pn_event_poll force || :
		_ps_done=1
	fi
	if [ "${PN_SIGNAL_USR1:-0}" = 1 ] || [ -f "${PN_TMP:-}/sig.usr1" ]; then
		rm -f "${PN_TMP:-}/sig.usr1" 2>/dev/null || :
		PN_SIGNAL_USR1=0
		if command -v config_reload >/dev/null 2>&1; then
			config_reload >/dev/null 2>&1 || :
		fi
		if command -v tui_note >/dev/null 2>&1; then
			tui_note "configuration reloaded"
		else
			printf 'configuration reloaded\n'
		fi
		_ps_done=1
	fi
	[ "$_ps_done" = 1 ] && return 0
	return 1
}

pn_print_exported_pony_env() {
	{
		for _ppe_n in PONY_MODEL PONY_VARIANT PONY_PROVIDER PONY_MODE \
			PONY_COMPACT PONY_MODEL_CONTEXT PONY_MODEL_OUTPUT PONY_MODEL_WIRE \
			PONY_SESSION PONY_SESSION_DIR PONY_OUTPUT_FILE PONY_INPUT_FILE \
			PONY_TITLE PONY_PID PONY_VERSION $_PN_ENV_VARS; do
			[ -n "$_ppe_n" ] && printf '%s\n' "$_ppe_n"
		done
	} | LC_ALL=C sort -u | while IFS= read -r _ppe_n; do
		[ "$_ppe_n" = PONY_API_KEY ] && continue
		eval "_ppe_set=\${$_ppe_n+x}"
		[ "$_ppe_set" = x ] || continue
		eval "_ppe_v=\${$_ppe_n-}"
		pn_export_line "$_ppe_n" "$_ppe_v"
	done
	return 0
}

pn_shell_quote_set() {
	_psq_v=$1
	case "$_psq_v" in
		*"'"*)
			_psq_out=""
			while :; do
				case "$_psq_v" in
					*"'"*)
						_psq_out="$_psq_out${_psq_v%%"'"*}'\\''"
						_psq_v=${_psq_v#*"'"}
						;;
					*)
						_psq_out="$_psq_out$_psq_v"
						break
						;;
				esac
			done
			_psq_v=$_psq_out
			;;
	esac
	PN_QUOTED=$_psq_v
}

pn_export_line() {
	pn_shell_quote_set "$2"
	printf "export %s='%s'\n" "$1" "$PN_QUOTED"
	return 0
}

pn_var_line() {
	pn_shell_quote_set "$2"
	printf "%s='%s'\n" "$1" "$PN_QUOTED"
	return 0
}

# pn_file_size FILE — set PN_SIZE to the byte size of FILE (0 when missing).
# Uses a scratch file instead of command substitution to avoid a subshell fork.
pn_file_size() {
	_wn_dir=${PN_TOOL_TMP:-${PN_TMP:-}}
	if [ -n "$_wn_dir" ] && [ -d "$_wn_dir" ]; then
		wc -c < "$1" > "$_wn_dir/.wnum" 2>/dev/null || :
		PN_SIZE=""
		IFS= read -r PN_SIZE < "$_wn_dir/.wnum" 2>/dev/null || :
	else
		PN_SIZE=$(wc -c < "$1" 2>/dev/null) || PN_SIZE=0
	fi
	PN_SIZE=${PN_SIZE##* }
	case "$PN_SIZE" in '' | *[!0-9]*) PN_SIZE=0 ;; esac
}

# pn_file_lines FILE — set PN_LINES to the line count of FILE (0 when missing).
pn_file_lines() {
	_wn_dir=${PN_TOOL_TMP:-${PN_TMP:-}}
	if [ -n "$_wn_dir" ] && [ -d "$_wn_dir" ]; then
		wc -l < "$1" > "$_wn_dir/.wnum" 2>/dev/null || :
		PN_LINES=""
		IFS= read -r PN_LINES < "$_wn_dir/.wnum" 2>/dev/null || :
	else
		PN_LINES=$(wc -l < "$1" 2>/dev/null) || PN_LINES=0
	fi
	PN_LINES=${PN_LINES##* }
	case "$PN_LINES" in '' | *[!0-9]*) PN_LINES=0 ;; esac
}

limit_value_show_set() {
	case "${1:-off}" in
		'' | off | none | unlimited | 0 | *[!0-9]*) PN_LIMIT_SHOW=off ;;
		*) PN_LIMIT_SHOW=$1 ;;
	esac
}

_pn_usage_field() {
	_pu_val=""
	case "$1" in
		*"\"$2\":"*)
			_pu_val=${1#*"\"$2\":"}
			while :; do
				case "$_pu_val" in
					'' | [-0-9]*) break ;;
					*) _pu_val=${_pu_val#?} ;;
				esac
			done
			_pu_val=${_pu_val%%[!0-9]*}
			;;
	esac
	[ -n "$_pu_val" ] || _pu_val=-1
	PN_USAGE_VAL=$_pu_val
}

# pn_usage_read FILE — parse token usage from a usage JSON file into
# PN_USAGE_IN / PN_USAGE_OUT (-1 when absent). Pure shell: no awk fork.
pn_usage_read() {
	PN_USAGE_IN=-1
	PN_USAGE_OUT=-1
	[ -s "$1" ] || return 0
	_ur_line=""
	IFS= read -r _ur_line < "$1" 2>/dev/null || :
	[ -n "$_ur_line" ] || return 0
	_pn_usage_field "$_ur_line" prompt_tokens
	if [ "$PN_USAGE_VAL" -ge 0 ] 2>/dev/null; then
		PN_USAGE_IN=$PN_USAGE_VAL
	else
		_pn_usage_field "$_ur_line" input_tokens
		[ "$PN_USAGE_VAL" -ge 0 ] 2>/dev/null && PN_USAGE_IN=$PN_USAGE_VAL
	fi
	_pn_usage_field "$_ur_line" completion_tokens
	if [ "$PN_USAGE_VAL" -ge 0 ] 2>/dev/null; then
		PN_USAGE_OUT=$PN_USAGE_VAL
	else
		_pn_usage_field "$_ur_line" output_tokens
		[ "$PN_USAGE_VAL" -ge 0 ] 2>/dev/null && PN_USAGE_OUT=$PN_USAGE_VAL
	fi
	return 0
}

pn_switch_snapshot() {
	for _pss_n in PONY_MODEL PONY_VARIANT PONY_PROVIDER PONY_API_BASE \
		PONY_REQUEST_TIMEOUT PONY_MODEL_WIRE PONY_MODEL_CONTEXT PONY_MODEL_OUTPUT \
		PONY_MODE PONY_MAX_ITER PONY_MAX_TOOL_CALLS PONY_MAX_TOKENS_IN \
		PONY_MAX_TOKENS_OUT PONY_SESSION PONY_SESSION_DIR PONY_TITLE; do
		eval "_pss_v=\${$_pss_n-}"
		pn_export_line "$_pss_n" "$_pss_v"
	done
}

pn_switch_changes() {
	printf '%s\n' "$2" | while IFS= read -r _psc_l; do
		case "$PN_NL$1$PN_NL" in
			*"$PN_NL$_psc_l$PN_NL"*) ;;
			*) printf '%s\n' "$_psc_l" ;;
		esac
	done
}

pn_switch_run() {
	_psr_before=$(pn_switch_snapshot)
	"$@"
	_psr_rc=$?
	PN_SWITCH_REPORT=""
	if [ "$_psr_rc" -eq 0 ]; then
		PN_SWITCH_REPORT=$(pn_switch_changes "$_psr_before" "$(pn_switch_snapshot)")
	fi
	return "$_psr_rc"
}

pn_report_switch() {
	[ -n "${PN_SWITCH_REPORT:-}" ] && printf '%s\n' "$PN_SWITCH_REPORT"
	return 0
}

# _pn_ps_add_root PID — queue PID for pn_ps_report with its real PPID,
# skipping invalid/dead processes and duplicates.
_pn_ps_add_root() {
	_psrep_ar_pid=$1
	case "$_psrep_ar_pid" in '' | *[!0-9]*) return 0 ;; esac
	[ -d "/proc/$_psrep_ar_pid" ] || return 0
	case "$_psrep_added" in
		*" $_psrep_ar_pid "*) return 0 ;;
	esac
	case "$_psrep_seen" in
		*" $_psrep_ar_pid "*) return 0 ;;
	esac
	_psrep_added="${_psrep_added}$_psrep_ar_pid "
	_psrep_ar_ppid=0
	while IFS= read -r _psrep_l; do
		case "$_psrep_l" in
			PPid:*)
				_psrep_ar_ppid=${_psrep_l#PPid:}
				while :; do
					case "$_psrep_ar_ppid" in ' '*) _psrep_ar_ppid=${_psrep_ar_ppid#?} ;; *) break ;; esac
				done
				break
				;;
		esac
	done 2>/dev/null < "/proc/$_psrep_ar_pid/status"
	case "$_psrep_ar_ppid" in '' | *[!0-9]*) _psrep_ar_ppid=0 ;; esac
	_psrep_queue="$_psrep_queue $_psrep_ar_pid:$_psrep_ar_ppid"
}

# pn_ps_report — print current pony pid and all descendant processes, including
# active background jobs for this session (their wrapper may have been
# reparented after the tool subshell exited).
pn_ps_report() {
	printf 'PID\tPPID\tCMD\n'
	printf '%s\t%s\t%s\n' "$$" "0" "${0##*/}"
	_psrep_found=0
	_psrep_seen=" $$ "
	_psrep_added=" $$ "
	_psrep_queue=""
	_psrep_kids=""
	if [ -r "/proc/$$/task/$$/children" ]; then
		IFS= read -r _psrep_kids < "/proc/$$/task/$$/children" 2>/dev/null || :
	fi
	for _psrep_c in $_psrep_kids; do
		[ -n "$_psrep_c" ] || continue
		_pn_ps_add_root "$_psrep_c"
	done
	if command -v bg_dir_set >/dev/null 2>&1; then
		bg_dir_set
		for _psrep_d in "${PN_BG_DIR_PATH:-}"/bg_*; do
			[ -d "$_psrep_d" ] || continue
			[ -f "$_psrep_d/rc" ] && continue
			_psrep_sf=$(cat "$_psrep_d/session_file" 2>/dev/null)
			[ "$_psrep_sf" = "${PN_SESSION_FILE:-~$$}" ] || continue
			_psrep_bp=$(cat "$_psrep_d/pid" 2>/dev/null)
			_pn_ps_add_root "$_psrep_bp"
		done
	fi
	_psrep_scanned=0
	while :; do
		while [ -n "$_psrep_queue" ]; do
			set -- $_psrep_queue
			_psrep_item=$1
			shift
			_psrep_queue=$*
			_psrep_c=${_psrep_item%%:*}
			_psrep_parent=${_psrep_item#*:}
			case "$_psrep_seen" in *" $_psrep_c "*) continue ;; esac
			_psrep_seen="${_psrep_seen}$_psrep_c "
			_psrep_found=$((_psrep_found + 1))
			_psrep_cmd=$(tr '\000' ' ' < "/proc/$_psrep_c/cmdline" 2>/dev/null) || _psrep_cmd=""
			_psrep_cmd=${_psrep_cmd% }
			if [ -z "$_psrep_cmd" ]; then
				_psrep_cmd=""
				IFS= read -r _psrep_cmd < "/proc/$_psrep_c/comm" 2>/dev/null || :
			fi
			printf '%s\t%s\t%s\n' "$_psrep_c" "$_psrep_parent" "$_psrep_cmd"
			_psrep_kids=""
			if [ -r "/proc/$_psrep_c/task/$_psrep_c/children" ]; then
				IFS= read -r _psrep_kids < "/proc/$_psrep_c/task/$_psrep_c/children" 2>/dev/null || :
			fi
			for _psrep_k in $_psrep_kids; do
				[ -n "$_psrep_k" ] || continue
				_psrep_queue="$_psrep_queue $_psrep_k:$_psrep_c"
			done
		done
		[ "$_psrep_scanned" = 1 ] && break
		_psrep_scanned=1
		# Descendants of background jobs keep PONY_BG_OWNER in their
		# environment even after the wrapper exits and is reparented.
		[ -d /proc ] || continue
		_psrep_owner="PONY_BG_OWNER=$$"
		_psrep_envfiles=""
		if printf '' | grep -z -q '' 2>/dev/null; then
			_psrep_envfiles=$(LC_ALL=C grep -z -l -F -- "$_psrep_owner" \
				/proc/[0-9]*/environ 2>/dev/null)
		else
			for _psrep_path in /proc/[0-9]*/environ; do
				[ -r "$_psrep_path" ] || continue
				if tr '\000' '\n' 2>/dev/null < "$_psrep_path" | \
					grep -Fxq -- "$_psrep_owner"; then
					_psrep_envfiles="$_psrep_envfiles $_psrep_path"
				fi
			done
		fi
		for _psrep_path in $_psrep_envfiles; do
			_psrep_p=${_psrep_path#/proc/}
			_psrep_p=${_psrep_p%/environ}
			_pn_ps_add_root "$_psrep_p"
		done
	done
	[ "$_psrep_found" -gt 0 ] || printf '(no child processes)\n'
	return 0
}

pn_cleanup() {
	[ -n "${PONY_KEEP_TMP:-}" ] && return 0
	[ -n "${PN_TMP:-}" ] && [ -d "$PN_TMP" ] && rm -rf "$PN_TMP"
}
