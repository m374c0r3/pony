# goal.sh — session-scoped /goal mode (opencode-style).
#
# A goal is an objective stored in the session header (meta.goal,
# meta.goal_status, meta.goal_rounds, meta.goal_reason), so it survives
# resume and export/import. The agent works in rounds; after each round a
# reviewer call (same model, no tools, prompts/goal-judge.md) returns
# done | continue | blocked | paused. continue starts another round with the
# reviewer's next step until done, blocked, paused, Ctrl-C, a turn limit,
# or PONY_GOAL_MAX_ROUNDS is reached.

goal_load() {
	PN_GOAL=""
	PN_GOAL_STATUS=""
	PN_GOAL_ROUNDS=0
	PN_GOAL_REASON=""
	PN_GOAL_NEXT=""
	if [ -z "${PN_SESSION_FILE:-}" ] || [ ! -f "$PN_SESSION_FILE" ]; then
		return 0
	fi
	_hdr=$(head -n 1 "$PN_SESSION_FILE" 2>/dev/null)
	PN_GOAL=$(printf '%s' "$_hdr" | json_get goal)
	PN_GOAL_STATUS=$(printf '%s' "$_hdr" | json_get goal_status)
	PN_GOAL_REASON=$(printf '%s' "$_hdr" | json_get goal_reason)
	_gr=$(printf '%s' "$_hdr" | json_get_num goal_rounds)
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
}

# goal_show — print the current goal state.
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

# goal_set OBJECTIVE — store a new active goal (replaces the old one).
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
	tui_note "goal paused"
	return 0
}

goal_clear() {
	PN_GOAL=""
	PN_GOAL_STATUS=""
	PN_GOAL_ROUNDS=0
	PN_GOAL_REASON=""
	PN_GOAL_NEXT=""
	goal_save
	tui_note "goal cleared"
	return 0
}

# goal_review — ask the model to judge progress; fills PN_GOAL_STATUS,
# PN_GOAL_REASON, PN_GOAL_NEXT and saves them.
goal_review() {
	{
		printf 'GOAL:\n%s\n\n<conversation>\n' "$PN_GOAL"
		session_render_file "$PN_TMP/messages.jsonl" 0 "${PONY_GOAL_TOOL_MAX:-8192}"
		printf '</conversation>\n'
	} > "$PN_TMP/goal_judge_prompt.txt"
	_gr_esc=$(json_esc < "$PN_TMP/goal_judge_prompt.txt")
	printf '{"role":"user","content":"%s"}\n' "$_gr_esc" > "$PN_TMP/goal_judge_msgs.jsonl"

	(
		PN_REQ_MSGS="$PN_TMP/goal_judge_msgs.jsonl"
		PN_REQ_SYS_FILE="${PONY_GOAL_JUDGE_FILE:-$PN_HOME/prompts/goal-judge.md}"
		PN_REQ_TOOLS=""
		PN_REQ_MAX_TOKENS="${PONY_GOAL_JUDGE_MAX_TOKENS:-1024}"
		PN_LIVE=0
		llm_build_request
		llm_stream
	)
	_gr_rc=$?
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

# goal_resume — resume a paused/blocked goal with a fresh round budget.
goal_resume() {
	if [ -z "${PN_GOAL:-}" ]; then
		pn_warn "goal: no goal to resume"
		return 1
	fi
	if [ "${PN_GOAL_STATUS:-}" = achieved ]; then
		tui_note "goal already achieved"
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

# goal_run — run agent rounds and reviewer checks until the goal settles.
goal_run() {
	_gmax="${PONY_GOAL_MAX_ROUNDS:-50}"
	case "$_gmax" in '' | *[!0-9]* | 0) _gmax=50 ;; esac
	while [ "${PN_GOAL_STATUS:-}" = active ]; do
		PN_GOAL_ROUNDS=$((PN_GOAL_ROUNDS + 1))
		goal_save
		tui_note "goal round $PN_GOAL_ROUNDS/$_gmax"
		agent_turn
		_grc=$?
		[ "${PN_EVENT_KILL:-0}" = 1 ] || [ "${PN_EVENT_TERM:-0}" = 1 ] && return 0
		if [ "${PN_LIMIT_REACHED:-0}" = 1 ]; then
			PN_GOAL_STATUS=paused
			PN_GOAL_REASON="turn limit reached"
			goal_save
			tui_note "goal paused: $PN_GOAL_REASON"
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
			tui_note "goal paused: interrupted"
			PN_INTERRUPTED=0
			return 130
		fi
		case "${PN_GOAL_STATUS:-}" in
			achieved)
				tui_note "goal achieved (round $PN_GOAL_ROUNDS): ${PN_GOAL_REASON:-ok}"
				break
				;;
			blocked | paused)
				tui_note "goal ${PN_GOAL_STATUS}: ${PN_GOAL_REASON:-—}"
				break
				;;
		esac
		if [ "${PN_GOAL_STATUS:-}" = active ]; then
			if [ "$PN_GOAL_ROUNDS" -ge "$_gmax" ]; then
				PN_GOAL_STATUS=paused
				PN_GOAL_REASON="max rounds ($_gmax) reached"
				goal_save
				tui_note "goal paused: $PN_GOAL_REASON"
				break
			fi
			agent_user_message "Goal round $((PN_GOAL_ROUNDS + 1))/$_gmax. Continue working toward the goal: $PN_GOAL
Reviewer reason: ${PN_GOAL_REASON:-—}
Next step: ${PN_GOAL_NEXT:-—}"
		fi
	done
	return 0
}

# goal_start OBJECTIVE — set a goal, send the kickoff prompt and run rounds.
goal_start() {
	goal_set "$1" || return 1
	goal_kickoff
	goal_run
}

# goal_command ARG — TUI /goal dispatcher (show | pause | resume | clear).
goal_command() {
	_gc_arg=$1
	_gc_lc=$(printf '%s' "$_gc_arg" | tr 'A-Z' 'a-z')
	case "$_gc_lc" in
		"")      goal_show ;;
		pause)   goal_pause ;;
		resume)  goal_resume ;;
		clear)   goal_clear ;;
		*)       goal_start "$_gc_arg" ;;
	esac
}
