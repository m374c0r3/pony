# util.sh — portable helpers (POSIX sh, no bashisms).

PN_TAB=$(printf '\t')
PN_CR=$(printf '\r')
PN_NL='
'

# pn_have CMD — is CMD on PATH?
pn_have() { command -v -- "$1" >/dev/null 2>&1; }

# pn_warn MSG / pn_die MSG
pn_warn() { printf 'pony: %s\n' "$1" >&2; }
pn_die()  { printf 'pony: %s\n' "$1" >&2; exit 1; }

# pn_now_ms — monotonic milliseconds since boot when /proc/uptime is readable
# (read builtin + arithmetic, no fork), otherwise epoch milliseconds via date.
PN_DATE_MS=""
pn_now_ms() {
	if [ -r /proc/uptime ]; then
		IFS=' .' read -r _pn_s _pn_f _pn_r < /proc/uptime 2>/dev/null
		case "${_pn_s:-}" in
			'' | *[!0-9]*) ;;
			*)
				case "${_pn_f:-0}" in
					'' | *[!0-9]*) _pn_f=0 ;;
					0*) _pn_f=${_pn_f#0} ;;
				esac
				[ -n "$_pn_f" ] || _pn_f=0
				if [ "${#_pn_f}" -eq 1 ]; then _pn_f="${_pn_f}0"; fi
				printf '%s' "$((_pn_s * 1000 + _pn_f * 10))"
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
		date +%s%3N
	else
		printf '%s000' "$(date +%s)"
	fi
}

# pn_ends_nl FILE — does FILE end with a newline? (0 = yes)
pn_ends_nl() {
	[ -s "$1" ] || return 1
	[ "$(tail -c 1 "$1" | wc -l)" -eq 1 ]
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
			# decimal byte values of the tail of the kept prefix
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

# pn_cap FILE MAX — head -c MAX of FILE to stdout (no marker).
pn_cap() { head -c "$2" "$1"; }

# pn_reg_remove FILE KEY — drop the TSV row whose first field == KEY.
# Used to upsert entries in tool/provider/model registries (last wins).
pn_reg_remove() {
	[ -f "$1" ] || return 0
	LC_ALL=C awk -F "$PN_TAB" -v n="$2" '$1 != n' "$1" > "$1.tmp" 2>/dev/null \
		&& mv "$1.tmp" "$1"
}

# pn_reg_get FILE KEY COL — last TSV row's COL where first field == KEY.
# Returns 1 when no such row exists (an empty column still counts as found).
pn_reg_get() {
	[ -f "$1" ] || return 1
	LC_ALL=C awk -F "$PN_TAB" -v k="$2" -v c="$3" '
		$1 == k { v = $c; found = 1 }
		END { if (!found) exit 1; printf "%s", v }
	' "$1"
}

# limit_set_field FIELD VALUE — set a per-turn limit. Fields: max-tokens-in,
# max-tokens-out, max-tool-calls, max-iter. VALUE is a non-negative integer or
# off/none/unlimited (0 is also normalized to off). Runtime overrides are
# remembered so /reload can restore them.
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
	return 0
}

# limit_set VALUE — compatibility wrapper: sets max-iter.
limit_set() {
	limit_set_field max-iter "$1"
}

# limit_value_show VALUE — print off or the integer value.
limit_value_show() {
	case "${1:-off}" in
		'' | off | none | unlimited | 0) printf 'off' ;;
		*[!0-9]*) printf 'off' ;;
		*) printf '%s' "$1" ;;
	esac
}

# pn_limit_num VALUE — numeric per-turn limit (0 for off/none/unlimited/invalid).
pn_limit_num() {
	case "${1:-off}" in
		'' | off | none | unlimited | *[!0-9]*) printf '0' ;;
		*) printf '%s' "$1" ;;
	esac
}

# max_tokens_in_show / max_tokens_out_show / tool_calls_show / limit_show.
max_tokens_in_show() { limit_value_show "${PONY_MAX_TOKENS_IN:-off}"; }
max_tokens_out_show() { limit_value_show "${PONY_MAX_TOKENS_OUT:-off}"; }
tool_calls_show() { limit_value_show "${PONY_MAX_TOOL_CALLS:-off}"; }
limit_show() { limit_value_show "${PONY_MAX_ITER:-off}"; }

