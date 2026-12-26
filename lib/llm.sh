if ! command -v media_prepare_request >/dev/null 2>&1 && [ -n "${PN_AWK:-}" ]; then
	_mlib=${PN_AWK%/awk}
	[ -f "$_mlib/media.sh" ] && . "$_mlib/media.sh"
fi

# llm.sh — provider layer: request building + streaming over curl/wget.

llm_kind() {
	printf '%s' "${PN_PROVIDER_KIND:-${PONY_PROVIDER:-openai}}"
}

llm_url() {
	case "$(llm_kind)" in
		anthropic)
			printf '%s/messages' "${PONY_API_BASE:-https://api.anthropic.com}" ;;
		*)
			printf '%s/chat/completions' "${PONY_API_BASE:-https://api.openai.com/v1}" ;;
	esac
}

llm_mode_prompt() {
	case "${PONY_MODE:-build}" in
		plan) _mpf="${PONY_PLAN_PROMPT_FILE:-$PN_HOME/prompts/plan.md}" ;;
		btw)  _mpf="${PONY_BTW_PROMPT_FILE:-$PN_HOME/prompts/btw.md}" ;;
		*) return 0 ;;
	esac
	if [ -f "$_mpf" ]; then
		printf '\n\n'
		cat "$_mpf"
	fi
}

llm_has_tool() {
	case " ${PN_TOOLS_ENABLED:-} " in
		*" $1 "*) return 0 ;;
		*) return 1 ;;
	esac
}

