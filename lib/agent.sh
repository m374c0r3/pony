# agent.sh — the agent loop.
#
# turn = user message -> [ LLM call -> tool calls -> tool results ]* until the
# model stops calling tools or a turn limit is reached (PONY_MAX_ITER /
# PONY_MAX_TOOL_CALLS; a number > 0; off = unlimited).
#
# On interrupt (Ctrl-C) or a dead stream, partial assistant/tool messages are
# rolled back to the last completed tool batch (or to turn start), so the
# session stays consistent (a tool_result without its tool_call would corrupt
# Anthropic requests, for example).

# agent_msg_count — set PN_MSG_COUNT without a subshell when session helpers exist.
agent_msg_count() {
	if command -v msg_count_set >/dev/null 2>&1; then
		msg_count_set
	else
		PN_MSG_COUNT=$(msg_count)
	fi
}

# agent_user_message TEXT
agent_user_message() {
	command -v session_ensure_file >/dev/null 2>&1 && session_ensure_file || :
	if [ -n "${PN_SESSION_FILE:-}" ]; then
		agent_msg_count
		if [ "$PN_MSG_COUNT" -eq 0 ]; then
			session_set_title "$1"
		fi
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
	PN_LAST_IN_TOKENS="0"
	PN_LAST_OUT_TOKENS="0"
	_ms=0
	PN_IN_AGENT_TURN=1

	# deferred background completions from earlier work
	bg_collect || :

	# auto-compaction before the turn (may rewrite the history; snapshots are
	# taken after it)
	compact_maybe || :
	if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
		PN_IN_AGENT_TURN=0
		tui_note "interrupted"
		PN_INTERRUPTED=0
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
		PN_ITER=$((PN_ITER + 1))
		pn_debug "iter $PN_ITER"

		# deliver any background results that completed while we were working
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
		# chars/4 estimate: used for max-tokens-in and shown as the counter
		# fallback when the provider omits usage from its stream.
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
		pn_now_ms_set
		_t0=$PN_NOW_MS
		llm_stream
		_stream_rc=$?
		pn_now_ms_set
		_ms=$((PN_NOW_MS - _t0))

		# --- SIGUSR1: stop current generation, reload config, retry generation
		if [ "${PN_EVENT_USR1:-0}" = 1 ]; then
			PN_EVENT_USR1=0
			PN_INTERRUPTED=0
			PN_PAUSED=0
			if command -v config_reload >/dev/null 2>&1; then
				config_reload >/dev/null 2>&1 || :
			fi
			tui_note "configuration reloaded"
			PN_ITER=$((PN_ITER - 1))
			continue
		fi

		# --- interrupted or external input event?
		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			if [ "${PN_EVENT_KILL:-0}" = 1 ]; then
				agent_rollback "$_snap_m" "$_snap_s"
				PN_IN_AGENT_TURN=0
				PN_INTERRUPTED=0
				command -v pn_exit_kill >/dev/null 2>&1 && pn_exit_kill
				return 0
			fi
			if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
				agent_rollback "$_snap_m" "$_snap_s"
				PN_IN_AGENT_TURN=0
				PN_INTERRUPTED=0
				return 0
			fi
			if [ "${PN_INPUT_RECEIVED:-0}" = 1 ]; then
				if [ "${PN_EVENT_MESSAGE:-0}" = 1 ]; then
					# message.created keeps partial assistant text.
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
				tui_note "message received"
				agent_user_message "$_agent_input"
				agent_msg_count; _snap_m=$PN_MSG_COUNT
				_snap_s=$((_snap_m + 1))
				continue
			fi
			agent_rollback "$_snap_m" "$_snap_s"
			PN_IN_AGENT_TURN=0
			tui_note "interrupted"
			PN_EVENT_INT=0
			PN_INTERRUPTED=0
			return 130
		fi

		# --- dead stream?
		if [ "$_stream_rc" -ne 0 ]; then
			PN_IN_AGENT_TURN=0
			tui_note "stream error"
			tui_stream_error
			agent_rollback "$_snap_m" "$_snap_s"
			return 1
		fi

		# token limits: observed usage/finish reason and provider max_tokens.
		# Usage is parsed in pure shell (no awk forks) and also records the
		# real context size for compaction.
		_fin=""
		IFS= read -r _fin < "$PN_TMP/finish.txt" 2>/dev/null || :
		pn_usage_read "$PN_TMP/usage.txt"
		_pt=$PN_USAGE_IN
		_ct=$PN_USAGE_OUT
		if [ "$_pt" -ge 0 ] 2>/dev/null; then
			_ctu=$_ct
			[ "$_ctu" -ge 0 ] 2>/dev/null || _ctu=0
			printf '%s\n' "$((_pt + _ctu))" > "$PN_TMP/context_tokens"
		else
			_pt=""
		fi
		[ "$_ct" -ge 0 ] 2>/dev/null || _ct=""
		[ -n "$_pt" ] && PN_LAST_IN_TOKENS=$_pt
		if [ -n "$_ct" ]; then
			PN_LAST_OUT_TOKENS=$_ct
		else
			# output counter fallback estimate: content + tool-call payloads / 4
			pn_file_size "$PN_TMP/content.txt"; _out_sz=$PN_SIZE
			pn_file_size "$PN_TMP/toolcalls.jsonl"; _tc_sz=$PN_SIZE
			PN_LAST_OUT_TOKENS=$(((_out_sz + _tc_sz + 3) / 4))
		fi
		if [ "$_lim_in" -gt 0 ] && [ -n "$_pt" ] && [ "$_pt" -ge "$_lim_in" ]; then
			PN_MAX_TOKENS_IN_REACHED=1
		fi
		if [ "$_lim_out" -gt 0 ]; then
			case "$_fin" in length | max_tokens) PN_MAX_TOKENS_OUT_REACHED=1 ;; esac
			[ -n "$_ct" ] && [ "$_ct" -ge "$_lim_out" ] && PN_MAX_TOKENS_OUT_REACHED=1
		fi

		if [ -s "$PN_TMP/toolcalls.jsonl" ]; then
			pn_file_lines "$PN_TMP/toolcalls.jsonl"; _nt=$PN_LINES
		else
			_nt=0
		fi

		# --- assistant message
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

		if [ "$_nt" -eq 0 ]; then
			if [ "${PN_MAX_TOKENS_IN_REACHED:-0}" = 1 ]; then
				tui_note "max tokens in (${_lim_in})"
				PN_LIMIT_REACHED=1
			elif [ "${PN_MAX_TOKENS_OUT_REACHED:-0}" = 1 ]; then
				tui_note "max tokens out (${_lim_out})"
				PN_LIMIT_REACHED=1
			fi
			break
		fi

		# --- execute tool calls in parallel (pony runtime commands inline)
		agent_run_tools "$_nt"
		PN_TOOL_CALLS_TOTAL=$((PN_TOOL_CALLS_TOTAL + _nt))

		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			if [ "${PN_EVENT_KILL:-0}" = 1 ]; then
				agent_rollback "$_snap_m" "$_snap_s"
				PN_IN_AGENT_TURN=0
				PN_INTERRUPTED=0
				command -v pn_exit_kill >/dev/null 2>&1 && pn_exit_kill
				return 0
			fi
			if [ "${PN_EVENT_TERM:-0}" = 1 ]; then
				agent_rollback "$_snap_m" "$_snap_s"
				PN_IN_AGENT_TURN=0
				PN_INTERRUPTED=0
				return 0
			fi
			if [ "${PN_INPUT_RECEIVED:-0}" = 1 ] && [ "${PN_EVENT_MESSAGE:-0}" = 1 ]; then
				_agent_input=$PN_INPUT_TEXT
				PN_INPUT_RECEIVED=0
				PN_INPUT_TEXT=""
				PN_INPUT_FROM=""
				PN_EVENT_MESSAGE=0
				PN_INTERRUPTED=0
				tui_note "message received"
				agent_user_message "$_agent_input"
				agent_msg_count; _snap_m=$PN_MSG_COUNT
				_snap_s=$((_snap_m + 1))
				continue
			fi
			PN_IN_AGENT_TURN=0
			tui_note "interrupted"
			agent_rollback "$_snap_m" "$_snap_s"
			PN_EVENT_INT=0
			PN_INTERRUPTED=0
			return 130
		fi

		# batch finished cleanly -> new rollback point
		agent_msg_count; _snap_m=$PN_MSG_COUNT
		_snap_s=$((_snap_m + 1))

		# compaction requested by the model via the pony tool is deferred until
		# the batch is complete so tool results are already in the history
		if [ "${PN_COMPACT_PENDING:-0}" = 1 ]; then
			PN_COMPACT_PENDING=0
			compact_run || :
			if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
				PN_IN_AGENT_TURN=0
				tui_note "interrupted"
				PN_INTERRUPTED=0
				return 130
			fi
			agent_msg_count; _snap_m=$PN_MSG_COUNT
			_snap_s=$((_snap_m + 1))
		fi

		# large tool outputs may have pushed us over the context limit
		compact_maybe || :
		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			PN_IN_AGENT_TURN=0
			tui_note "interrupted"
			PN_INTERRUPTED=0
			return 130
		fi
		agent_msg_count; _snap_m=$PN_MSG_COUNT
		_snap_s=$((_snap_m + 1))

		# per-turn limits, in priority order:
		# max-tokens-in > max-tokens-out > max-tool-calls > max-iter. Stop
		# after the batch so every tool_call has its tool_result.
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
	done

	PN_IN_AGENT_TURN=0
	if pn_is_raw; then
		: # raw provider stream was already printed by llm_sink
	elif pn_is_quiet; then
		if [ -s "$PN_TMP/content.txt" ]; then
			cat "$PN_TMP/content.txt"
			pn_ends_nl "$PN_TMP/content.txt" || printf '\n'
		fi
	else
		tui_turn_stats "$_ms" "$PN_ITER"
	fi
	return 0
}

