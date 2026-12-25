# goal.sh — session-scoped /goal mode (opencode-style).

goal_note() {
	if command -v tui_event >/dev/null 2>&1; then
		tui_event "[goal] $*"
	elif command -v tui_note >/dev/null 2>&1; then
		tui_note "[goal] $*"
	else
		printf '[goal] %s\n' "$*"
	fi
}

goal_load() {
	PN_GOAL=""
	PN_GOAL_STATUS=""
	PN_GOAL_ROUNDS=0
	PN_GOAL_REASON=""
	PN_GOAL_NEXT=""
	if [ -z "${PN_SESSION_FILE:-}" ] || [ ! -f "$PN_SESSION_FILE" ]; then
		return 0
	fi
	json_bind_first "$PN_SESSION_FILE" \
		PN_GOAL goal s PN_GOAL_STATUS goal_status s \
		PN_GOAL_REASON goal_reason s _gr goal_rounds n
	case "$_gr" in '' | -*) _gr=0 ;; esac
	PN_GOAL_ROUNDS=$_gr
	return 0
}

goal_save() {
	[ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ] || return 0
	_session_meta_set "$PN_SESSION_FILE" \
		goal "${PN_GOAL:-}" \
		goal_status "${PN_GOAL_STATUS:-}" \
		goal_rounds "${PN_GOAL_ROUNDS:-0}" \
		goal_reason "${PN_GOAL_REASON:-}"
	pn_state_save_session
}

goal_show() {
	if [ -z "${PN_GOAL:-}" ]; then
		printf 'goal: none\n'
		return 0
	fi
	printf 'goal: %s\nstatus: %s\nrounds: %s/%s\n' \
		"$PN_GOAL" "${PN_GOAL_STATUS:-—}" "${PN_GOAL_ROUNDS:-0}" \
		"${PONY_GOAL_MAX_ROUNDS:-50}"
	[ -n "${PN_GOAL_REASON:-}" ] && printf 'reason: %s\n' "$PN_GOAL_REASON"
	return 0
}

goal_set() {
	_g_obj=$1
	case "$_g_obj" in
		\"*\" | \'*\')
			_g_obj=${_g_obj#?}
			_g_obj=${_g_obj%?}
			;;
	esac
	_g_obj=$(printf '%s' "$_g_obj" | LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" \
		-f "$PN_AWK/utf8-trunc.awk" -v MAX="${PONY_GOAL_MAX_CHARS:-4000}" 2>/dev/null)
	if [ -z "$_g_obj" ]; then
		pn_warn "goal: empty objective"
		return 1
	fi
	PN_GOAL=$_g_obj
	PN_GOAL_STATUS=active
	PN_GOAL_ROUNDS=0
	PN_GOAL_REASON=""
	PN_GOAL_NEXT=""
	goal_save
	return 0
}

goal_pause() {
	if [ -z "${PN_GOAL:-}" ]; then
		pn_warn "goal: no active goal"
		return 1
	fi
	PN_GOAL_STATUS=paused
	PN_GOAL_REASON="Paused by the user"
	goal_save
	goal_note "paused"
	return 0
}

goal_clear() {
	PN_GOAL=""
	PN_GOAL_STATUS=""
	PN_GOAL_ROUNDS=0
	PN_GOAL_REASON=""
	PN_GOAL_NEXT=""
	goal_save
	goal_note "cleared"
	return 0
}

goal_review() {
	{
		printf 'GOAL:\n%s\n\n<conversation>\n' "$PN_GOAL"
		session_render_file "$PN_TMP/messages.jsonl" 0 "${PONY_GOAL_TOOL_MAX:-8192}"
		printf '</conversation>\n'
	} > "$PN_TMP/goal_judge_prompt.txt"
	_gr_esc=$(json_esc < "$PN_TMP/goal_judge_prompt.txt")
	printf '{"role":"user","content":"%s"}\n' "$_gr_esc" > "$PN_TMP/goal_judge_msgs.jsonl"

	llm_req_env_save
	PN_REQ_MSGS="$PN_TMP/goal_judge_msgs.jsonl"
	PN_REQ_SYS_FILE="${PONY_GOAL_JUDGE_FILE:-$PN_HOME/prompts/goal-judge.md}"
	PN_REQ_TOOLS=""
	PN_REQ_MAX_TOKENS="${PONY_GOAL_JUDGE_MAX_TOKENS:-1024}"
	PN_LIVE=0
	llm_build_request
	llm_stream
	_gr_rc=$?
	llm_req_env_restore
	if [ "$_gr_rc" -ne 0 ] || [ ! -s "$PN_TMP/content.txt" ]; then
		PN_GOAL_STATUS=paused
		PN_GOAL_REASON="reviewer failed"
		PN_GOAL_NEXT=""
		goal_save
		return 1
	fi

	: > "$PN_TMP/goal.verdict"
	: > "$PN_TMP/goal.reason"
	: > "$PN_TMP/goal.next"
	LC_ALL=C awk -f "$PN_AWK/goal-verdict.awk" \
		-v OUT_V="$PN_TMP/goal.verdict" \
		-v OUT_R="$PN_TMP/goal.reason" \
		-v OUT_N="$PN_TMP/goal.next" \
		"$PN_TMP/content.txt" 2>/dev/null
	_gv=$(cat "$PN_TMP/goal.verdict" 2>/dev/null)
	PN_GOAL_REASON=$(cat "$PN_TMP/goal.reason" 2>/dev/null)
	PN_GOAL_NEXT=$(cat "$PN_TMP/goal.next" 2>/dev/null)
	case "$_gv" in
		done)     PN_GOAL_STATUS=achieved ;;
		continue) PN_GOAL_STATUS=active ;;
		blocked)  PN_GOAL_STATUS=blocked ;;
		paused)   PN_GOAL_STATUS=paused ;;
		*)        PN_GOAL_STATUS=blocked ;;
	esac
	goal_save
	return 0
}

