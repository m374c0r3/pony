# agent.sh — the agent loop.

agent_msg_count() {
	if command -v msg_count_set >/dev/null 2>&1; then
		msg_count_set
	else
		PN_MSG_COUNT=$(msg_count)
	fi
}

agent_state_idle() {
	if [ "${PN_TURN_TIMED:-0}" != 1 ]; then
		pn_now_ms_set
		_asi_ms=$((PN_NOW_MS - ${PN_TURN_T0:-$PN_NOW_MS}))
		case "$_asi_ms" in '' | *[!0-9]*) _asi_ms=0 ;; esac
		PN_TOTAL_MS=$(( ${PN_TOTAL_MS:-0} + _asi_ms ))
		PN_TURN_TIMED=1
	fi
	pn_state_status idle
	pn_state_save_session
}

agent_interrupted_finish() {
	PN_IN_AGENT_TURN=0
	PN_INTERRUPTED=0
	agent_state_idle
	if [ "${PN_ITER:-0}" -gt 0 ] && [ -n "${PN_TMP:-}" ]; then
		_aif_last=""
		[ -s "$PN_TMP/content.txt" ] && _aif_last="$PN_TMP/content.txt"
		[ -n "$_aif_last" ] || { [ -s "$PN_TMP/thinking.txt" ] && _aif_last="$PN_TMP/thinking.txt"; }
		[ -n "$_aif_last" ] && ! pn_ends_nl "$_aif_last" && printf '\n'
	fi
	if command -v tui_event >/dev/null 2>&1; then
		tui_event "[interrupted]"
	else
		printf '[interrupted]\n'
	fi
	if command -v tui_turn_stats >/dev/null 2>&1 && ! pn_is_raw && ! pn_is_quiet; then
		tui_turn_stats "${PN_TOTAL_MS:-0}" "$PN_ITER" 1
	fi
	return 130
}

agent_state_response() {
	_sr_nt=${1:-0}
	case "$_sr_nt" in '' | *[!0-9]*) _sr_nt=0 ;; esac
	PN_STATE_IDLE=0
	PN_STATE_REASONING=0
	[ -s "$PN_TMP/thinking.txt" ] && PN_STATE_REASONING=1
	PN_STATE_CONTENT=0
	[ -s "$PN_TMP/content.txt" ] && PN_STATE_CONTENT=1
	PN_STATE_TOOL=0
	if [ "$_sr_nt" -gt 0 ]; then
		PN_STATE_TOOL=1
		PN_STATE_STATUS=tool
	elif [ -s "$PN_TMP/content.txt" ]; then
		PN_STATE_STATUS=content
	elif [ -s "$PN_TMP/thinking.txt" ]; then
		PN_STATE_STATUS=reasoning
	else
		PN_STATE_STATUS=content
	fi
	pn_state_save_session
}

agent_user_message() {
	command -v session_ensure_file >/dev/null 2>&1 && session_ensure_file || :
	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ]; then
		_am_l2=""
		{ IFS= read -r _am_l1 || :; IFS= read -r _am_l2 || :; } < "$PN_SESSION_FILE" 2>/dev/null || :
		[ -n "$_am_l2" ] || session_set_title "$1"
	fi
	json_esc_str "$1"
	_esc=$PN_JSON_ESC
	_att=""
	if command -v media_pending_field >/dev/null 2>&1; then
		_att=$(media_pending_field)
	fi
	if [ -n "$_att" ]; then
		msg_append "{\"role\":\"user\",\"content\":\"$_esc\"$_att}"
		media_pending_reset
	else
		msg_append "{\"role\":\"user\",\"content\":\"$_esc\"}"
	fi
}

