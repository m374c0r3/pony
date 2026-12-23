# compact.sh — context compaction (pi/opencode-style).
#
# When the estimated context size approaches the model's context window (the
# ctx limit registered with model_register), the older part of the
# conversation is replaced by a structured summary produced by the model
# itself. The recent tail (~PONY_COMPACT_KEEP_TOKENS) is kept verbatim.
#
# The summary is stored as a normal user message wrapped in <summary> tags
# (same convention as pi), so sessions remain plain OpenAI-shaped JSONL and
# survive compaction/resume.
#
# State: $PN_TMP/context_tokens holds the last known context size (tokens)
# from provider usage, or an estimate after compaction/reset.

COMPACT_SUMMARY_PREFIX='The conversation history before this point was compacted into the following summary:

<summary>
'
COMPACT_SUMMARY_SUFFIX='
</summary>'

# compact_output_allowed — true unless quiet/raw mode suppresses UI notes.
compact_output_allowed() {
	if command -v pn_is_quiet >/dev/null 2>&1 && pn_is_quiet; then return 1; fi
	if command -v pn_is_raw >/dev/null 2>&1 && pn_is_raw; then return 1; fi
	return 0
}

# compact_header — opencode-style "Compaction" heading (only once per call).
compact_header() {
	compact_output_allowed || return 0
	printf '\n%sCompaction%s\n' "${PN_C_BOLD:-}" "${PN_C_RESET:-}"
}

# compact_reset — forget the recorded context size (new/resumed session, clear).
compact_reset() {
	printf '0\n' > "$PN_TMP/context_tokens" 2>/dev/null || :
}

# compact_record_usage — update context size from the last response usage.
compact_record_usage() {
	[ -s "$PN_TMP/usage.txt" ] || return 0
	_pt=$(json_get_num prompt_tokens "$PN_TMP/usage.txt")
	case "$_pt" in '' | -*) _pt=$(json_get_num input_tokens "$PN_TMP/usage.txt") ;; esac
	[ "${_pt:--1}" -ge 0 ] 2>/dev/null || return 0
	_ct=$(json_get_num completion_tokens "$PN_TMP/usage.txt")
	case "$_ct" in '' | -*) _ct=$(json_get_num output_tokens "$PN_TMP/usage.txt") ;; esac
	[ "${_ct:--1}" -ge 0 ] 2>/dev/null || _ct=0
	printf '%s\n' "$((_pt + _ct))" > "$PN_TMP/context_tokens"
}

# compact_estimate_file FILE — chars/4 token estimate for a messages JSONL.
compact_estimate_file() {
	LC_ALL=C awk '{ s += length($0) + 1 } END { printf "%d", int((s + 3) / 4) }' "$1" 2>/dev/null || printf '0'
}

# compact_ctx_limit — context window (tokens) for the current model, 0 = unknown.
compact_ctx_limit() {
	printf '%s' "${PN_MODEL_CTX:-${PONY_MODEL_CONTEXT:-0}}"
}

# compact_context_estimate — max(provider usage, chars/4 of messages).
compact_context_estimate() {
	_ce=$(compact_estimate_file "$PN_TMP/messages.jsonl")
	_cu=$(cat "$PN_TMP/context_tokens" 2>/dev/null || printf '0')
	case "$_cu" in '' | *[!0-9]*) _cu=0 ;; esac
	[ "$_cu" -gt "$_ce" ] 2>/dev/null && _ce=$_cu
	printf '%s' "$_ce"
}

# compact_maybe — auto-compact when over threshold. Returns 0 if compacted.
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