llm_system_dynamic_sections() {
	printf '<rules>\n'
	if llm_has_tool read && { llm_has_tool edit || llm_has_tool write || llm_has_tool patch; }; then
		printf '%s\n' '- Read before editing; prefer edit over write.'
	fi
	if { llm_has_tool edit || llm_has_tool write || llm_has_tool patch; } && llm_has_tool exec; then
		printf '%s\n' '- Verify edits with exec (build/test/lint).'
	fi
	llm_has_tool todowrite && printf '%s\n' '- Use todowrite for multi-step work.'
	if llm_has_tool cancel; then
		printf '%s\n' '- Background results use `<background-result>`; cancel stops jobs.'
	elif llm_has_tool exec; then
		printf '%s\n' '- Background results use `<background-result>`.'
	fi
	llm_has_tool read && printf '%s\n' '- `read` also attaches image/audio/video/PDF media.'
	llm_has_tool request_secret && printf '%s\n' '- Use request_secret for missing secrets; never print them.'
	llm_has_tool pony && printf '%s\n' '- `pony`: runtime control.'
	llm_has_tool message && printf '%s\n' '- Messages: `message` tool targets self/id/index/latest. Delayed: background `exec` `sleep N; pony --send "$PONY_SESSION" '\''{"event":"message.created","data":"<text>"}'\''`. Incoming events interrupt as `[from <id>] <text>`; reply to that id; no acks.'
	llm_has_tool globals && printf '%s\n' '- `globals`: PONY_* variables get/set/list/unset.'
	if [ -n "${PN_TOOLS_ENABLED:-}" ]; then
		printf '%s\n' '- Keep paths relative to the project root.'
	fi
	printf '%s\n' '- Batch independent tool calls; results return in call order.'
	printf '%s\n' '- Be direct; short answers; no preamble or restating the task.'
	printf '%s\n' '- On failure, read the actual error; quote shell paths when in doubt.'
	printf '</rules>\n'
}

_agents_find_dir() {
	PN_AGENTS_FOUND=""
	_afd_dir=${1:-}
	[ -n "$_afd_dir" ] || return 1
	[ "$_afd_dir" = "/" ] || _afd_dir=${_afd_dir%/}
	if [ -f "$_afd_dir/AGENTS.md" ]; then
		PN_AGENTS_FOUND="$_afd_dir/AGENTS.md"
		return 0
	fi
	if [ -f "$_afd_dir/AGENT.md" ]; then
		PN_AGENTS_FOUND="$_afd_dir/AGENT.md"
		return 0
	fi
	return 1
}

agents_register_path() {
	case "${PONY_AGENTS:-auto}" in
		off | no | 0 | false) return 0 ;;
	esac
	_ar_path=${1:-}
	[ -n "$_ar_path" ] || return 0
	case "$_ar_path" in
		/*) _ar_abs=$_ar_path ;;
		*)  _ar_abs="$PWD/$_ar_path" ;;
	esac
	if [ -d "$_ar_abs" ]; then
		_ar_dir=$_ar_abs
	else
		pn_path_dir "$_ar_abs"
		_ar_dir=$PN_DIR
	fi
	case "$_ar_dir" in
		*"/../"* | *"/.." | *"/./"* | *"/." | *"//"*)
			_ar_old=$PWD
			if cd "$_ar_dir" 2>/dev/null; then
				_ar_dir=$PWD
			fi
			cd "$_ar_old" 2>/dev/null || :
			;;
	esac
	case "$_ar_dir" in
		"$PWD") return 0 ;;
		"$PWD"/*) ;;
		*) return 0 ;;
	esac
	while [ "$_ar_dir" != "$PWD" ]; do
		if _agents_find_dir "$_ar_dir"; then
			_ar_f=$PN_AGENTS_FOUND
			case "$PN_NL${PN_AGENTS_EXTRA_FILES:-}$PN_NL" in
				*"$PN_NL$_ar_f$PN_NL"*) ;;
				*)
					PN_AGENTS_EXTRA_FILES="${PN_AGENTS_EXTRA_FILES:+$PN_AGENTS_EXTRA_FILES$PN_NL}$_ar_f"
					;;
			esac
			if [ -n "${PN_TMP:-}" ] && [ -d "$PN_TMP" ]; then
				printf '%s\n' "$_ar_f" >> "$PN_TMP/agents.extra" 2>/dev/null || :
			fi
			return 0
		fi
		_ar_parent=${_ar_dir%/*}
		[ -n "$_ar_parent" ] || _ar_parent=/
		[ "$_ar_parent" = "$_ar_dir" ] && return 0
		case "$_ar_parent" in
			"$PWD") return 0 ;;
			"$PWD"/*) _ar_dir=$_ar_parent ;;
			*) return 0 ;;
		esac
	done
	return 0
}

llm_system_prompt() {
	_lsp_id=${PONY_SYSTEM_PROMPT:-${SYSTEM_PROMPTS_DEFAULT:-small}}
	_lsp_file=""
	if command -v systems_path_for >/dev/null 2>&1; then
		systems_path_for "$_lsp_id" && _lsp_file=$PN_SYSTEM_PATH
	else
		case "$_lsp_id" in
			none | small | medium | full) _lsp_file="$PN_HOME/prompts/$_lsp_id.md" ;;
		esac
	fi
	if [ -n "$_lsp_file" ] && [ -s "$_lsp_file" ]; then
		cat "$_lsp_file"
		printf '\n\n'
	fi
	llm_system_dynamic_sections

	llm_mode_prompt
	command -v skills_prompt >/dev/null 2>&1 && skills_prompt
	command -v todos_prompt >/dev/null 2>&1 && todos_prompt

	case "${PONY_AGENTS:-auto}" in
		off | no | 0 | false) return 0 ;;
	esac
	_ag_max="${PONY_AGENTS_MAX:-32768}"
	_ag_seen="$PN_NL"
	_lsp_agents_emit() {
		_lea_file=$1
		pn_file_size "$_lea_file"; _lea_sz=$PN_SIZE
		printf '\n\n## Instructions from %s\n\n' "$_lea_file"
		if [ "$_lea_sz" -gt "$_ag_max" ] 2>/dev/null; then
			if [ -n "${PN_TMP:-}" ] && [ -d "$PN_TMP" ]; then
				_lea_tmp="$PN_TMP/agents.cut"
				if cp "$_lea_file" "$_lea_tmp" 2>/dev/null; then
					pn_trunc "$_lea_tmp" "$_ag_max"
					cat "$_lea_tmp" 2>/dev/null
					rm -f "$_lea_tmp" 2>/dev/null || :
				else
					head -c "$_ag_max" "$_lea_file" 2>/dev/null
				fi
			else
				head -c "$_ag_max" "$_lea_file" 2>/dev/null
			fi
			printf '\n... [truncated: %s bytes total]' "$_lea_sz"
		else
			cat "$_lea_file" 2>/dev/null
		fi
		printf '\n'
	}
	_lsp_agents_emit_once() {
		_leo_file=$1
		[ -f "$_leo_file" ] || return 0
		case "$_ag_seen" in
			*"$PN_NL$_leo_file$PN_NL"*) return 0 ;;
		esac
		_ag_seen="${_ag_seen}$_leo_file$PN_NL"
		_lsp_agents_emit "$_leo_file"
	}
	if [ -n "${PONY_HOME:-}" ] && _agents_find_dir "$PONY_HOME"; then
		_lsp_agents_emit_once "$PN_AGENTS_FOUND"
	fi
	_lsp_ag_stack=""
	_lsp_ag_dir=$PWD
	while :; do
		if _agents_find_dir "$_lsp_ag_dir"; then
			_lsp_ag_stack="$PN_AGENTS_FOUND$PN_NL$_lsp_ag_stack"
		fi
		[ "$_lsp_ag_dir" = "/" ] && break
		_lsp_ag_parent=${_lsp_ag_dir%/*}
		[ -n "$_lsp_ag_parent" ] || _lsp_ag_parent=/
		[ "$_lsp_ag_parent" = "$_lsp_ag_dir" ] && break
		_lsp_ag_dir=$_lsp_ag_parent
	done
	while IFS= read -r _ag || [ -n "$_ag" ]; do
		[ -n "$_ag" ] || continue
		_lsp_agents_emit_once "$_ag"
	done <<EOF
$_lsp_ag_stack
EOF
	_lsp_ag_extra_src=""
	if [ -n "${PN_TMP:-}" ] && [ -f "$PN_TMP/agents.extra" ]; then
		_lsp_ag_extra_src=$(cat "$PN_TMP/agents.extra" 2>/dev/null)
	fi
	_lsp_ag_extra_all="${PN_AGENTS_EXTRA_FILES:-}"
	[ -n "$_lsp_ag_extra_src" ] && _lsp_ag_extra_all="${_lsp_ag_extra_all:+$_lsp_ag_extra_all$PN_NL}$_lsp_ag_extra_src"
	if [ -n "$_lsp_ag_extra_all" ]; then
		while IFS= read -r _ag || [ -n "$_ag" ]; do
			[ -n "$_ag" ] || continue
			[ -f "$_ag" ] || continue
			case "$_ag" in "$PWD"/*) ;; *) continue ;; esac
			_lsp_agents_emit_once "$_ag"
		done <<EOF
$_lsp_ag_extra_all
EOF
	fi
}

# llm_req_env_save / llm_req_env_restore — preserve one-shot request overrides
# around compact/btw/goal reviewer calls that run llm_stream in the main shell
# (so signal traps and poll wakeups target the waiting process).
llm_req_env_save() {
	for _lre_n in PN_REQ_MSGS PN_REQ_SYS PN_REQ_SYS_FILE PN_REQ_TOOLS PN_REQ_MODEL PN_REQ_MAX_TOKENS PN_LIVE; do
		eval "_lre_f=\${$_lre_n+x}"
		if [ "$_lre_f" = x ]; then
			eval "_LRE_SET_$_lre_n=1"
			eval "_LRE_VAL_$_lre_n=\${$_lre_n-}"
		else
			eval "_LRE_SET_$_lre_n="
		fi
	done
	return 0
}
llm_req_env_restore() {
	for _lre_n in PN_REQ_MSGS PN_REQ_SYS PN_REQ_SYS_FILE PN_REQ_TOOLS PN_REQ_MODEL PN_REQ_MAX_TOKENS PN_LIVE; do
		eval "_lre_f=\${_LRE_SET_$_lre_n:-}"
		if [ "$_lre_f" = 1 ]; then
			eval "$_lre_n=\${_LRE_VAL_$_lre_n-}"
		else
			unset "$_lre_n" 2>/dev/null || :
		fi
	done
	return 0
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
	_req_sys_file="$PN_TMP/sys.txt"
	if [ -n "${PN_REQ_SYS_FILE:-}" ]; then
		cp "$PN_REQ_SYS_FILE" "$_req_sys_file"
	elif [ "${PN_REQ_SYS+set}" = set ]; then
		printf '%s' "$PN_REQ_SYS" > "$_req_sys_file"
	else
		llm_system_prompt > "$_req_sys_file"
	fi
	_req_model="${PN_REQ_MODEL:-${PN_MODEL_WIRE:-$PONY_MODEL}}"
	case "${PN_PROVIDER_KIND:-${PONY_PROVIDER:-openai}}" in
		anthropic) _req_flavor=anthropic ;;
		*) _req_flavor=openai ;;
	esac
	_req_max=""
	_req_force=0
	if [ -n "${PN_REQ_MAX_TOKENS:-}" ]; then
		pn_limit_num_set "$PN_REQ_MAX_TOKENS"
		if [ "$PN_LIMIT_NUM" -gt 0 ]; then _req_max=$PN_LIMIT_NUM; _req_force=1; fi
	fi
	if [ "$_req_force" = 0 ]; then
		pn_limit_num_set "${PONY_MAX_TOKENS_OUT:-off}"
		if [ "$PN_LIMIT_NUM" -gt 0 ]; then _req_max=$PN_LIMIT_NUM; _req_force=1; fi
	fi
	if [ "$_req_force" = 0 ] && [ "$_req_flavor" = anthropic ]; then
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
		-v FORMAT="$_req_flavor" \
		-v MAX_TOKENS="$_req_max" \
		-v FORCE_MAX="$_req_force" \
		-v TOOLS_FILE="$_req_tools" \
		-v SYS_FILE="$_req_sys_file" \
		-v PARAMS_FILE="$PN_TMP/params.json" \
		-v MEDIA_MAP="$_media_map" \
		"$_req_msgs" > "$PN_TMP/req.json"
	if [ -n "${PONY_DEBUG:-}" ]; then
		pn_file_size "$PN_TMP/req.json"
		pn_debug "request built: $PN_SIZE bytes, model=$_req_model"
	fi
}

PN_HAVE_FFLUSH=""
llm_have_fflush() {
	[ -n "$PN_HAVE_FFLUSH" ] && return 0
	if LC_ALL=C awk 'BEGIN{fflush("")}' >/dev/null 2>&1; then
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
	_lea_tmp="${PN_TMP:-/tmp}/awk.probe.$$"
	LC_ALL=C awk --version > "$_lea_tmp" 2>&1 || :
	_lea_ver=""
	IFS= read -r _lea_ver < "$_lea_tmp" 2>/dev/null || :
	case "$_lea_ver" in
		*'GNU Awk'*)
			[ -n "$PN_HAVE_FFLUSH" ] || PN_HAVE_FFLUSH=1
			if pn_have stdbuf; then
				PN_AWK_CMD="stdbuf -i0 -o0 awk"
			else
				PN_AWK_CMD="awk"
			fi
			;;
		*)
			LC_ALL=C awk -W interactive 'BEGIN{}' > "$_lea_tmp" 2>&1 || :
			_lea_out=""
			while IFS= read -r _lea_l || [ -n "$_lea_l" ]; do
				_lea_out="$_lea_out $_lea_l"
			done < "$_lea_tmp"
			case "$_lea_out" in
				*ignored* | *unrecognized* | *unknown* | *illegal*) PN_AWK_CMD="awk" ;;
				*) PN_AWK_CMD="awk -W interactive" ;;
			esac
			;;
	esac
	rm -f "$_lea_tmp" 2>/dev/null || :
	PN_AWK_CMD_SET=1
}

llm_parse() {
	_lp_bg=0
	[ "${1:-}" = bg ] && _lp_bg=1
	llm_awk_cmd
	llm_have_fflush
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
	case "${PN_PROVIDER_KIND:-${PONY_PROVIDER:-openai}}" in
		anthropic) _lp_parser=$PN_AWK/sse-anthropic.awk ;;
		*) _lp_parser=$PN_AWK/sse-openai.awk ;;
	esac
	if [ "$_lp_bg" = 1 ]; then
		# Background parser: exec awk directly so no wrapper shell lingers
		# during the stream; awk writes sse.done/sse.rc and signals USR2.
		# shellcheck disable=SC2086
		LC_ALL=C exec $PN_AWK_CMD -f "$PN_AWK/jsonlib.awk" -f "$_lp_parser" \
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
			-v THINK_CLOSE="$_th_close" \
			-v OUT_PHASE="$PN_TMP/stream.phases" \
			-v OUT_DONE="$PN_TMP/sse.done" \
			-v OUT_RC="$PN_TMP/sse.rc" \
			-v SIGNAL_PID="$$" \
			-v SPIN_MARKER="$PN_TMP/llm.spin"
	fi
	# shellcheck disable=SC2086
	LC_ALL=C $PN_AWK_CMD -f "$PN_AWK/jsonlib.awk" -f "$_lp_parser" \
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
		-v THINK_CLOSE="$_th_close" \
		-v OUT_PHASE="$PN_TMP/stream.phases"
}

# llm_write_curl_cfg FILE MODE KEY — write curl -K config with auth headers.
# Keeps the API key out of the process command line (not visible in ps).
llm_write_curl_cfg() {
	_cfgf=$1
	_cfgmode=$2
	_cfgkey=$3
	_ck=$_cfgkey
	case "$_ck" in *"$PN_NL"* | *"$PN_CR"*) _ck=$(printf '%s' "$_ck" | tr -d '\r\n') ;; esac
	case "$_ck" in *\\* | *\"*) _ck=$(printf '%s' "$_ck" | sed 's/\\/\\\\/g; s/"/\\"/g') ;; esac
	(
		umask 077
		if [ "$_cfgmode" = anthropic ]; then
			printf 'header = "content-type: application/json"\nheader = "x-api-key: %s"\nheader = "anthropic-version: 2023-06-01"\n' "$_ck"
		else
			printf 'header = "content-type: application/json"\nheader = "authorization: Bearer %s"\n' "$_ck"
		fi > "$_cfgf"
	)
}

# llm_drain_phase_hooks — invoke hook_stream_phase once per observed phase.
llm_drain_phase_hooks() {
	[ -s "$PN_TMP/stream.phases" ] || return 0
	while IFS= read -r _ldp_phase || [ -n "$_ldp_phase" ]; do
		[ -n "$_ldp_phase" ] || continue
		case " ${_LS_PHASE_HOOKED:-} " in
			*" $_ldp_phase "*) continue ;;
		esac
		_LS_PHASE_HOOKED="${_LS_PHASE_HOOKED:+$_LS_PHASE_HOOKED }$_ldp_phase"
		pn_hook hook_stream_phase "$_ldp_phase"
	done < "$PN_TMP/stream.phases"
	return 0
}

# _llm_wait_done — wait for a background parser wrapper to signal completion
# while polling for SIGINT and PONY_INPUT_FILE. Returns parser exit status, or
# 130 when stopped by signal/input (PN_INTERRUPTED is left set).
_llm_wait_done() {
	_lwd_stop=0
	_lwd_spin=1
	: > "$PN_TMP/llm.spin" 2>/dev/null || :
	pn_now_ms_set
	_lwd_start=$PN_NOW_MS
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
			command -v llm_drain_phase_hooks >/dev/null 2>&1 && llm_drain_phase_hooks || :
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
				rm -f "$PN_TMP/llm.spin" 2>/dev/null || :
				pn_poll_sleep
				continue
			fi
		fi
		if command -v pn_poll_due >/dev/null 2>&1; then
			if pn_poll_due; then
				if command -v pn_event_poll >/dev/null 2>&1 && pn_event_poll; then
					if [ "${PN_PAUSED:-0}" = 1 ]; then
						pn_wait_until_cont
					fi
					if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
						_lwd_stop=1
						break
					fi
				fi
			fi
		elif command -v pn_event_poll >/dev/null 2>&1 && pn_event_poll; then
			if [ "${PN_PAUSED:-0}" = 1 ]; then
				pn_wait_until_cont
			fi
			if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
				_lwd_stop=1
				break
			fi
		fi
		if [ -n "${_lse_ppid:-}" ] && ! kill -0 "$_lse_ppid" 2>/dev/null && [ ! -f "$PN_TMP/sse.done" ]; then
			_lwd_stop=1
			break
		fi
		if [ "$_lwd_spin" = 1 ]; then
			pn_now_ms_set
			if [ $((PN_NOW_MS - _lwd_start)) -lt 30 ]; then
				continue
			fi
			_lwd_spin=0
			rm -f "$PN_TMP/llm.spin" 2>/dev/null || :
		fi
		if command -v pn_poll_sleep >/dev/null 2>&1; then
			pn_poll_sleep
		else
			sleep 10 2>/dev/null || sleep 10
		fi
	done
	rm -f "$PN_TMP/llm.spin" 2>/dev/null || :
	command -v llm_drain_phase_hooks >/dev/null 2>&1 && llm_drain_phase_hooks || :
	if [ "${PN_EVENT_USR1:-0}" = 1 ]; then
		return 131
	fi
	if [ "$_lwd_stop" = 1 ]; then
		return 130
	fi
	if command -v pn_event_poll >/dev/null 2>&1; then
		pn_event_poll || :
	fi
	_lwd_rc=""
	[ -f "$PN_TMP/sse.rc" ] && IFS= read -r _lwd_rc < "$PN_TMP/sse.rc" 2>/dev/null || :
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
			llm_parse bg < "$_lse_fifo" 2>> "$PN_TMP/sse.err" &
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

# _llm_retry_wait DELAY — sleep between model retries while remaining
# interruptible by the same signals/input events as a live stream.
_llm_retry_wait() {
	_lrw_delay=$1
	pn_now_ms_set
	_lrw_deadline=$((PN_NOW_MS + _lrw_delay * 1000))
	while :; do
		if [ "${PN_SIGNAL_USR1:-0}" = 1 ] || [ -f "${PN_TMP:-}/sig.usr1" ]; then
			rm -f "${PN_TMP:-}/sig.usr1" 2>/dev/null || :
			PN_SIGNAL_USR1=0
			PN_EVENT_USR1=1
			PN_INTERRUPTED=1
			return 131
		fi
		if [ "${PN_SIGNAL_USR2:-0}" = 1 ] || [ -f "${PN_TMP:-}/sig.usr2" ]; then
			rm -f "${PN_TMP:-}/sig.usr2" 2>/dev/null || :
			PN_SIGNAL_USR2=0
			pn_event_poll force || :
		fi
		if [ "${PN_INTERRUPTED:-0}" = 1 ] || [ "${PN_INPUT_RECEIVED:-0}" = 1 ]; then
			return 130
		fi
		if [ "${PN_PAUSED:-0}" = 1 ]; then
			pn_wait_until_cont
			continue
		fi
		pn_now_ms_set
		_lrw_rem=$((_lrw_deadline - PN_NOW_MS))
		if [ "$_lrw_rem" -le 0 ]; then
			pn_event_poll || :
			if [ "${PN_INTERRUPTED:-0}" = 1 ] || [ "${PN_INPUT_RECEIVED:-0}" = 1 ]; then
				return 130
			fi
			return 0
		fi
		_lrw_sec=$(((_lrw_rem + 999) / 1000))
		sleep "$_lrw_sec" 2>/dev/null &
		_lrw_pid=$!
		PN_POLL_PID=$_lrw_pid
		if [ "${PN_POLL_WAKE:-0}" != 1 ]; then
			wait "$_lrw_pid" 2>/dev/null || :
		fi
		PN_POLL_PID=""
		PN_POLL_WAKE=0
		kill "$_lrw_pid" 2>/dev/null || :
		wait "$_lrw_pid" 2>/dev/null || :
	done
}

# llm_stream — call the model; retry model/stream errors indefinitely with
# progressive delays (1,2,4,8,10,10... seconds) until success or interruption.
# Returns 0 on success, 130 on interrupt/input event, 131 on SIGUSR1 reload.
llm_stream() {
	_ls_delay=1
	_ls_attempt=0
	while :; do
		_ls_attempt=$((_ls_attempt + 1))
		if [ "$_ls_attempt" -gt 1 ]; then
			pn_state_status reasoning
			pn_state_save_session
		fi
		_LS_PHASE_HOOKED=""
		pn_hook hook_model_request "$PONY_MODEL" "$PONY_PROVIDER" "$_ls_attempt"
		_llm_stream_once
		_ls_rc=$?
		llm_drain_phase_hooks || :
		pn_hook hook_stream_end "$_ls_rc"
		pn_hook hook_model_response "$_ls_rc" "$PONY_MODEL" "$PONY_PROVIDER"
		case "$_ls_rc" in
			0) return 0 ;;
			130 | 131) return "$_ls_rc" ;;
		esac
		if [ "${PN_SIGNAL_USR1:-0}" = 1 ] || [ -f "${PN_TMP:-}/sig.usr1" ]; then
			rm -f "${PN_TMP:-}/sig.usr1" 2>/dev/null || :
			PN_SIGNAL_USR1=0
			PN_EVENT_USR1=1
			PN_INTERRUPTED=1
			return 131
		fi
		if [ "${PN_INTERRUPTED:-0}" = 1 ] || [ "${PN_INPUT_RECEIVED:-0}" = 1 ]; then
			return 130
		fi
		if [ -z "${PN_MODEL_ERROR_CODE:-}" ]; then
			PN_MODEL_ERROR_CODE=request_error
			PN_MODEL_ERROR_DETAIL=""
			if [ -s "$PN_TMP/stream.error" ]; then
				IFS= read -r PN_MODEL_ERROR_DETAIL < "$PN_TMP/stream.error" 2>/dev/null || :
			fi
			if [ -z "$PN_MODEL_ERROR_DETAIL" ] && [ -s "$PN_TMP/sse.err" ]; then
				IFS= read -r PN_MODEL_ERROR_DETAIL < "$PN_TMP/sse.err" 2>/dev/null || :
			fi
			[ -n "$PN_MODEL_ERROR_DETAIL" ] || PN_MODEL_ERROR_DETAIL="stream error"
			PN_MODEL_ERROR_HTTP=${PN_MODEL_ERROR_HTTP:-0}
		fi
		if [ -n "${PN_SESSION_FILE:-}" ]; then
			pn_state_status error
			pn_state_save_session
		fi
		pn_hook hook_model_error request "$PN_MODEL_ERROR_CODE" "${PN_MODEL_ERROR_HTTP:-0}" "$PN_MODEL_ERROR_DETAIL"
		if command -v tui_note >/dev/null 2>&1; then
			tui_note "model error: retrying in ${_ls_delay}s"
		fi
		if command -v tui_stream_error >/dev/null 2>&1; then
			tui_stream_error
		fi
		: > "$PN_TMP/content.txt"
		: > "$PN_TMP/thinking.txt"
		: > "$PN_TMP/toolcalls.jsonl"
		: > "$PN_TMP/finish.txt"
		: > "$PN_TMP/usage.txt"
		_llm_retry_wait "$_ls_delay"
		_ls_wrc=$?
		case "$_ls_wrc" in
			0) ;;
			*) return "$_ls_wrc" ;;
		esac
		case "$_ls_delay" in
			1) _ls_delay=2 ;;
			2) _ls_delay=4 ;;
			4) _ls_delay=8 ;;
			*) _ls_delay=10 ;;
		esac
	done
}

# _llm_stream_once — one LLM attempt. Live-prints deltas; fills output files.
# Returns non-zero on empty stream, HTTP error, or a stream that ended
# without a finish/stop marker.
_llm_stream_once() {
	# Probe streaming support in the parent shell so background parser
	# subshells inherit the cached command/flush flags instead of re-probing.
	llm_awk_cmd
	llm_have_fflush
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
	: > "$PN_TMP/stream.phases"
	PN_MODEL_ERROR_CODE=""
	PN_MODEL_ERROR_HTTP=""
	PN_MODEL_ERROR_DETAIL=""

	_provider=${PN_PROVIDER_KIND:-${PONY_PROVIDER:-openai}}
	pn_limit_num_set "${PONY_REQUEST_TIMEOUT:-0}"
	_timeout=$PN_LIMIT_NUM

	case "$_provider" in
	mock)
		_turn=0
		[ -f "$PN_TMP/mock_turn" ] && { IFS= read -r _turn < "$PN_TMP/mock_turn" 2>/dev/null || :; }
		case "$_turn" in '' | *[!0-9]*) _turn=0 ;; esac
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
		case "$_provider" in
			anthropic)
				_url="${PONY_API_BASE:-https://api.anthropic.com}/messages"
				_mode=anthropic
				_key=${PONY_API_KEY:-${ANTHROPIC_API_KEY:-}}
				;;
			*)
				_url="${PONY_API_BASE:-https://api.openai.com/v1}/chat/completions"
				_mode=openai
				_key=${PONY_API_KEY:-${OPENAI_API_KEY:-}}
				;;
		esac
		pn_limit_num_set "${PONY_STREAM_IDLE_TIMEOUT:-300}"
		_idle=$PN_LIMIT_NUM
		if pn_have curl; then
			llm_write_curl_cfg "$PN_TMP/curl.cfg" "$_mode" "$_key"
			set -- -sS -N -X POST "$_url" \
				-K "$PN_TMP/curl.cfg" \
				--data-binary "@$PN_TMP/req.json" \
				-D "$PN_TMP/headers.h"
			pn_limit_num_set "${PONY_CONNECT_TIMEOUT:-30}"
			_connect=$PN_LIMIT_NUM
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

	[ -f "$PN_TMP/toolcalls.jsonl" ] || : > "$PN_TMP/toolcalls.jsonl"

	if [ -s "$PN_TMP/headers.h" ]; then
		_http=""
		IFS=' ' read -r _proto _http _hrest < "$PN_TMP/headers.h" 2>/dev/null || :
		case "$_http" in
			4[0-9][0-9] | 5[0-9][0-9])
				PN_MODEL_ERROR_CODE="http_${_http}"
				PN_MODEL_ERROR_HTTP=$_http
				PN_MODEL_ERROR_DETAIL="HTTP $_http"
				printf 'HTTP %s\n' "$_http" > "$PN_TMP/stream.error"
				return 1
				;;
		esac
	fi

	if [ ! -s "$PN_TMP/finish.txt" ] && [ ! -s "$PN_TMP/content.txt" ] \
		&& [ ! -s "$PN_TMP/toolcalls.jsonl" ]; then
		PN_MODEL_ERROR_CODE="empty_stream"
		PN_MODEL_ERROR_HTTP=0
		PN_MODEL_ERROR_DETAIL="empty stream (no finish/content)"
		printf 'empty stream (no finish/content)\n' > "$PN_TMP/stream.error"
		return 1
	fi

	# A complete stream must carry a finish/stop marker. A connection cut
	# mid-answer leaves partial content without finish_reason; treating that
	# as success would persist a truncated assistant message.
	if [ ! -s "$PN_TMP/finish.txt" ]; then
		PN_MODEL_ERROR_CODE="missing_finish"
		PN_MODEL_ERROR_HTTP=0
		PN_MODEL_ERROR_DETAIL="stream ended without finish_reason"
		printf 'stream ended without finish_reason\n' > "$PN_TMP/stream.error"
		return 1
	fi
	_finish_val=""
	IFS= read -r _finish_val < "$PN_TMP/finish.txt" 2>/dev/null || :
	case "$_finish_val" in
		error)
			PN_MODEL_ERROR_CODE="finish_error"
			PN_MODEL_ERROR_HTTP=0
			PN_MODEL_ERROR_DETAIL="stream error (finish_reason=error)"
			printf 'stream error (finish_reason=error)\n' > "$PN_TMP/stream.error"
			return 1
			;;
	esac
	return 0
}