# pn_vars_show [NAME] — print all exported PONY_* vars, or one named PONY_*
# variable (NAME may be given with or without the PONY_ prefix).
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

# limits_show — print all four limit fields (machine-friendly label: value).
limits_show() {
	printf 'max-tokens-in: %s\n' "$(max_tokens_in_show)"
	printf 'max-tokens-out: %s\n' "$(max_tokens_out_show)"
	printf 'max-tool-calls: %s\n' "$(tool_calls_show)"
	printf 'max-iter: %s\n' "$(limit_show)"
}

# limits_show_env — print limit fields as shell export assignments.
limits_show_env() {
	pn_export_line PONY_MAX_TOKENS_IN "$(max_tokens_in_show)"
	pn_export_line PONY_MAX_TOKENS_OUT "$(max_tokens_out_show)"
	pn_export_line PONY_MAX_TOOL_CALLS "$(tool_calls_show)"
	pn_export_line PONY_MAX_ITER "$(limit_show)"
}

# pn_is_quiet — true when PONY_QUIET is enabled (1/true/yes/on).
pn_is_quiet() {
	case "${PONY_QUIET:-0}" in
		1 | true | yes | on) return 0 ;;
		*) return 1 ;;
	esac
}

# pn_is_raw — true when raw response output is enabled (--raw / PONY_RAW=1).
pn_is_raw() {
	case "${PONY_RAW:-0}" in
		1 | true | yes | on) return 0 ;;
		*) return 1 ;;
	esac
}

# pn_mtime FILE — file modification time as epoch seconds (0 when unknown).
pn_mtime() {
	_hm=$(stat -c %Y "$1" 2>/dev/null) || _hm=$(stat -f %m "$1" 2>/dev/null) || \
		_hm=$(date -r "$1" +%s 2>/dev/null)
	case "$_hm" in '' | *[!0-9]*) _hm=0 ;; esac
	printf '%s' "$_hm"
}

# pn_fmt_utc EPOCH — format epoch seconds as UTC "YYYY-MM-DD HH:MM" (or "-").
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

# pn_slug STR — filesystem-safe short slug.
pn_slug() {
	printf '%s' "$1" | sed 's/[^A-Za-z0-9._-]/-/g' | cut -c1-40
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

# pn_kill_tree PID [SIGNAL] — recursively signal a process and its children
# (uses Linux /proc children when available; falls back to a single kill).
pn_kill_tree() {
	_pkt_pid=$1
	_pkt_sig=${2:-TERM}
	case "$_pkt_pid" in '' | *[!0-9]*) return 0 ;; esac
	_pkt_kids=""
	if [ -r "/proc/$_pkt_pid/task/$_pkt_pid/children" ]; then
		_pkt_kids=$(cat "/proc/$_pkt_pid/task/$_pkt_pid/children" 2>/dev/null)
	fi
	for _pkt_c in $_pkt_kids; do
		pn_kill_tree "$_pkt_c" "$_pkt_sig"
	done
	kill -"$_pkt_sig" "$_pkt_pid" 2>/dev/null || :
	return 0
}

# pn_export_pony_env — export configured PONY_* variables to subprocesses.
# Credentials (PONY_API_KEY) are intentionally kept out of the exported env.
pn_export_pony_env() {
	[ -n "${_PN_ENV_VARS:-}" ] || return 0
	for _epe_n in $_PN_ENV_VARS; do
		[ "$_epe_n" = PONY_API_KEY ] && continue
		eval "_epe_set=\${$_epe_n+x}"
		[ "$_epe_set" = x ] || continue
		export "$_epe_n" 2>/dev/null || :
	done
	PONY_SESSION=${PN_SESSION_NAME:-}
	PONY_SESSION_DIR=$PWD
	PONY_SESSION_FILE=${PN_SESSION_FILE:-}
	if [ -n "${PN_SESSION_FILE:-}" ]; then
		_pe_base=${PN_SESSION_FILE%.jsonl}
		PONY_INPUT_FILE="${_pe_base}.input"
		PONY_OUTPUT_FILE="${_pe_base}.output"
	else
		PONY_INPUT_FILE=${PONY_INPUT_FILE:-${PN_TMP:-/tmp}/input}
		PONY_OUTPUT_FILE=${PONY_OUTPUT_FILE:-${PN_TMP:-/tmp}/output}
	fi
	PONY_TITLE=${PONY_TITLE:-}
	[ -n "${PN_VERSION:-}" ] && PONY_VERSION=$PN_VERSION
	[ -n "${PONY_PID:-}" ] || PONY_PID=$$
	PONY_MODEL_WIRE=${PN_MODEL_WIRE:-$PONY_MODEL}
	export PONY_SESSION PONY_SESSION_DIR PONY_SESSION_FILE PONY_TITLE PONY_PID PONY_MODEL_WIRE 2>/dev/null || :
	export PONY_INPUT_FILE PONY_OUTPUT_FILE 2>/dev/null || :
	[ -n "${PONY_VERSION:-}" ] && export PONY_VERSION 2>/dev/null || :
	return 0
}