# agent_turn — run one user turn to completion. Returns:
#   0 ok, 130 interrupted, 1 stream/loop error.
agent_turn() {
	PN_ITER=0
	PN_INTERRUPTED=0
	PN_INPUT_RECEIVED=0
	PN_INPUT_TEXT=""
	PN_INPUT_FROM=""
	PN_EVENT_KILL=0
	PN_EVENT_TERM=0
	PN_EVENT_INT=0
	PN_EVENT_MESSAGE=0
	PN_EVENT_USR1=0
	PN_EVENT_CONT=0
	PN_PAUSED=0
	PN_COMPACT_PENDING=0
	PN_LIMIT_REACHED=0
	PN_TOOL_CALLS_TOTAL=0
	PN_MAX_TOKENS_IN_REACHED=0
	PN_MAX_TOKENS_OUT_REACHED=0
	PN_MAX_TOTAL_TOKENS_IN_REACHED=0
	PN_MAX_TOTAL_TOKENS_OUT_REACHED=0
	PN_LAST_IN_TOKENS="0"
	PN_LAST_OUT_TOKENS="0"
	_ms=0
	PN_IN_AGENT_TURN=1
	PN_TURN_TIMED=0
	pn_now_ms_set
	PN_TURN_T0=$PN_NOW_MS

	bg_collect || :

	compact_maybe || :
	if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
		agent_interrupted_finish
		return 130
	fi

	agent_msg_count
	_before=$PN_MSG_COUNT
	# rollback point: turn start, then advanced after every completed tool
	# batch — a stream error later in the turn must not discard finished work,
	# but an interrupt mid-batch rolls back past the dangling assistant
	# tool_calls message.
	_snap_m=$_before
	_snap_s=$((_before + 1)) # header line offset in the session file

	while :; do
		pn_limit_num_set "${PONY_MAX_TOTAL_ITER:-off}"; _max_titer=$PN_LIMIT_NUM
		if [ "$_max_titer" -gt 0 ] && [ "${PN_TOTAL_ITER:-0}" -ge "$_max_titer" ]; then
			tui_note "max total iterations (${_max_titer})"
			PN_LIMIT_REACHED=1
			break
		fi
		pn_limit_num_set "${PONY_MAX_TOTAL_TOOL_CALLS:-off}"; _max_ttools=$PN_LIMIT_NUM
		if [ "$_max_ttools" -gt 0 ] && [ "${PN_TOTAL_TOOL_CALLS:-0}" -ge "$_max_ttools" ]; then
			tui_note "max total tool calls (${_max_ttools})"
			PN_LIMIT_REACHED=1
			break
		fi
		pn_limit_num_set "${PONY_MAX_TOTAL_TOKENS_IN:-off}"; _lim_tin=$PN_LIMIT_NUM
		pn_limit_num_set "${PONY_MAX_TOTAL_TOKENS_OUT:-off}"; _lim_tout=$PN_LIMIT_NUM
		if [ "$_lim_tin" -gt 0 ] && [ "${PN_TOTAL_IN_TOKENS:-0}" -ge "$_lim_tin" ]; then
			tui_note "max total tokens in (${_lim_tin})"
			PN_LIMIT_REACHED=1
			break
		fi
		if [ "$_lim_tout" -gt 0 ] && [ "${PN_TOTAL_OUT_TOKENS:-0}" -ge "$_lim_tout" ]; then
			tui_note "max total tokens out (${_lim_tout})"
			PN_LIMIT_REACHED=1
			break
		fi
		PN_ITER=$((PN_ITER + 1))
		PN_TOTAL_ITER=$((PN_TOTAL_ITER + 1))
		pn_debug "iter $PN_ITER"

		bg_collect || :

		pn_limit_num_set "${PONY_MAX_TOKENS_OUT:-off}"
		_lim_out=$PN_LIMIT_NUM
		if [ "$_lim_out" -gt 0 ]; then
			PN_REQ_MAX_TOKENS=$_lim_out
		else
			unset PN_REQ_MAX_TOKENS 2>/dev/null || :
		fi
		llm_build_request
		# PN_REQ_MAX_TOKENS is a one-shot build override; never leak it into
		# later requests (btw/compact/goal) in the same process.
		unset PN_REQ_MAX_TOKENS 2>/dev/null || :
		pn_file_size "$PN_TMP/req.json"
		_in_est=$(((PN_SIZE + 3) / 4))
		PN_LAST_IN_TOKENS=$_in_est
		pn_limit_num_set "${PONY_MAX_TOKENS_IN:-off}"
		_lim_in=$PN_LIMIT_NUM
		if [ "$_lim_in" -gt 0 ] && [ "$_in_est" -ge "$_lim_in" ]; then
			tui_note "max tokens in (${_lim_in})"
			PN_LIMIT_REACHED=1
			break
		fi
		pn_state_status reasoning
		pn_state_save_session
		pn_now_ms_set
		_t0=$PN_NOW_MS
		llm_stream
		_stream_rc=$?
		pn_now_ms_set
		_ms=$((PN_NOW_MS - _t0))

		if [ "${PN_EVENT_USR1:-0}" = 1 ]; then
			PN_EVENT_USR1=0
			PN_INTERRUPTED=0
			PN_PAUSED=0
			if command -v config_reload >/dev/null 2>&1; then
				config_reload >/dev/null 2>&1 || :
			fi
			tui_note "configuration reloaded"
			PN_ITER=$((PN_ITER - 1))
			PN_TOTAL_ITER=$((PN_TOTAL_ITER - 1))
			continue
		fi

		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			if [ "${PN_EVENT_KILL:-0}" = 1 ]; then
				agent_rollback "$_snap_m" "$_snap_s"
				PN_IN_AGENT_TURN=0
				PN_INTERRUPTED=0
				agent_state_idle
				command -v pn_exit_kill >/dev/null 2>&1 && pn_exit_kill
				return 0
			fi
			if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
				agent_rollback "$_snap_m" "$_snap_s"
				PN_IN_AGENT_TURN=0
				PN_INTERRUPTED=0
				agent_state_idle
				return 0
			fi
			if [ "${PN_INPUT_RECEIVED:-0}" = 1 ]; then
				if [ "${PN_EVENT_MESSAGE:-0}" = 1 ]; then
					if [ -s "$PN_TMP/content.txt" ]; then
						_pmsg_esc=$(json_esc < "$PN_TMP/content.txt")
						[ -n "$_pmsg_esc" ] && msg_append "{\"role\":\"assistant\",\"content\":\"$_pmsg_esc\"}"
					fi
					PN_EVENT_MESSAGE=0
				else
					agent_rollback "$_snap_m" "$_snap_s"
				fi
				_agent_input=$PN_INPUT_TEXT
				PN_INPUT_RECEIVED=0
				PN_INPUT_TEXT=""
				PN_INPUT_FROM=""
				PN_INTERRUPTED=0
				agent_user_message "$_agent_input"
				agent_msg_count; _snap_m=$PN_MSG_COUNT
				_snap_s=$((_snap_m + 1))
				continue
			fi
			agent_rollback "$_snap_m" "$_snap_s"
			PN_EVENT_INT=0
			agent_interrupted_finish
			return 130
		fi

		if [ "$_stream_rc" -ne 0 ]; then
			PN_IN_AGENT_TURN=0
			tui_note "stream error"
			tui_stream_error
			agent_rollback "$_snap_m" "$_snap_s"
			pn_state_status error
			pn_state_save_session
			return 1
		fi

		_fin=""
		IFS= read -r _fin < "$PN_TMP/finish.txt" 2>/dev/null || :
		pn_usage_read "$PN_TMP/usage.txt"
		_pt=$PN_USAGE_IN
		_ct=$PN_USAGE_OUT
		if [ "$_pt" -ge 0 ] 2>/dev/null; then
			_ctu=$_ct
			[ "$_ctu" -ge 0 ] 2>/dev/null || _ctu=0
			PN_CONTEXT_TOKENS=$((_pt + _ctu))
			printf '%s\n' "$PN_CONTEXT_TOKENS" > "$PN_TMP/context_tokens"
		else
			_pt=""
		fi
		[ "$_ct" -ge 0 ] 2>/dev/null || _ct=""
		[ -n "$_pt" ] && PN_LAST_IN_TOKENS=$_pt
		if [ -n "$_ct" ]; then
			PN_LAST_OUT_TOKENS=$_ct
		else
			pn_file_size "$PN_TMP/content.txt"; _out_sz=$PN_SIZE
			pn_file_size "$PN_TMP/thinking.txt"; _th_sz=$PN_SIZE
			pn_file_size "$PN_TMP/toolcalls.jsonl"; _tc_sz=$PN_SIZE
			PN_LAST_OUT_TOKENS=$(((_out_sz + _th_sz + _tc_sz + 3) / 4))
		fi
		case "${PN_LAST_IN_TOKENS:-0}" in '' | *[!0-9]*) PN_LAST_IN_TOKENS=0 ;; esac
		case "${PN_LAST_OUT_TOKENS:-0}" in '' | *[!0-9]*) PN_LAST_OUT_TOKENS=0 ;; esac
		PN_TOTAL_IN_TOKENS=$(( ${PN_TOTAL_IN_TOKENS:-0} + PN_LAST_IN_TOKENS ))
		PN_TOTAL_OUT_TOKENS=$(( ${PN_TOTAL_OUT_TOKENS:-0} + PN_LAST_OUT_TOKENS ))
		if [ "$_lim_in" -gt 0 ] && [ -n "$_pt" ] && [ "$_pt" -ge "$_lim_in" ]; then
			PN_MAX_TOKENS_IN_REACHED=1
		fi
		if [ "$_lim_out" -gt 0 ]; then
			case "$_fin" in length | max_tokens) PN_MAX_TOKENS_OUT_REACHED=1 ;; esac
			[ -n "$_ct" ] && [ "$_ct" -ge "$_lim_out" ] && PN_MAX_TOKENS_OUT_REACHED=1
		fi
		if [ "$_lim_tin" -gt 0 ] && [ "$PN_TOTAL_IN_TOKENS" -ge "$_lim_tin" ]; then
			PN_MAX_TOTAL_TOKENS_IN_REACHED=1
		fi
		if [ "$_lim_tout" -gt 0 ] && [ "$PN_TOTAL_OUT_TOKENS" -ge "$_lim_tout" ]; then
			PN_MAX_TOTAL_TOKENS_OUT_REACHED=1
		fi

		if [ -s "$PN_TMP/toolcalls.jsonl" ]; then
			pn_file_lines "$PN_TMP/toolcalls.jsonl"; _nt=$PN_LINES
		else
			_nt=0
		fi

		_cesc=$(json_esc < "$PN_TMP/content.txt")
		if [ "$_nt" -gt 0 ]; then
			_tc=""
			while IFS= read -r _tcl || [ -n "$_tcl" ]; do
				[ -n "$_tcl" ] || continue
				_tc="${_tc:+$_tc,}$_tcl"
			done < "$PN_TMP/toolcalls.jsonl"
			msg_append "{\"role\":\"assistant\",\"content\":\"$_cesc\",\"tool_calls\":[$_tc]}"
		else
			msg_append "{\"role\":\"assistant\",\"content\":\"$_cesc\"}"
		fi
		agent_state_response "$_nt"

		if [ "$_nt" -eq 0 ]; then
			if [ "${PN_MAX_TOKENS_IN_REACHED:-0}" = 1 ]; then
				tui_note "max tokens in (${_lim_in})"
				PN_LIMIT_REACHED=1
			elif [ "${PN_MAX_TOKENS_OUT_REACHED:-0}" = 1 ]; then
				tui_note "max tokens out (${_lim_out})"
				PN_LIMIT_REACHED=1
			elif [ "${PN_MAX_TOTAL_TOKENS_IN_REACHED:-0}" = 1 ]; then
				tui_note "max total tokens in (${_lim_tin})"
				PN_LIMIT_REACHED=1
			elif [ "${PN_MAX_TOTAL_TOKENS_OUT_REACHED:-0}" = 1 ]; then
				tui_note "max total tokens out (${_lim_tout})"
				PN_LIMIT_REACHED=1
			fi
			break
		fi

		agent_run_tools "$_nt"
		PN_TOOL_CALLS_TOTAL=$((PN_TOOL_CALLS_TOTAL + _nt))
		PN_TOTAL_TOOL_CALLS=$(( ${PN_TOTAL_TOOL_CALLS:-0} + _nt ))
		PN_STATE_IDLE=0
		PN_STATE_STATUS=tool
		PN_STATE_REASONING=0
		PN_STATE_CONTENT=0
		PN_STATE_TOOL=1
		pn_state_save_session

		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			if [ "${PN_EVENT_KILL:-0}" = 1 ]; then
				agent_rollback "$_snap_m" "$_snap_s"
				PN_IN_AGENT_TURN=0
				PN_INTERRUPTED=0
				agent_state_idle
				command -v pn_exit_kill >/dev/null 2>&1 && pn_exit_kill
				return 0
			fi
			if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
				agent_rollback "$_snap_m" "$_snap_s"
				PN_IN_AGENT_TURN=0
				PN_INTERRUPTED=0
				agent_state_idle
				return 0
			fi
			if [ "${PN_INPUT_RECEIVED:-0}" = 1 ] && [ "${PN_EVENT_MESSAGE:-0}" = 1 ]; then
				_agent_input=$PN_INPUT_TEXT
				PN_INPUT_RECEIVED=0
				PN_INPUT_TEXT=""
				PN_INPUT_FROM=""
				PN_EVENT_MESSAGE=0
				PN_INTERRUPTED=0
				agent_user_message "$_agent_input"
				agent_msg_count; _snap_m=$PN_MSG_COUNT
				_snap_s=$((_snap_m + 1))
				continue
			fi
			agent_rollback "$_snap_m" "$_snap_s"
			PN_EVENT_INT=0
			agent_interrupted_finish
			return 130
		fi

		agent_msg_count; _snap_m=$PN_MSG_COUNT
		_snap_s=$((_snap_m + 1))

		if [ "${PN_COMPACT_PENDING:-0}" = 1 ]; then
			PN_COMPACT_PENDING=0
			compact_run || :
			if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
				agent_interrupted_finish
				return 130
			fi
			agent_msg_count; _snap_m=$PN_MSG_COUNT
			_snap_s=$((_snap_m + 1))
		fi

		compact_maybe || :
		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			agent_interrupted_finish
			return 130
		fi
		agent_msg_count; _snap_m=$PN_MSG_COUNT
		_snap_s=$((_snap_m + 1))

		if [ "${PN_MAX_TOKENS_IN_REACHED:-0}" = 1 ]; then
			tui_note "max tokens in (${_lim_in})"
			PN_LIMIT_REACHED=1
			break
		fi
		if [ "${PN_MAX_TOKENS_OUT_REACHED:-0}" = 1 ]; then
			tui_note "max tokens out (${_lim_out})"
			PN_LIMIT_REACHED=1
			break
		fi
		if [ "${PN_MAX_TOTAL_TOKENS_IN_REACHED:-0}" = 1 ]; then
			tui_note "max total tokens in (${_lim_tin})"
			PN_LIMIT_REACHED=1
			break
		fi
		if [ "${PN_MAX_TOTAL_TOKENS_OUT_REACHED:-0}" = 1 ]; then
			tui_note "max total tokens out (${_lim_tout})"
			PN_LIMIT_REACHED=1
			break
		fi
		pn_limit_num_set "${PONY_MAX_TOOL_CALLS:-off}"
		_max_tools=$PN_LIMIT_NUM
		if [ "$_max_tools" -gt 0 ] && [ "$PN_TOOL_CALLS_TOTAL" -ge "$_max_tools" ]; then
			tui_note "max tool calls (${_max_tools})"
			PN_LIMIT_REACHED=1
			break
		fi
		pn_limit_num_set "${PONY_MAX_ITER:-off}"
		_max_iter=$PN_LIMIT_NUM
		if [ "$_max_iter" -gt 0 ] && [ "$PN_ITER" -ge "$_max_iter" ]; then
			tui_note "max iterations (${_max_iter})"
			PN_LIMIT_REACHED=1
			break
		fi
		pn_limit_num_set "${PONY_MAX_TOTAL_TOOL_CALLS:-off}"
		_max_ttools=$PN_LIMIT_NUM
		if [ "$_max_ttools" -gt 0 ] && [ "$PN_TOTAL_TOOL_CALLS" -ge "$_max_ttools" ]; then
			tui_note "max total tool calls (${_max_ttools})"
			PN_LIMIT_REACHED=1
			break
		fi
		pn_limit_num_set "${PONY_MAX_TOTAL_ITER:-off}"
		_max_titer=$PN_LIMIT_NUM
		if [ "$_max_titer" -gt 0 ] && [ "$PN_TOTAL_ITER" -ge "$_max_titer" ]; then
			tui_note "max total iterations (${_max_titer})"
			PN_LIMIT_REACHED=1
			break
		fi
	done

	PN_IN_AGENT_TURN=0
	agent_state_idle
	if pn_is_raw; then
		: # raw provider stream was already printed by llm_sink
	elif pn_is_quiet; then
		if [ -s "$PN_TMP/content.txt" ]; then
			cat "$PN_TMP/content.txt"
			pn_ends_nl "$PN_TMP/content.txt" || printf '\n'
		fi
	else
		tui_turn_stats "${PN_TOTAL_MS:-0}" "$PN_ITER"
	fi
	return 0
}