# goal_kickoff — enqueue the first goal prompt and set the title from the
# objective when the session is empty.
goal_kickoff() {
	if [ "$(msg_count)" -eq 0 ]; then
		session_set_title "$PN_GOAL"
	fi
	_gk=$(printf '%s\n\n' "$PN_GOAL"; cat "${PONY_GOAL_PROMPT_FILE:-$PN_HOME/prompts/goal.md}" 2>/dev/null)
	agent_user_message "$_gk"
}

goal_resume() {
	if [ -z "${PN_GOAL:-}" ]; then
		pn_warn "goal: no goal to resume"
		return 1
	fi
	if [ "${PN_GOAL_STATUS:-}" = achieved ]; then
		goal_note "already achieved"
		return 0
	fi
	PN_GOAL_STATUS=active
	PN_GOAL_ROUNDS=0
	PN_GOAL_REASON=""
	PN_GOAL_NEXT=""
	goal_save
	if [ "$(msg_count)" -eq 0 ]; then
		goal_kickoff
	else
		agent_user_message "Resume working toward the goal: $PN_GOAL"
	fi
	goal_run
	return $?
}

goal_run() {
	_gmax="${PONY_GOAL_MAX_ROUNDS:-50}"
	case "$_gmax" in '' | *[!0-9]* | 0) _gmax=50 ;; esac
	while [ "${PN_GOAL_STATUS:-}" = active ]; do
		PN_GOAL_ROUNDS=$((PN_GOAL_ROUNDS + 1))
		goal_save
		goal_note "round $PN_GOAL_ROUNDS/$_gmax"
		agent_turn
		_grc=$?
		[ "${PN_EVENT_KILL:-0}" = 1 ] || [ "${PN_EVENT_TERM:-0}" = 1 ] && return 0
		if [ "${PN_LIMIT_REACHED:-0}" = 1 ]; then
			PN_GOAL_STATUS=paused
			PN_GOAL_REASON="turn limit reached"
			goal_save
			goal_note "paused: $PN_GOAL_REASON"
			return 0
		fi
		if [ "${PN_INTERRUPTED:-0}" = 1 ] || [ "$_grc" -eq 130 ]; then
			PN_GOAL_STATUS=paused
			PN_GOAL_REASON="Interrupted"
			goal_save
			PN_INTERRUPTED=0
			return 130
		fi
		if [ "$_grc" -ne 0 ]; then
			PN_GOAL_STATUS=paused
			PN_GOAL_REASON="agent turn failed"
			goal_save
			return "$_grc"
		fi
		goal_review || :
		if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
			PN_GOAL_STATUS=paused
			PN_GOAL_REASON="Interrupted"
			goal_save
			goal_note "paused: interrupted"
			PN_INTERRUPTED=0
			return 130
		fi
		case "${PN_GOAL_STATUS:-}" in
			achieved)
				goal_note "achieved (round $PN_GOAL_ROUNDS): ${PN_GOAL_REASON:-ok}"
				break
				;;
			blocked | paused)
				goal_note "${PN_GOAL_STATUS}: ${PN_GOAL_REASON:-—}"
				break
				;;
		esac
		if [ "${PN_GOAL_STATUS:-}" = active ]; then
			if [ "$PN_GOAL_ROUNDS" -ge "$_gmax" ]; then
				PN_GOAL_STATUS=paused
				PN_GOAL_REASON="max rounds ($_gmax) reached"
				goal_save
				goal_note "paused: $PN_GOAL_REASON"
				break
			fi
			agent_user_message "Goal round $((PN_GOAL_ROUNDS + 1))/$_gmax. Continue working toward the goal: $PN_GOAL
Reviewer reason: ${PN_GOAL_REASON:-—}
Next step: ${PN_GOAL_NEXT:-—}"
		fi
	done
	return 0
}

goal_set_rounds() {
	_gmr=$1
	case "$_gmr" in '' | *[!0-9]* | 0 | 0*)
		pn_warn "goal: invalid rounds: ${_gmr:-<empty>} (expected positive integer)"
		return 1
		;;
	esac
	PONY_GOAL_MAX_ROUNDS=$_gmr
	PN_RT_GOAL_ROUNDS_SET=1
	export PONY_GOAL_MAX_ROUNDS 2>/dev/null || :
	pn_state_save_session
	goal_note "max rounds: $_gmr"
	return 0
}

goal_start() {
	goal_set "$1" || return 1
	goal_kickoff
	goal_run
}

goal_command() {
	_gc_arg=$1
	_gc_lc=$(printf '%s' "$_gc_arg" | tr 'A-Z' 'a-z')
	case "$_gc_arg" in
		'' ) goal_show; return $? ;;
		[0-9]*)
			case "$_gc_arg" in
				*[!0-9]*) ;;
				*) goal_set_rounds "$_gc_arg"; return $? ;;
			esac
			;;
	esac
	case "$_gc_lc" in
		pause)   goal_pause ;;
		resume)  goal_resume ;;
		clear)   goal_clear ;;
		*)       goal_start "$_gc_arg" ;;
	esac
}