# compact_run — summarize messages 1..CUT, replace them with the summary.
# Returns 0 when compaction was applied, 1 otherwise.
compact_run() {
	_c_est=$(compact_context_estimate)
	_c_n=$(msg_count)
	_c_keep="${PONY_COMPACT_KEEP_TOKENS:-20000}"
	_c_cut=$(LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/compact-cut.awk" \
		-v KEEP_TOKENS="$_c_keep" "$PN_TMP/messages.jsonl" 2>/dev/null)
	case "$_c_cut" in '' | *[!0-9]*) _c_cut=0 ;; esac
	compact_header
	if [ "$_c_cut" -lt 1 ] || [ "$_c_cut" -ge "$_c_n" ]; then
		tui_note "Nothing to compact yet"
		return 1
	fi

	tui_note "compacting session (~${_c_est} tokens, ${_c_cut}/${_c_n} msgs)..."

	# transcript of the messages being summarized
	session_render_file "$PN_TMP/messages.jsonl" 0 \
		"${PONY_COMPACT_TOOL_MAX:-16384}" "$_c_cut" > "$PN_TMP/compact_transcript.txt"

	# prompt: <conversation>...</conversation> + instructions (pi format)
	{
		printf '<conversation>\n'
		cat "$PN_TMP/compact_transcript.txt"
		printf '</conversation>\n\n'
		cat "$PN_HOME/prompts/compact-create.md"
		printf '\n'
	} > "$PN_TMP/compact_prompt.txt"
	_c_esc=$(json_esc < "$PN_TMP/compact_prompt.txt")
	printf '{"role":"user","content":"%s"}\n' "$_c_esc" > "$PN_TMP/compact_msgs.jsonl"

	# one-off summarization call: same provider/model, no tools. Deltas are
	# streamed live to the screen exactly like a normal assistant response
	# (PN_LIVE is inherited: 0 in quiet/raw mode, live otherwise).
	(
		PN_REQ_MSGS="$PN_TMP/compact_msgs.jsonl"
		PN_REQ_SYS_FILE="$PN_HOME/prompts/compact-system.md"
		PN_REQ_TOOLS=""
		PN_REQ_MAX_TOKENS="${PONY_COMPACT_MAX_TOKENS:-8192}"
		llm_build_request
		llm_stream
	)
	_c_rc=$?
	if compact_output_allowed && [ -s "$PN_TMP/content.txt" ] && ! pn_ends_nl "$PN_TMP/content.txt"; then
		printf '\n'
	fi
	if [ "${PN_INTERRUPTED:-0}" = 1 ]; then
		# inside a turn the caller inspects PN_INTERRUPTED to abort it;
		# standalone compaction clears the flag so later commands still work
		[ "${PN_IN_AGENT_TURN:-0}" = 1 ] || PN_INTERRUPTED=0
		return 1
	fi
	if [ "$_c_rc" -ne 0 ] || [ ! -s "$PN_TMP/content.txt" ]; then
		tui_note "Compaction failed"
		return 1
	fi
	_c_fin=$(cat "$PN_TMP/finish.txt" 2>/dev/null)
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

	# summary message + kept tail
	{
		printf '%s' "$COMPACT_SUMMARY_PREFIX"
		cat "$PN_TMP/content.txt"
		printf '%s\n' "$COMPACT_SUMMARY_SUFFIX"
	} > "$PN_TMP/compact_summary_msg.txt"
	_c_sesc=$(json_esc < "$PN_TMP/compact_summary_msg.txt")
	{
		printf '{"role":"user","content":"%s"}\n' "$_c_sesc"
		tail -n +"$((_c_cut + 1))" "$PN_TMP/messages.jsonl"
	} > "$PN_TMP/messages.new"
	mv "$PN_TMP/messages.new" "$PN_TMP/messages.jsonl"

	# rewrite the session file: header + new message list
	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "${PN_SESSION_FILE:-/nonexistent}" ]; then
		head -1 "$PN_SESSION_FILE" > "$PN_TMP/session.new"
		cat "$PN_TMP/messages.jsonl" >> "$PN_TMP/session.new"
		mv "$PN_TMP/session.new" "$PN_SESSION_FILE"
	fi

	_c_new_est=$(compact_estimate_file "$PN_TMP/messages.jsonl")
	printf '%s\n' "$_c_new_est" > "$PN_TMP/context_tokens"
	return 0
}