# agent_background_followup — after a non-interactive turn, wait for pending
# session background jobs, deliver their results to the agent, and continue
# turns until no uncollected jobs remain.
agent_background_followup() {
	while :; do
		command -v bg_collect >/dev/null 2>&1 || return 0
		bg_collect || :
		if [ "${PN_BG_COLLECTED:-0}" -gt 0 ]; then
			if [ -n "${PN_BG_EVENTS:-}" ]; then
				if command -v tui_event >/dev/null 2>&1; then
					while IFS= read -r _abg_ev || [ -n "$_abg_ev" ]; do
						[ -n "$_abg_ev" ] || continue
						tui_event "[background] $_abg_ev"
					done <<EOF
$PN_BG_EVENTS
EOF
				elif ! pn_is_quiet && ! pn_is_raw; then
					printf '%s\n' "$PN_BG_EVENTS"
				fi
			fi
			PN_BG_EVENTS=""
			agent_turn
			_abg_rc=$?
			[ "$_abg_rc" -eq 0 ] || return "$_abg_rc"
			continue
		fi
		command -v bg_wait_ready >/dev/null 2>&1 || return 0
		bg_wait_ready || return $?
		if [ "${PN_BG_PENDING:-0}" != 1 ] && [ "${PN_BG_READY:-0}" != 1 ]; then
			return 0
		fi
	done
}

