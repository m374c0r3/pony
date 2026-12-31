COMPACT_SUMMARY_PREFIX='The conversation history before this point was compacted into the following summary:

<summary>
'
COMPACT_SUMMARY_SUFFIX='
</summary>'

compact_output_allowed() {
	if command -v pn_is_quiet >/dev/null 2>&1 && pn_is_quiet; then return 1; fi
	if command -v pn_is_raw >/dev/null 2>&1 && pn_is_raw; then return 1; fi
	return 0
}

compact_header() {
	compact_output_allowed || return 0
	printf '\n%sCompaction%s\n' "${PN_C_BOLD:-}" "${PN_C_RESET:-}"
}

compact_reset() {
	PN_CONTEXT_TOKENS=0
	printf '0\n' > "$PN_CACHE/context_tokens" 2>/dev/null || :
}

compact_estimate_file() {
	LC_ALL=C awk '{ s += length($0) + 1 } END { printf "%d", int((s + 3) / 4) }' "$1" 2>/dev/null || printf '0'
}

compact_ctx_limit() {
	printf '%s' "${PN_MODEL_CTX:-${PONY_MODEL_CONTEXT:-0}}"
}

compact_context_estimate() {
	_ce=$(compact_estimate_file "$PN_CACHE/messages.jsonl")
	_cu=$(cat "$PN_CACHE/context_tokens" 2>/dev/null || printf '0')
	case "$_cu" in '' | *[!0-9]*) _cu=0 ;; esac
	[ "$_cu" -gt "$_ce" ] 2>/dev/null && _ce=$_cu
	printf '%s' "$_ce"
}

compact_maybe() {
	case "${PONY_COMPACT:-auto}" in
		off | never | no | 0 | false) return 1 ;;
	esac
	_ctx=$(compact_ctx_limit)
	[ "${_ctx:-0}" -gt 0 ] 2>/dev/null || return 1
	_res="${PONY_COMPACT_RESERVE:-16384}"
	[ "$_res" -gt $((_ctx / 2)) ] && _res=$((_ctx / 2))
	_thr=$((_ctx - _res))
	_est=$(compact_context_estimate)
	[ "$_est" -gt "$_thr" ] || return 1
	pn_debug "compact triggered: est=$_est threshold=$_thr ctx=$_ctx"
	compact_run
}

compact_run() {
	_c_est=$(compact_context_estimate)
	_c_n=$(msg_count)
	_c_keep="${PONY_COMPACT_KEEP_TOKENS:-20000}"
	_c_cut=$(LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/compact-cut.awk" \
		-v KEEP_TOKENS="$_c_keep" "$PN_CACHE/messages.jsonl" 2>/dev/null)
	case "$_c_cut" in '' | *[!0-9]*) _c_cut=0 ;; esac
	compact_header
	if [ "$_c_cut" -lt 1 ] || [ "$_c_cut" -ge "$_c_n" ]; then
		tui_note "Nothing to compact yet"
		return 1
	fi

	tui_note "compacting session (~${_c_est} tokens, ${_c_cut}/${_c_n} msgs)..."

	session_render_file "$PN_CACHE/messages.jsonl" 0 \
		"${PONY_COMPACT_TOOL_MAX:-16384}" "$_c_cut" > "$PN_CACHE/compact_transcript.txt"

	{
		printf '<conversation>\n'
		cat "$PN_CACHE/compact_transcript.txt"
		printf '</conversation>\n\n'
		cat "$PN_HOME/prompts/compact-create.md"
		printf '\n'
	} > "$PN_CACHE/compact_prompt.txt"
	_c_esc=$(json_esc < "$PN_CACHE/compact_prompt.txt")
	printf '{"role":"user","content":"%s"}\n' "$_c_esc" > "$PN_CACHE/compact_msgs.jsonl"

	llm_req_env_save
	PN_REQ_MSGS="$PN_CACHE/compact_msgs.jsonl"
	PN_REQ_SYS_FILE="$PN_HOME/prompts/compact-system.md"
	PN_REQ_TOOLS=""
	PN_REQ_MAX_TOKENS="${PONY_COMPACT_MAX_TOKENS:-8192}"
	llm_build_request
	llm_stream
	_c_rc=$?
	llm_req_env_restore
	if compact_output_allowed && [ -s "$PN_CACHE/content.txt" ] && ! pn_ends_nl "$PN_CACHE/content.txt"; then
		printf '\n'
	fi
	if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
		[ "${PN_IN_AGENT_TURN:-0}" = 1 ] || PN_INTERRUPTED=0
		return 1
	fi
	if [ "$_c_rc" -ne 0 ] || [ ! -s "$PN_CACHE/content.txt" ]; then
		tui_note "Compaction failed"
		return 1
	fi
	_c_fin=$(cat "$PN_CACHE/finish.txt" 2>/dev/null)
	case "$_c_fin" in
		length | max_tokens)
			tui_note "Compaction summary reached the output token limit"
			return 1
			;;
		"")
			tui_note "Compaction failed (missing finish)"
			return 1
			;;
	esac

	{
		printf '%s' "$COMPACT_SUMMARY_PREFIX"
		cat "$PN_CACHE/content.txt"
		printf '%s\n' "$COMPACT_SUMMARY_SUFFIX"
	} > "$PN_CACHE/compact_summary_msg.txt"
	_c_sesc=$(json_esc < "$PN_CACHE/compact_summary_msg.txt")
	{
		printf '{"role":"user","content":"%s"}\n' "$_c_sesc"
		tail -n +"$((_c_cut + 1))" "$PN_CACHE/messages.jsonl"
	} > "$PN_CACHE/messages.new"
	mv "$PN_CACHE/messages.new" "$PN_CACHE/messages.jsonl"

	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "${PN_SESSION_FILE:-/nonexistent}" ]; then
		head -1 "$PN_SESSION_FILE" > "$PN_CACHE/session.new"
		cat "$PN_CACHE/messages.jsonl" >> "$PN_CACHE/session.new"
		mv "$PN_CACHE/session.new" "$PN_SESSION_FILE"
	fi

	_c_new_est=$(compact_estimate_file "$PN_CACHE/messages.jsonl")
	PN_CONTEXT_TOKENS=$_c_new_est
	printf '%s\n' "$PN_CONTEXT_TOKENS" > "$PN_CACHE/context_tokens"
	msg_count_set
	pn_state_save_session
	return 0
}