# pn_input_init — ensure the auxiliary input file exists (mode 600 dir).
pn_input_init() {
	for _pii_f in "${PONY_INPUT_FILE:-}" "${PONY_OUTPUT_FILE:-}"; do
		[ -n "$_pii_f" ] || continue
		( umask 077 && mkdir -p "$(dirname "$_pii_f")" ) 2>/dev/null || :
		if [ ! -f "$_pii_f" ]; then
			( umask 077 && : > "$_pii_f" ) 2>/dev/null || :
		fi
	done
	return 0
}

# pn_output_sync — mirror current assistant text to PONY_OUTPUT_FILE.
pn_output_sync() {
	[ -n "${PONY_OUTPUT_FILE:-}" ] || return 0
	[ -f "$PN_TMP/content.txt" ] || return 0
	( umask 077 && cat "$PN_TMP/content.txt" > "$PONY_OUTPUT_FILE" ) 2>/dev/null || :
	return 0
}

# pn_poll_sleep — one low-frequency input/event poll step (default 1 s).
pn_poll_sleep() {
	_poll_t=${PONY_INPUT_POLL_INTERVAL:-1}
	case "$_poll_t" in
		'' | *[!0-9.]*) _poll_t=1 ;;
	esac
	sleep "$_poll_t" 2>/dev/null || sleep 1
}

# pn_event_display LABEL [TEXT] — show a received input-file event.
pn_event_display() {
	if command -v pn_is_quiet >/dev/null 2>&1 && { pn_is_quiet || pn_is_raw; }; then
		return 0
	fi
	if [ -n "${2:-}" ]; then
		_msg="event: $1 $2"
	else
		_msg="event: $1"
	fi
	if command -v tui_note >/dev/null 2>&1; then
		tui_note "$_msg"
	else
		printf '%s\n' "$_msg"
	fi
}

# pn_event_poll — consume events from PONY_INPUT_FILE.
# Strict case-sensitive names (no numeric prefixes):
#   SIGKILL   SIGTERM   SIGCONT   SIGSTOP   MSG <message>
# Unknown lines are ignored.
pn_event_poll() {
	_evp_f=${PONY_INPUT_FILE:-}
	[ -n "$_evp_f" ] && [ -s "$_evp_f" ] || return 1
	_evp_tmp="$PN_TMP/input.events.$$"
	cp "$_evp_f" "$_evp_tmp" 2>/dev/null || {
		head -c "${PONY_READ_MAX:-262144}" "$_evp_f" > "$_evp_tmp" 2>/dev/null || return 1
	}
	: > "$_evp_f" 2>/dev/null || :
	_evp_handled=0
	_evp_n=0
	_evp_total=$(LC_ALL=C awk 'END { print NR + 0 }' "$_evp_tmp" 2>/dev/null)
	case "$_evp_total" in '' | *[!0-9]*) _evp_total=0 ;; esac
	while IFS= read -r _evp_line || [ -n "$_evp_line" ]; do
		_evp_n=$((_evp_n + 1))
		_evp_line=${_evp_line%$PN_CR}
		[ -n "$_evp_line" ] || continue
		case "$_evp_line" in
			SIGKILL)
				pn_event_display SIGKILL
				PN_EVENT_KILL=1
				PN_INTERRUPTED=1
				_evp_handled=1
				break
				;;
			SIGTERM)
				pn_event_display SIGTERM
				PN_EVENT_TERM=1
				PN_INTERRUPTED=1
				_evp_handled=1
				break
				;;
			SIGCONT)
				pn_event_display SIGCONT
				PN_INPUT_TEXT=continue
				PN_INPUT_RECEIVED=1
				PN_INTERRUPTED=1
				_evp_handled=1
				break
				;;
			SIGSTOP)
				pn_event_display SIGSTOP
				PN_EVENT_STOP=1
				PN_INTERRUPTED=1
				_evp_handled=1
				break
				;;
			MSG\ *)
				_evp_msg=${_evp_line#MSG }
				[ -n "$_evp_msg" ] || continue
				pn_event_display MSG "$_evp_msg"
				PN_INPUT_TEXT=$_evp_msg
				PN_INPUT_RECEIVED=1
				PN_INTERRUPTED=1
				PN_EVENT_MSG=1
				_evp_handled=1
				break
				;;
			*)
				continue
				;;
		esac
	done < "$_evp_tmp"
	if [ -s "$_evp_tmp" ] && [ "$_evp_n" -lt "$_evp_total" ]; then
		tail -n +"$((_evp_n + 1))" "$_evp_tmp" >> "$_evp_f" 2>/dev/null || :
	fi
	rm -f "$_evp_tmp" 2>/dev/null || :
	[ "$_evp_handled" = 1 ] && return 0
	return 1
}