agent_run_tools() {
	_ard_root="$PN_TMP/agent_calls"
	rm -rf "$_ard_root"
	mkdir -p "$_ard_root" || return 1
	_ard_plan="$_ard_root/plan"
	: > "$_ard_plan"

	_ard_n=0
	while IFS= read -r _ard_tc; do
		[ -n "$_ard_tc" ] || continue
		_ard_n=$((_ard_n + 1))
		_ard_dir="$_ard_root/$_ard_n"
		mkdir -p "$_ard_dir"
		printf '%s' "$_ard_tc" > "$_ard_dir/call.json"
		LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/toolcall-parse.awk" \
			-v DIR="$_ard_dir" "$_ard_dir/call.json" 2>/dev/null
		_ard_name=""
		IFS= read -r _ard_name < "$_ard_dir/name.txt" 2>/dev/null || :
		[ -s "$_ard_dir/args.json" ] || printf '{}' > "$_ard_dir/args.json"
		printf '%s\t%s\t%s\n' "$_ard_n" "$_ard_name" "$_ard_dir" >> "$_ard_plan"
	done < "$PN_TMP/toolcalls.jsonl"

	_ard_pids=""
	: > "$_ard_root/pids"
	while IFS="$PN_TAB" read -r _ard_i _ard_name _ard_dir; do
		[ -n "$_ard_i" ] || continue
		if command -v hook_tool_pre >/dev/null 2>&1; then
			hook_tool_pre "$_ard_name"
		fi
		tui_tool_call "$_ard_name" "$_ard_dir/args.json"
		if [ "$_ard_name" = pony ] || [ "$_ard_name" = globals ]; then
			PN_TOOL_TMP="$_ard_dir"
			pn_now_ms_set; _ard_t0=$PN_NOW_MS
			tool_invoke "$_ard_name" "$_ard_dir/args.json" \
				> "$_ard_dir/result.txt" 2> "$_ard_dir/err.txt"
			_ard_prc=$?
			pn_now_ms_set
			printf '%s\n' "$_ard_prc" > "$_ard_dir/rc"
			printf '%s\n' "$((PN_NOW_MS - _ard_t0))" > "$_ard_dir/ms"
			unset PN_TOOL_TMP
		else
			(
				PN_TOOL_TMP="$_ard_dir"
				pn_now_ms_set; _w_t0=$PN_NOW_MS
				tool_invoke "$_ard_name" "$_ard_dir/args.json" \
					> "$_ard_dir/result.txt" 2> "$_ard_dir/err.txt"
				_w_rc=$?
				pn_now_ms_set
				printf '%s\n' "$_w_rc" > "$_ard_dir/rc"
				printf '%s\n' "$((PN_NOW_MS - _w_t0))" > "$_ard_dir/ms"
			) &
			_ard_pid=$!
			_ard_pids="${_ard_pids} $_ard_pid"
			printf '%s\t%s\n' "$_ard_pid" "$_ard_dir" >> "$_ard_root/pids"
		fi
	done < "$_ard_plan"

	if [ -n "$_ard_pids" ]; then
		while :; do
			_ard_pending=0
			while IFS="$PN_TAB" read -r _ard_pid _ard_pdir; do
				[ -n "$_ard_pid" ] || continue
				[ -f "$_ard_pdir/rc" ] && continue
				if kill -0 "$_ard_pid" 2>/dev/null; then
					_ard_pending=1
				else
					printf '1\n' > "$_ard_pdir/rc" 2>/dev/null || :
					printf '0\n' > "$_ard_pdir/ms" 2>/dev/null || :
				fi
			done < "$_ard_root/pids"
			[ "$_ard_pending" = 1 ] || break
			if [ "${PN_SIGNAL_USR1:-0}" = 1 ] || [ -f "$PN_TMP/sig.usr1" ]; then
				rm -f "$PN_TMP/sig.usr1" 2>/dev/null || :
				PN_SIGNAL_USR1=0
				if command -v config_reload >/dev/null 2>&1; then
					config_reload >/dev/null 2>&1 || :
				fi
				tui_note "configuration reloaded"
			fi
			if [ "${PN_SIGNAL_USR2:-0}" = 1 ] || [ -f "$PN_TMP/sig.usr2" ]; then
				rm -f "$PN_TMP/sig.usr2" 2>/dev/null || :
				PN_SIGNAL_USR2=0
				command -v pn_event_poll >/dev/null 2>&1 && pn_event_poll force || :
			elif command -v pn_event_poll >/dev/null 2>&1 && command -v pn_poll_due >/dev/null 2>&1 && pn_poll_due; then
				pn_event_poll || :
			fi
			if [ "${PN_PAUSED:-0}" = 1 ]; then
				pn_wait_until_cont
			fi
			[ "${PN_INTERRUPTED:-0}" = 1 ] && break
			sleep 0.05 2>/dev/null || sleep 1
		done
		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			for _ard_pid in $_ard_pids; do
				if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
					pn_kill_tree "$_ard_pid" TERM 2>/dev/null || :
				else
					pn_kill_tree "$_ard_pid" KILL 2>/dev/null || :
				fi
			done
		fi
		for _ard_pid in $_ard_pids; do
			wait "$_ard_pid" 2>/dev/null || :
		done
	fi

	while IFS="$PN_TAB" read -r _ard_i _ard_name _ard_dir; do
		[ -n "$_ard_i" ] || continue
		_ard_rc=1
		[ -f "$_ard_dir/rc" ] && _ard_rc=$(cat "$_ard_dir/rc" 2>/dev/null)
		case "$_ard_rc" in '' | *[!0-9]*) _ard_rc=1 ;; esac
		_ard_ms=0
		[ -f "$_ard_dir/ms" ] && _ard_ms=$(cat "$_ard_dir/ms" 2>/dev/null)
		case "$_ard_ms" in '' | *[!0-9]*) _ard_ms=0 ;; esac
		[ -f "$_ard_dir/result.txt" ] || : > "$_ard_dir/result.txt"
		[ -f "$_ard_dir/err.txt" ] || : > "$_ard_dir/err.txt"
		if [ "$_ard_rc" -ne 0 ] && [ -s "$_ard_dir/err.txt" ]; then
			{ cat "$_ard_dir/result.txt"; printf '\n'; cat "$_ard_dir/err.txt"; } \
				> "$_ard_dir/result2.txt"
			mv "$_ard_dir/result2.txt" "$_ard_dir/result.txt"
		fi
		pn_trunc "$_ard_dir/result.txt" "${PONY_TOOL_RESULT_MAX:-262144}"

		if command -v hook_tool_post >/dev/null 2>&1; then
			hook_tool_post "$_ard_name" "$_ard_rc"
		fi

		_ard_id=$(cat "$_ard_dir/id.txt" 2>/dev/null)
		_renc=$(json_esc < "$_ard_dir/result.txt")
		_tcid=$(printf '%s' "$_ard_id" | json_esc)
		if [ -s "$_ard_dir/attachments.jsonl" ]; then
			_ard_media=$(paste -sd, "$_ard_dir/attachments.jsonl" 2>/dev/null || \
				LC_ALL=C awk 'BEGIN{RS=""} { gsub(/\n/, ",", $0); print $0 }' "$_ard_dir/attachments.jsonl")
			msg_append "{\"role\":\"tool\",\"tool_call_id\":\"$_tcid\",\"content\":\"$_renc\",\"media\":[$_ard_media]}"
		else
			msg_append "{\"role\":\"tool\",\"tool_call_id\":\"$_tcid\",\"content\":\"$_renc\"}"
		fi

		tui_tool_result "$_ard_rc" "$_ard_ms" "$_ard_dir/result.txt"
	done < "$_ard_plan"
}

agent_rollback() {
	head -n "$1" "$PN_TMP/messages.jsonl" > "$PN_TMP/messages.rb" \
		&& mv "$PN_TMP/messages.rb" "$PN_TMP/messages.jsonl"
	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "${PN_SESSION_FILE:-/nonexistent}" ]; then
		head -n "$2" "$PN_SESSION_FILE" > "$PN_TMP/session.rb" \
			&& mv "$PN_TMP/session.rb" "$PN_SESSION_FILE"
	fi
	compact_reset
	msg_count_set
}