# agent_run_tools NT — execute the tool calls in $PN_TMP/toolcalls.jsonl in
# parallel. Each call gets its own work dir (args/result/stderr/rc/ms), exposed
# to tool functions as $PN_TOOL_TMP. Results are appended to the conversation
# in the original tool_calls order. The built-in runtime tool `pony` runs in
# the main shell so model/variant/provider/mode/title/reload changes persist
# and do not interrupt the turn; `compact` is queued until the batch finishes.
agent_run_tools() {
	_ard_root="$PN_TMP/agent_calls"
	rm -rf "$_ard_root"
	mkdir -p "$_ard_root" || return 1
	_ard_plan="$_ard_root/plan"
	: > "$_ard_plan"

	# 1. parse all calls up front (so reload inside pony cannot disturb us)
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

	# 2. run tools: ordinary tools in background subshells, `pony` inline
	_ard_pids=""
	: > "$_ard_root/pids"
	while IFS="$PN_TAB" read -r _ard_i _ard_name _ard_dir; do
		[ -n "$_ard_i" ] || continue
		if command -v hook_tool_pre >/dev/null 2>&1; then
			hook_tool_pre "$_ard_name"
		fi
		tui_tool_call "$_ard_name" "$_ard_dir/args.json"
		if [ "$_ard_name" = pony ]; then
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

	# 3. append results in call order (tool_calls and tool results must pair)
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

# agent_rollback MSGS SESSMSGS — truncate state + session after interrupt/error.
agent_rollback() {
	head -n "$1" "$PN_TMP/messages.jsonl" > "$PN_TMP/messages.rb" \
		&& mv "$PN_TMP/messages.rb" "$PN_TMP/messages.jsonl"
	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "${PN_SESSION_FILE:-/nonexistent}" ]; then
		head -n "$2" "$PN_SESSION_FILE" > "$PN_TMP/session.rb" \
			&& mv "$PN_TMP/session.rb" "$PN_SESSION_FILE"
	fi
	compact_reset
}