# Backwards-compatible name used by older callers.
pn_input_poll() { pn_event_poll; }

# pn_print_exported_pony_env — print exported PONY_* values in `export` style,
# sorted by variable name (credentials excluded).
pn_print_exported_pony_env() {
	{
		for _ppe_n in PONY_MODEL PONY_VARIANT PONY_PROVIDER PONY_MODE \
			PONY_COMPACT PONY_MODEL_CONTEXT PONY_MODEL_OUTPUT PONY_MODEL_WIRE \
			PONY_SESSION PONY_SESSION_DIR PONY_SESSION_FILE PONY_INPUT_FILE \
			PONY_OUTPUT_FILE PONY_TITLE PONY_PID PONY_VERSION $_PN_ENV_VARS; do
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

# pn_export_line NAME VALUE — print one shell-export assignment safely quoted.
pn_export_line() {
	_pel_v=$(printf '%s' "$2" | sed "s/'/'\\\\''/g")
	printf "export %s='%s'\n" "$1" "$_pel_v"
	return 0
}

# pn_switch_snapshot — capture public runtime variables for change reporting.
pn_switch_snapshot() {
	for _pss_n in PONY_MODEL PONY_VARIANT PONY_PROVIDER PONY_API_BASE \
		PONY_REQUEST_TIMEOUT PONY_MODEL_WIRE PONY_MODEL_CONTEXT PONY_MODEL_OUTPUT \
		PONY_MODE PONY_MAX_ITER PONY_MAX_TOOL_CALLS PONY_MAX_TOKENS_IN \
		PONY_MAX_TOKENS_OUT PONY_SESSION PONY_SESSION_DIR PONY_TITLE; do
		eval "_pss_v=\${$_pss_n-}"
		pn_export_line "$_pss_n" "$_pss_v"
	done
}

# pn_switch_changes BEFORE AFTER — print assignments that changed.
pn_switch_changes() {
	printf '%s\n' "$2" | while IFS= read -r _psc_l; do
		case "$PN_NL$1$PN_NL" in
			*"$PN_NL$_psc_l$PN_NL"*) ;;
			*) printf '%s\n' "$_psc_l" ;;
		esac
	done
}

# pn_switch_run CMD... — run a switch and capture changed env vars in
# PN_SWITCH_REPORT (only on success). The switch itself runs in this shell.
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

# pn_report_switch — print PN_SWITCH_REPORT (if any).
pn_report_switch() {
	[ -n "${PN_SWITCH_REPORT:-}" ] && printf '%s\n' "$PN_SWITCH_REPORT"
	return 0
}

# pn_cleanup — remove the state dir (called from bin trap).
pn_cleanup() {
	[ -n "${PONY_KEEP_TMP:-}" ] && return 0
	[ -n "${PN_TMP:-}" ] && [ -d "$PN_TMP" ] && rm -rf "$PN_TMP"
}