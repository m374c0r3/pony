# session.sh — JSONL session persistence (pi-style).

# session_pid_unregister / session_pid_register — track the running pony
# process for a session so session_interrupt can signal it.
session_pid_unregister() {
	if [ -n "${PN_PID_FILE:-}" ] && [ -f "$PN_PID_FILE" ]; then
		_pu_pid=""
		IFS= read -r _pu_pid < "$PN_PID_FILE" 2>/dev/null || :
		[ "$_pu_pid" = "$$" ] && rm -f "$PN_PID_FILE" 2>/dev/null || :
	fi
	PN_PID_FILE=""
}

session_pid_register() {
	[ -n "${PN_SESSION_FILE:-}" ] || { session_pid_unregister; return 0; }
	_preg_file="$PN_SESSION_FILE.pid"
	if [ "${PN_PID_FILE:-}" = "$_preg_file" ] && [ -f "$_preg_file" ]; then
		_preg_pid=""
		IFS= read -r _preg_pid < "$_preg_file" 2>/dev/null || :
		[ "$_preg_pid" = "$$" ] && return 0
	fi
	session_pid_unregister
	PN_PID_FILE=$_preg_file
	pn_umask_enter
	if ! printf '%s\n' "$$" > "$PN_PID_FILE" 2>/dev/null; then
		PN_PID_FILE=""
	fi
	pn_umask_leave
	return 0
}

# session_pid_is_pony PID — true when PID still looks like a pony process.
# Prevents a stale .pid file (reused PID) from signaling an unrelated process.
session_pid_is_pony() {
	_spip_pid=$1
	case "$_spip_pid" in '' | *[!0-9]*) return 1 ;; esac
	if [ -r "/proc/$_spip_pid/cmdline" ]; then
		_spip_cmd=$(tr '\000' ' ' < "/proc/$_spip_pid/cmdline" 2>/dev/null)
		case "$_spip_cmd" in
			*pony*) return 0 ;;
			*) return 1 ;;
		esac
	fi
	if command -v ps >/dev/null 2>&1; then
		_spip_cmd=$(ps -p "$_spip_pid" -o args= 2>/dev/null | tr '\n' ' ')
		case "$_spip_cmd" in
			*pony*) return 0 ;;
		esac
	fi
	return 1
}

session_init() {
	[ -d "$PONY_SESSIONS_DIR" ] && return 0
	pn_umask_enter
	if ! mkdir -p "$PONY_SESSIONS_DIR" 2>/dev/null; then
		pn_umask_leave
		pn_die "cannot create sessions dir: $PONY_SESSIONS_DIR"
	fi
	pn_umask_leave
	return 0
}

session_state_set_path() {
	PN_STATE_FILE=""
	[ -n "${PN_SESSION_FILE:-}" ] || return 0
	pn_state_path_for "$PN_SESSION_FILE"
	PN_STATE_FILE=$PN_STATE_PATH
	return 0
}

session_alloc_name() {
	_san_try=0
	while :; do
		_san_id=$(pn_rand_id)
		if [ ! -e "$PONY_SESSIONS_DIR/$_san_id.output.jsonl" ]; then
			PN_SESSION_NAME=$_san_id
			PN_SESSION_FILE="$PONY_SESSIONS_DIR/$PN_SESSION_NAME.output.jsonl"
			return 0
		fi
		_san_try=$((_san_try + 1))
		if [ "$_san_try" -ge 100 ]; then
			# deterministic fallback, still 6 chars [a-z0-9]
			_san_id=$(LC_ALL=C awk -v seed="$(date +%s)$$$_san_try" 'BEGIN {
				srand(seed + 0)
				ch = "0123456789abcdefghijklmnopqrstuvwxyz"
				out = ""
				for (i = 0; i < 6; i++) out = out substr(ch, int(rand() * 36) + 1, 1)
				printf "%s", out
			}')
			if [ ! -e "$PONY_SESSIONS_DIR/$_san_id.output.jsonl" ]; then
				PN_SESSION_NAME=$_san_id
				PN_SESSION_FILE="$PONY_SESSIONS_DIR/$PN_SESSION_NAME.output.jsonl"
				return 0
			fi
			_san_try=0
		fi
	done
}

# _session_write_header TITLE — write a fresh session header privately.
_session_write_header() {
	json_esc_str "$PONY_MODEL"; _m=$PN_JSON_ESC
	json_esc_str "$PONY_PROVIDER"; _p=$PN_JSON_ESC
	json_esc_str "$PWD"; _c=$PN_JSON_ESC
	json_esc_str "${PONY_VARIANT:-(none)}"; _v=$PN_JSON_ESC
	json_esc_str "${1:-}"; _t=$PN_JSON_ESC
	[ -n "${PN_SESSION_CREATED:-}" ] || PN_SESSION_CREATED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
	pn_umask_enter
	printf '{"type":"meta","version":1,"model":"%s","provider":"%s","cwd":"%s","created":"%s","title":"%s","variant":"%s"}\n' \
		"$_m" "$_p" "$_c" "$PN_SESSION_CREATED" "$_t" "$_v" > "$PN_SESSION_FILE" 2>/dev/null
	_swh_rc=$?
	pn_umask_leave
	return "$_swh_rc"
}

# session_ensure_file — create the session header when the file is missing
# (new sessions call it immediately; other callers repair a missing file).
session_ensure_file() {
	[ -n "${PN_SESSION_FILE:-}" ] || return 0
	[ -f "$PN_SESSION_FILE" ] && return 0
	_session_write_header ""
}

session_new() {
	session_init
	command -v config_prepare_new_session >/dev/null 2>&1 && config_prepare_new_session || :
	session_alloc_name
	PN_SESSION_TITLE_SET=0
	PN_AGENTS_EXTRA_FILES=""
	[ -n "${PN_TMP:-}" ] && : > "$PN_TMP/agents.extra" 2>/dev/null || :
	PONY_TITLE=""
	session_ensure_file || pn_die "cannot create session file: $PN_SESSION_FILE"
	session_state_set_path
	: > "$PN_TMP/messages.jsonl"
	compact_reset
	PN_LAST_IN_TOKENS=0
	PN_LAST_OUT_TOKENS=0
	PN_ITER=0
	PN_TOOL_CALLS_TOTAL=0
	PN_MSG_COUNT=0
	PN_GOAL=""
	PN_GOAL_STATUS=""
	PN_GOAL_ROUNDS=0
	PN_GOAL_REASON=""
	PN_GOAL_NEXT=""
	pn_state_status idle
	PN_INPUT_LAST_PATH="${PN_SESSION_FILE%.output.jsonl}.input.jsonl"
	PN_INPUT_NEXT_POLL_MS=0
	PN_INPUT_OFFSET=0
	PN_INPUT_META=""
	PN_INPUT_SIG=""
	pn_input_state_mirror
	: > "$PN_TMP/todos.json" 2>/dev/null || :
	session_pid_register
	pn_export_pony_env
	command -v pn_input_init >/dev/null 2>&1 && pn_input_init
	pn_state_save_session
	pn_debug "session new: $PN_SESSION_FILE"
}

# _session_meta_set FILE KEY VALUE [KEY VALUE ...] — atomically replace/add
# one or more fields in the session header (line 1). Other lines are preserved
# verbatim. All values are applied in a single rewrite.
_session_meta_set() {
	_msm_file=$1
	shift
	[ -n "$_msm_file" ] && [ -f "$_msm_file" ] || return 1
	[ "$#" -ge 2 ] || return 1
	_msm_dir=$(mktemp -d "${PN_TMP:-/tmp}/meta.XXXXXX" 2>/dev/null) || return 1
	_msm_out=$(mktemp "${_msm_file}.meta.XXXXXX" 2>/dev/null) || {
		rm -rf "$_msm_dir" 2>/dev/null
		return 1
	}
	: > "$_msm_dir/manifest" || {
		rm -rf "$_msm_dir" "$_msm_out" 2>/dev/null
		return 1
	}
	_msm_i=0
	while [ "$#" -ge 2 ]; do
		_msm_i=$((_msm_i + 1))
		if ! printf '%s' "$2" > "$_msm_dir/v$_msm_i" ||
			! printf '%s\t%s\n' "$1" "$_msm_dir/v$_msm_i" >> "$_msm_dir/manifest"; then
			rm -rf "$_msm_dir" "$_msm_out" 2>/dev/null
			return 1
		fi
		shift 2
	done
	(
		umask 077
		{
			head -n 1 "$_msm_file" | LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" \
				-f "$PN_AWK/session-meta.awk" \
				-v MANIFEST="$_msm_dir/manifest" &&
				tail -n +2 "$_msm_file"
		} > "$_msm_out" && mv "$_msm_out" "$_msm_file"
	) 2>/dev/null
	_msm_rc=$?
	[ "$_msm_rc" -eq 0 ] || rm -f "$_msm_out" 2>/dev/null
	rm -rf "$_msm_dir" 2>/dev/null
	return "$_msm_rc"
}

# _session_meta_set_file FILE KEY VALUE — single-field wrapper.
_session_meta_set_file() {
	_session_meta_set "$1" "$2" "$3"
}

session_meta_set() {
	_session_meta_set_file "${PN_SESSION_FILE:-}" "$1" "$2"
}

session_sync_runtime_meta() {
	[ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ] || return 0
	json_bind_first "$PN_SESSION_FILE" _ssm_model model s _ssm_prov provider s _ssm_var variant s
	_ssm_wantv=${PONY_VARIANT:-(none)}
	[ "$_ssm_model" = "$PONY_MODEL" ] && [ "$_ssm_prov" = "$PONY_PROVIDER" ] && \
		[ "$_ssm_var" = "$_ssm_wantv" ] && return 0
	_session_meta_set "$PN_SESSION_FILE" \
		model "$PONY_MODEL" provider "$PONY_PROVIDER" variant "$_ssm_wantv" 2>/dev/null || :
}

# session_render_file FILE [MAXCHAR] [MAXTOOL] [CUT] — render a messages JSONL
# file via transcript.awk (shared by resume view, refresh/follow, goal
# reviewer and compaction). MAXCHAR=0 means full message text; CUT limits to
# the first CUT messages.
session_render_file() {
	_srf_file=$1
	_srf_mc=${2:-${PONY_RESUME_MSG_MAX:-400}}
	_srf_mt=${3:-${PONY_RESUME_TOOL_MAX:-400}}
	_srf_cut=${4:-}
	if [ -n "$_srf_cut" ]; then
		LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/transcript.awk" \
			-v CUT="$_srf_cut" -v MAXCHAR="$_srf_mc" -v MAXTOOL="$_srf_mt" "$_srf_file"
	else
		LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/transcript.awk" \
			-v MAXCHAR="$_srf_mc" -v MAXTOOL="$_srf_mt" "$_srf_file"
	fi
}

_session_title_refresh() {
	if [ "$#" -ge 1 ]; then
		PONY_TITLE=$1
	else
		PONY_TITLE=""
		if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ]; then
			json_bind_first "$PN_SESSION_FILE" PONY_TITLE title s
		fi
	fi
	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ]; then
		if [ -z "$PONY_TITLE" ]; then
			PONY_TITLE=$(session_preview "$PN_SESSION_FILE" 2>/dev/null)
			[ "$PONY_TITLE" = "—" ] && PONY_TITLE=""
		fi
	fi
	pn_export_pony_env
}

# session_set_title TEXT — save a short title into meta of a NEW session
# (only when it was created by this process and still has no title). Old
# session files without a title field are never rewritten; their preview is
# derived from the first user message at list time.
session_set_title() {
	[ "${PN_SESSION_TITLE_SET:-1}" = 0 ] || return 0
	[ -n "${PN_SESSION_FILE:-}" ] || return 0
	session_ensure_file || return 0
	[ -f "$PN_SESSION_FILE" ] || return 0
	_st_max="${PONY_SESSION_TITLE_MAX:-120}"
	if [ "${#1}" -le "$_st_max" ]; then
		_st_title=$1
	else
		_st_title=$(printf '%s' "$1" | LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" \
			-f "$PN_AWK/utf8-trunc.awk" -v MAX="$_st_max" 2>/dev/null)
	fi
	if [ -n "${PN_SESSION_CREATED:-}" ] && [ "${PN_MSG_COUNT:-0}" -eq 0 ]; then
		_session_write_header "$_st_title" || return 0
	elif ! session_meta_set title "$_st_title"; then
		return 0
	fi
	PN_SESSION_TITLE_SET=1
	PONY_TITLE=$_st_title
	pn_export_pony_env
	pn_state_save_session
}

# session_rename [TITLE] — change the current session title (even for old
# sessions and after compaction). Empty/missing TITLE resets the title to the
# automatic one derived from the first user message.
session_rename() {
	if [ -z "${PN_SESSION_FILE:-}" ]; then
		pn_warn "rename: no active session"
		return 1
	fi
	session_ensure_file || {
		pn_warn "rename: cannot create session header"
		return 1
	}
	if [ ! -f "$PN_SESSION_FILE" ]; then
		pn_warn "rename: no active session"
		return 1
	fi
	_rs_new=$1
	if [ -n "$_rs_new" ] && [ "${#_rs_new}" -gt "${PONY_SESSION_TITLE_MAX:-120}" ]; then
		_rs_new=$(printf '%s' "$_rs_new" | LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" \
			-f "$PN_AWK/utf8-trunc.awk" -v MAX="${PONY_SESSION_TITLE_MAX:-120}" 2>/dev/null)
	fi
	session_meta_set title "$_rs_new" || return 1
	PN_SESSION_TITLE_SET=1
	_session_title_refresh
	pn_state_save_session
	return 0
}

# session_print_recent [N] — print the last N messages of the active session
# in readable form (resume context). Uses PONY_RESUME_TAIL by default;
# 0 disables. Suppressed in quiet mode.
session_print_recent() {
	pn_is_quiet && return 0
	_spr_n=${1:-${PONY_RESUME_TAIL:-6}}
	case "$_spr_n" in '' | *[!0-9]*) _spr_n=6 ;; esac
	[ "$_spr_n" -gt 0 ] || return 0
	[ -f "${PN_TMP:-}/messages.jsonl" ] && [ -s "$PN_TMP/messages.jsonl" ] || return 0
	_spr_total=$(msg_count)
	_spr_shown=$_spr_n
	[ "$_spr_total" -lt "$_spr_shown" ] && _spr_shown=$_spr_total
	printf '\n--- session %s: last %s of %s messages ---\n' \
		"${PN_SESSION_NAME:-?}" "$_spr_shown" "$_spr_total"
	tail -n "$_spr_n" "$PN_TMP/messages.jsonl" > "$PN_TMP/recent.jsonl"
	session_render_file "$PN_TMP/recent.jsonl"
	printf '%s\n' '--- end of recent history ---'
	return 0
}

# _session_refresh_note MSG — emit a refresh marker without extra blank lines
# or indentation (uses tui_marker when the TUI is loaded).
_session_refresh_note() {
	if command -v tui_marker >/dev/null 2>&1; then
		tui_marker "$1"
	else
		printf '%s\n' "$1"
	fi
}

session_refresh() {
	if [ -z "${PN_SESSION_FILE:-}" ]; then
		pn_warn "refresh: no active session file"
		return 1
	fi
	session_ensure_file || return 1
	if [ ! -f "$PN_SESSION_FILE" ]; then
		pn_warn "refresh: no active session file"
		return 1
	fi
	_sr_before=$(msg_count)
	tail -n +2 "$PN_SESSION_FILE" > "$PN_TMP/messages.jsonl"
	compact_reset
	msg_count_set
	command -v goal_load >/dev/null 2>&1 && goal_load
	_sr_after=$(msg_count)
	if ! pn_is_quiet; then
		if [ "$_sr_after" -gt "$_sr_before" ]; then
			_sr_new=$((_sr_after - _sr_before))
			_session_refresh_note "[refreshed] ${PN_SESSION_NAME} (+$_sr_new new, $_sr_after msgs)"
			tail -n +"$((_sr_before + 1))" "$PN_TMP/messages.jsonl" > "$PN_TMP/refresh_tail.jsonl"
			session_render_file "$PN_TMP/refresh_tail.jsonl"
		else
			_session_refresh_note "[refreshed] ${PN_SESSION_NAME} (${_sr_after} msgs, no new)"
		fi
	fi
	return 0
}

session_follow() {
	[ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ] || {
		pn_warn "follow: no session file"
		return 1
	}
	session_print_recent
	_sf_seen=$(msg_count)
	_sf_interval="${PONY_FOLLOW_INTERVAL:-0.5}"
	while [ "${PN_INTERRUPTED:-0}" != 1 ]; do
		[ -f "$PN_SESSION_FILE" ] || { pn_warn "follow: session file removed"; return 1; }
		pn_file_lines "$PN_SESSION_FILE"; _sf_disk=$((PN_LINES - 1))
		[ "$_sf_disk" -lt 0 ] && _sf_disk=0
		if [ "$_sf_disk" -lt "$_sf_seen" ]; then
			_sf_seen=0
			: > "$PN_TMP/messages.jsonl"
			compact_reset
		fi
		if [ "$_sf_disk" -gt "$_sf_seen" ]; then
			tail -n +"$((_sf_seen + 2))" "$PN_SESSION_FILE" >> "$PN_TMP/messages.jsonl"
			_sf_added=$((_sf_disk - _sf_seen))
			_sf_seen=$_sf_disk
			if ! pn_is_quiet; then
				printf '\n--- +%s new message(s) ---\n' "$_sf_added"
				tail -n +"$((_sf_seen - _sf_added + 2))" "$PN_SESSION_FILE" > "$PN_TMP/follow_tail.jsonl"
				session_render_file "$PN_TMP/follow_tail.jsonl"
			fi
		fi
		sleep "$_sf_interval" 2>/dev/null || sleep 1
	done
	return 0
}

# session_preview FILE [WIDTH] — one-line preview (meta.title for new
# sessions, otherwise first user message for old sessions). UTF-8-safe.
session_preview() {
	session_preview_file=$1
	session_preview_width=${2:-${PONY_SESSION_PREVIEW:-60}}
	session_preview_pad=${3:-0}
	_out=$(LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/session-preview.awk" \
		-v WIDTH="$session_preview_width" -v PAD="$session_preview_pad" \
		"$session_preview_file" 2>/dev/null)
	[ -n "$_out" ] || _out="—"
	printf '%s' "$_out"
}

session_by_index() {
	case "${1:-}" in '' | *[!0-9]* | 0) return 1 ;; esac
	_bi_name=$(ls -1t "$PONY_SESSIONS_DIR"/*.output.jsonl 2>/dev/null | \
		LC_ALL=C awk -v n="$1" 'NR == n { b = $0; sub(/.*\//, "", b); sub(/\.output\.jsonl$/, "", b); print b; found = 1; exit } END { exit !found }')
	[ -n "$_bi_name" ] || return 1
	printf '%s' "$_bi_name"
}

# session_resolve_path ID — print the session file path for an exact id,
# a 1-based index from the full session list, or "latest" (newest). Never
# exits; prints a warning and returns 1 on error.
session_resolve_path() {
	_srp_id=$1
	if [ -z "$_srp_id" ]; then
		pn_warn "session: empty id"
		return 1
	fi
	session_init
	if [ "$_srp_id" = latest ]; then
		_srp_file=$(session_latest)
		if [ -z "$_srp_file" ] || [ ! -f "$_srp_file" ]; then
			pn_warn "session not found: no saved sessions"
			return 1
		fi
		printf '%s' "$_srp_file"
		return 0
	fi
	case "$_srp_id" in
		*[!A-Za-z0-9._-]*)
			pn_warn "invalid session id: $_srp_id"
			return 1
			;;
	esac
	if [ -f "$PONY_SESSIONS_DIR/$_srp_id.output.jsonl" ]; then
		printf '%s' "$PONY_SESSIONS_DIR/$_srp_id.output.jsonl"
		return 0
	fi
	case "$_srp_id" in
		'' | *[!0-9]*) ;;
		*)
			if _srp_byidx=$(session_by_index "$_srp_id"); then
				if [ -f "$PONY_SESSIONS_DIR/$_srp_byidx.output.jsonl" ]; then
					printf '%s' "$PONY_SESSIONS_DIR/$_srp_byidx.output.jsonl"
					return 0
				fi
			fi
			;;
	esac
	pn_warn "session not found: $_srp_id"
	return 1
}

# session_resume ID — ID is an exact id, a 1-based index from the full
# session list, or "latest" (newest). Resuming switches to the session's
# launch directory (meta.cwd) when it exists. Validates the ID and never exits
# the process: prints a warning and returns 1 on failure.
session_resume() {
	_rs_id=$1
	if ! _rs_file=$(session_resolve_path "$_rs_id"); then
		return 1
	fi
	PN_SESSION_FILE=$_rs_file
	_rs_bn=${PN_SESSION_FILE##*/}
	PN_SESSION_NAME=${_rs_bn%.output.jsonl}
	session_state_set_path
	PN_SESSION_TITLE_SET=1
	PN_AGENTS_EXTRA_FILES=""
	[ -n "${PN_TMP:-}" ] && : > "$PN_TMP/agents.extra" 2>/dev/null || :
	json_bind_first "$PN_SESSION_FILE" \
		_rs_model model s _rs_provider provider s _rs_variant variant s \
		_rs_cwd cwd s _rs_title title s _rs_todos todos s \
		_rs_goal goal s _rs_goal_status goal_status s \
		_rs_goal_reason goal_reason s _rs_goal_rounds goal_rounds n
	# resets so switching sessions never leaks counters/cursor from the old one
	PN_LAST_IN_TOKENS=0
	PN_LAST_OUT_TOKENS=0
	PN_ITER=0
	PN_TOOL_CALLS_TOTAL=0
	PN_MSG_COUNT=0
	PN_CONTEXT_TOKENS=0
	PN_INPUT_OFFSET=0
	PN_INPUT_META=""
	PN_INPUT_SIG=""
	pn_state_status idle
	PN_GOAL=$_rs_goal
	PN_GOAL_STATUS=$_rs_goal_status
	PN_GOAL_REASON=$_rs_goal_reason
	PN_GOAL_ROUNDS=${_rs_goal_rounds:-0}
	case "$PN_GOAL_ROUNDS" in '' | -* | *[!0-9]*) PN_GOAL_ROUNDS=0 ;; esac
	PN_GOAL_NEXT=""
	_rs_state_loaded=0
	_rs_st_base=""
	_rs_st_ctx=""
	_rs_st_out=""
	_rs_st_has_variant=0
	if [ -n "${PN_STATE_FILE:-}" ] && [ -f "$PN_STATE_FILE" ]; then
		PN_STATE_LOADING=1
		if . "$PN_STATE_FILE" 2>/dev/null; then
			_rs_state_loaded=1
		else
			pn_warn "session: cannot load state: $PN_STATE_FILE"
		fi
	fi
	_rs_loaded_ctx=0
	if [ "$_rs_state_loaded" = 1 ]; then
		_rs_st_base=${PONY_API_BASE-}
		_rs_st_ctx=${PONY_MODEL_CONTEXT-}
		_rs_st_out=${PONY_MODEL_OUTPUT-}
		_rs_loaded_ctx=${PN_CONTEXT_TOKENS:-0}
		case "$_rs_loaded_ctx" in '' | *[!0-9]*) _rs_loaded_ctx=0 ;; esac
		[ -n "${PONY_MODEL:-}" ] && _rs_model=$PONY_MODEL
		[ -n "${PONY_PROVIDER:-}" ] && _rs_provider=$PONY_PROVIDER
		_rs_variant=${PONY_VARIANT-}
		_rs_st_has_variant=1
		[ -n "$_rs_title" ] || _rs_title=${PONY_TITLE:-}
	else
		PN_STATE_LOADING=1
	fi
	if [ -n "$_rs_model" ] && command -v config_apply_model >/dev/null 2>&1; then
		config_apply_model "$_rs_model" 2>/dev/null || PONY_MODEL=$_rs_model
		if [ -n "$_rs_provider" ] && command -v config_apply_provider >/dev/null 2>&1; then
			config_apply_provider "$_rs_provider" 2>/dev/null || :
		elif [ -n "${PN_MODEL_PROVIDER:-}" ] && command -v config_apply_provider >/dev/null 2>&1; then
			config_apply_provider "$PN_MODEL_PROVIDER" 2>/dev/null || :
		fi
		PN_RT_MODEL_SET=1
		if [ -n "$_rs_provider" ]; then
			PN_RT_PROVIDER_SET=1
		fi
	elif [ -z "$_rs_model" ] && command -v config_prepare_new_session >/dev/null 2>&1; then
		config_prepare_new_session 2>/dev/null || :
	fi
	if [ "$_rs_st_has_variant" = 1 ]; then
		case "$_rs_variant" in
			"(none)" | none) PONY_VARIANT="" ;;
			*) PONY_VARIANT=$_rs_variant ;;
		esac
		PN_RT_VARIANT_SET=1
	else
		case "$_rs_variant" in
			'' )
				PONY_VARIANT=""
				if command -v config_first_variant >/dev/null 2>&1; then
					_rs_fv=$(config_first_variant "$PONY_MODEL" 2>/dev/null) || _rs_fv=""
					[ -n "$_rs_fv" ] && PONY_VARIANT=$_rs_fv
				fi
				;;
			"(none)" | none) PONY_VARIANT="" ;;
			*) PONY_VARIANT=$_rs_variant ;;
		esac
		if [ -n "$_rs_variant" ]; then
			PN_RT_VARIANT_SET=1
		fi
	fi
	if command -v config_apply_cli_selection >/dev/null 2>&1; then
		config_apply_cli_selection || { PN_STATE_LOADING=0; return 1; }
	fi
	if [ "$_rs_state_loaded" = 1 ]; then
		if [ -z "${PN_CLI_MODEL:-}" ]; then
			if [ -n "$_rs_st_ctx" ]; then
				PONY_MODEL_CONTEXT=$_rs_st_ctx
				PN_MODEL_CTX=$_rs_st_ctx
			fi
			if [ -n "$_rs_st_out" ]; then
				PONY_MODEL_OUTPUT=$_rs_st_out
				PN_MODEL_OUT=$_rs_st_out
			fi
		fi
		if [ -z "${PN_CLI_MODEL:-}" ] && [ -z "${PN_CLI_PROVIDER:-}" ] && [ -z "${PN_CLI_API_BASE:-}" ]; then
			PONY_API_BASE=$_rs_st_base
		fi
	fi
	# re-apply CLI flags on top of the sourced state file
	if [ -n "${PN_CLI_MODE:-}" ]; then
		PONY_MODE=$PN_CLI_MODE
		PN_RT_MODE_SET=1
	fi
	if [ -n "${PN_CLI_MAX_ITER:-}" ]; then
		PONY_MAX_ITER=$PN_CLI_MAX_ITER
		PN_RT_LIMIT_SET=1
	fi
	if [ -n "${PN_CLI_MAX_TOOL_CALLS:-}" ]; then
		PONY_MAX_TOOL_CALLS=$PN_CLI_MAX_TOOL_CALLS
		PN_RT_TOOL_CALLS_SET=1
	fi
	if [ -n "${PN_CLI_MAX_TOKENS_IN:-}" ]; then
		PONY_MAX_TOKENS_IN=$PN_CLI_MAX_TOKENS_IN
		PN_RT_TOKENS_IN_SET=1
	fi
	if [ -n "${PN_CLI_MAX_TOKENS_OUT:-}" ]; then
		PONY_MAX_TOKENS_OUT=$PN_CLI_MAX_TOKENS_OUT
		PN_RT_TOKENS_OUT_SET=1
	elif [ -n "${PN_CLI_MAX_TOKENS:-}" ]; then
		PONY_MAX_TOKENS_OUT=$PN_CLI_MAX_TOKENS
		PN_RT_TOKENS_OUT_SET=1
	fi
	if [ -n "${PN_CLI_GOAL_MAX_ROUNDS:-}" ]; then
		PONY_GOAL_MAX_ROUNDS=$PN_CLI_GOAL_MAX_ROUNDS
		PN_RT_GOAL_ROUNDS_SET=1
	fi
	if command -v mode_validate >/dev/null 2>&1 && ! mode_validate "${PONY_MODE:-build}"; then
		PONY_MODE=build
	fi
	if command -v tools_finalize >/dev/null 2>&1 && [ -s "${PN_TMP:-}/toolreg" ]; then
		tools_finalize
	fi
	if [ -n "$_rs_cwd" ]; then
		if [ -d "$_rs_cwd" ]; then
			[ "$_rs_cwd" = "$PWD" ] || cd "$_rs_cwd" 2>/dev/null || \
				pn_warn "session: cannot cd to launch dir: $_rs_cwd"
		else
			pn_warn "session: launch dir not found: $_rs_cwd"
		fi
	fi
	tail -n +2 "$PN_SESSION_FILE" > "$PN_TMP/messages.jsonl"
	compact_reset
	msg_count_set
	if [ "$_rs_state_loaded" = 1 ]; then
		PN_CONTEXT_TOKENS=$_rs_loaded_ctx
		printf '%s\n' "$PN_CONTEXT_TOKENS" > "$PN_TMP/context_tokens" 2>/dev/null || :
		[ -z "$_rs_title" ] && _rs_title=${PONY_TITLE:-}
	else
		PN_GOAL=$_rs_goal
		PN_GOAL_STATUS=$_rs_goal_status
		PN_GOAL_REASON=$_rs_goal_reason
		PN_GOAL_ROUNDS=${_rs_goal_rounds:-0}
		case "$PN_GOAL_ROUNDS" in '' | -* | *[!0-9]*) PN_GOAL_ROUNDS=0 ;; esac
		PN_GOAL_NEXT=""
	fi
	_session_title_refresh "$_rs_title"
	if [ -n "$_rs_todos" ]; then
		printf '%s' "$_rs_todos" > "$PN_TMP/todos.json" 2>/dev/null || :
	else
		: > "$PN_TMP/todos.json" 2>/dev/null || :
	fi
	_rs_input="${PN_SESSION_FILE%.output.jsonl}.input.jsonl"
	PN_INPUT_LAST_PATH=$_rs_input
	PN_INPUT_NEXT_POLL_MS=0
	pn_input_state_load "$_rs_input"
	pn_export_pony_env
	command -v pn_input_init >/dev/null 2>&1 && pn_input_init
	PN_STATE_LOADING=0
	pn_state_save_session
	if [ -n "${PONY_DEBUG:-}" ]; then
		pn_file_lines "$PN_TMP/messages.jsonl"
		pn_debug "session resume: $PN_SESSION_FILE ($PN_LINES msgs)"
	fi
	return 0
}

session_delete() {
	_sd_id=$1
	if ! _sd_file=$(session_resolve_path "$_sd_id"); then
		return 1
	fi
	_sd_bn=${_sd_file##*/}
	_sd_name=${_sd_bn%.output.jsonl}
	_sd_base=${_sd_file%.output.jsonl}
	_sd_in="${_sd_base}.input.jsonl"
	_sd_state="${_sd_base}.state"
	_sd_bg="${PONY_BG_DIR:-${PONY_DATA_DIR:-${PONY_HOME:-}}/bg}"
	if [ -d "$_sd_bg" ]; then
		for _sd_bgd in "$_sd_bg"/bg_*; do
			[ -d "$_sd_bgd" ] || continue
			_sd_bsf=""
			IFS= read -r _sd_bsf < "$_sd_bgd/session_file" 2>/dev/null || :
			[ "$_sd_bsf" = "$_sd_file" ] || continue
			command -v pn_bg_stop_dir >/dev/null 2>&1 && pn_bg_stop_dir "$_sd_bgd"
			rm -rf -- "$_sd_bgd" 2>/dev/null || :
		done
	fi
	_sd_exp="${PONY_DATA_DIR:-${PONY_HOME:-}}/exports/${_sd_name}.json"
	rm -f "$_sd_file" "$_sd_file.pid" "$_sd_in" "$_sd_state" "${_sd_in}.state" "$_sd_exp" || {
		pn_warn "delete: cannot remove session: $_sd_name"
		return 1
	}
	for _sd_tmp in "$_sd_file".meta.* "$_sd_state".* "$_sd_in".* "$_sd_file".*.tmp; do
		[ -e "$_sd_tmp" ] && rm -f -- "$_sd_tmp" 2>/dev/null || :
	done
	if [ -n "${PN_SESSION_FILE:-}" ] && [ "$_sd_file" = "$PN_SESSION_FILE" ]; then
		PN_SESSION_FILE=""
		PN_SESSION_NAME=""
		PN_STATE_FILE=""
		PN_PID_FILE=""
	fi
	printf '%s' "$_sd_name"
	return 0
}

session_latest() {
	ls -1t "$PONY_SESSIONS_DIR"/*.output.jsonl 2>/dev/null | head -1
}

# session_list [cwd|all] — compact list, newest first:
#   index | id | title(15) | created | updated | msg_count | dir
# Index is global (same in both views; newest-first across all sessions).
# The title column is fixed-width 15 characters (truncated/padded with spaces).
# "cwd" keeps only sessions whose meta.cwd equals $PWD; "all" (default) lists
# every session. created comes from meta.created, updated from file mtime
# (both UTC "YYYY-MM-DD HH:MM"); dir is meta.cwd with $HOME shortened to ~.
session_list() {
	_sl_mode=${1:-all}
	_sl_idx=0
	while IFS= read -r _f; do
		[ -n "$_f" ] || continue
		_sl_idx=$((_sl_idx + 1))
		LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/session-list.awk" \
			-v WIDTH=15 -v PAD=15 "$_f" > "$PN_TMP/session.slrow" 2>/dev/null
		IFS="$PN_US" read -r _raw_cwd _sl_created _sl_n _sl_prev < "$PN_TMP/session.slrow" 2>/dev/null || :
		if [ "$_sl_mode" = cwd ] && [ "$_raw_cwd" != "$PWD" ]; then
			continue
		fi
		_sl_cwd=$_raw_cwd
		if [ -n "${HOME:-}" ]; then
			case "$_sl_cwd" in
				"$HOME") _sl_cwd="~" ;;
				"$HOME"/*) _sl_cwd="~/${_sl_cwd#"$HOME"/}" ;;
			esac
		fi
		[ -n "$_sl_cwd" ] || _sl_cwd="-"
		_sl_mt=$(pn_mtime "$_f")
		_sl_d=$_sl_created
		[ -n "$_sl_d" ] || _sl_d=$(pn_fmt_utc "$_sl_mt")
		_sl_upd=$(pn_fmt_utc "$_sl_mt")
		[ -n "$_sl_prev" ] || _sl_prev="—"
		_sl_bn=${_f##*/}
		printf '%d | %s | %s | %s | %s | %s | %s\n' \
			"$_sl_idx" "${_sl_bn%.output.jsonl}" "$_sl_prev" "$_sl_d" "$_sl_upd" "$_sl_n" "$_sl_cwd"
	done <<EOF
$(ls -1t "$PONY_SESSIONS_DIR"/*.output.jsonl 2>/dev/null)
EOF
}

session_revert() {
	_rv_n=${1:-1}
	case "$_rv_n" in '' | *[!0-9]*) pn_warn "revert: invalid count: $_rv_n"; return 1 ;; esac
	[ "$_rv_n" -ge 1 ] || { pn_warn "revert: invalid count: $_rv_n"; return 1; }
	_rv_total=$(msg_count)
	if [ "${_rv_total:-0}" -eq 0 ]; then
		printf 'revert: no messages to remove\n'
		return 1
	fi
	[ "$_rv_n" -gt "$_rv_total" ] && _rv_n=$_rv_total
	_rv_keep=$((_rv_total - _rv_n))
	head -n "$_rv_keep" "$PN_TMP/messages.jsonl" > "$PN_TMP/messages.rev" && \
		mv "$PN_TMP/messages.rev" "$PN_TMP/messages.jsonl" || return 1
	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ]; then
		head -n 1 "$PN_SESSION_FILE" > "$PN_TMP/session.rev" || return 1
		cat "$PN_TMP/messages.jsonl" >> "$PN_TMP/session.rev" && \
			mv "$PN_TMP/session.rev" "$PN_SESSION_FILE" || return 1
	fi
	compact_reset
	PN_LAST_IN_TOKENS=0
	PN_LAST_OUT_TOKENS=0
	PN_ITER=0
	PN_TOOL_CALLS_TOTAL=0
	msg_count_set
	pn_state_status idle
	pn_state_save_session
	rm -f "${PN_TMP:-}/req.json" 2>/dev/null || :
	printf 'reverted %s message(s), %s remaining\n' "$_rv_n" "$_rv_keep"
	return 0
}

session_clear() {
	: > "$PN_TMP/messages.jsonl"
	[ -n "${PN_SESSION_FILE:-}" ] && session_ensure_file || :
	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "${PN_SESSION_FILE:-/nonexistent}" ]; then
		head -1 "$PN_SESSION_FILE" > "$PN_TMP/session.rb" \
			&& mv "$PN_TMP/session.rb" "$PN_SESSION_FILE"
	fi
	: > "$PN_TMP/todos.json" 2>/dev/null || :
	if command -v session_meta_set >/dev/null 2>&1; then
		session_meta_set todos "" 2>/dev/null || :
	fi
	compact_reset
	PN_LAST_IN_TOKENS=0
	PN_LAST_OUT_TOKENS=0
	PN_ITER=0
	PN_TOOL_CALLS_TOTAL=0
	msg_count_set
	pn_state_status idle
	pn_state_save_session
}

# session_export [FILE] — export the current session as one JSON object to
# stdout, or to FILE (atomically) when given. SANITIZE=1 redacts title/cwd.
session_export() {
	_es_out=${1:-}
	if [ -z "${PN_SESSION_FILE:-}" ]; then
		pn_warn "export: no active session"
		return 1
	fi
	session_ensure_file || :
	if [ ! -s "$PN_SESSION_FILE" ]; then
		pn_warn "export: no active session"
		return 1
	fi
	if [ -z "$_es_out" ]; then
		LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/session-export.awk" \
			-v NAME="$PN_SESSION_NAME" -v SANITIZE="${PONY_SANITIZE:-0}" \
			"$PN_SESSION_FILE"
		return $?
	fi
	_es_tmp=$(mktemp "${_es_out}.XXXXXX" 2>/dev/null) || {
		pn_warn "export: cannot write $_es_out"
		return 1
	}
	(
		umask 077
		LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/session-export.awk" \
			-v NAME="$PN_SESSION_NAME" -v SANITIZE="${PONY_SANITIZE:-0}" \
			"$PN_SESSION_FILE" > "$_es_tmp" &&
			mv "$_es_tmp" "$_es_out"
	) 2>/dev/null || {
		rm -f "$_es_tmp" 2>/dev/null
		pn_warn "export: cannot write $_es_out"
		return 1
	}
	return 0
}

# session_import FILE [CWD] — import an exported session (JSON object) or a
# JSONL session file into a fresh session in PONY_SESSIONS_DIR. CWD, when
# given, becomes meta.cwd. Sets PN_IMPORTED_NAME on success.
session_import() {
	_si_file=$1
	_si_cwd=${2:-}
	if [ -z "$_si_file" ] || [ ! -f "$_si_file" ]; then
		pn_warn "import: file not found: ${_si_file:-<empty>}"
		return 1
	fi
	session_init
	_si_norm="$PN_TMP/import.jsonl"
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/session-import.awk" \
		-v INFILE="$_si_file" -v NEWCWD="$_si_cwd" \
		> "$_si_norm" 2> "$PN_TMP/import.err"
	_si_rc=$?
	if [ "$_si_rc" -ne 0 ] || [ ! -s "$_si_norm" ]; then
		_si_err=$(cat "$PN_TMP/import.err" 2>/dev/null)
		pn_warn "import: ${_si_err:-invalid session file: $_si_file}"
		return 1
	fi
	_si_meta=$(head -n 1 "$_si_norm")
	_si_src_cwd=$(printf '%s' "$_si_meta" | json_get cwd)
	session_alloc_name
	_si_name=$PN_SESSION_NAME
	( umask 077 && cp "$_si_norm" "$PONY_SESSIONS_DIR/$_si_name.output.jsonl" ) 2>/dev/null || {
		pn_warn "import: cannot write session: $_si_name"
		return 1
	}
	PN_IMPORTED_NAME=$_si_name
	PN_IMPORTED_FILE="$PONY_SESSIONS_DIR/$_si_name.output.jsonl"
	return 0
}

session_title_by_id() {
	_sti_id=$1
	_sti_title=$2
	_sti_file=$(session_resolve_path "$_sti_id") || return 1
	if [ -n "$_sti_title" ]; then
		_sti_title=$(printf '%s' "$_sti_title" | LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" \
			-f "$PN_AWK/utf8-trunc.awk" -v MAX="${PONY_SESSION_TITLE_MAX:-120}" 2>/dev/null)
	fi
	_session_meta_set "$_sti_file" title "$_sti_title" || return 1
	return 0
}

# session_send_event ID EVENT — append one JSONL event to a session's input log.
session_send_event() {
	_sse_id=$1
	_sse_event=$2
	[ -n "$_sse_id" ] || { pn_warn "send: missing session id"; return 1; }
	# TUI /send may pass the JSON wrapped in matching outer quotes.
	case "$_sse_event" in
		\'*\' | \"*\")
			if [ "${#_sse_event}" -ge 2 ]; then
				_sse_q=${_sse_event%"${_sse_event#?}"}
				_sse_last=${_sse_event#"${_sse_event%?}"}
				[ "$_sse_q" = "$_sse_last" ] && _sse_event=${_sse_event#?} && _sse_event=${_sse_event%?}
			fi
			;;
	esac
	[ -n "$_sse_event" ] || { pn_warn "send: empty event"; return 1; }
	case "$_sse_id" in
		self | me | current)
			_sse_file=""
			if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ]; then
				_sse_file=$PN_SESSION_FILE
			elif [ -n "${PONY_OUTPUT_FILE:-}" ] && [ -f "$PONY_OUTPUT_FILE" ]; then
				_sse_file=$PONY_OUTPUT_FILE
			elif [ -n "${PN_SESSION_NAME:-}" ]; then
				_sse_file=$(session_resolve_path "$PN_SESSION_NAME") || return 1
			else
				pn_warn "send: no active session for self"
				return 1
			fi
			;;
		*)
			_sse_file=$(session_resolve_path "$_sse_id") || return 1
			;;
	esac
	_sse_base=${_sse_file%.output.jsonl}
	_sse_in="${_sse_base}.input.jsonl"
	pn_path_dir "$_sse_in"
	if [ ! -d "$PN_DIR" ]; then
		pn_umask_enter
		mkdir -p "$PN_DIR" 2>/dev/null || :
		pn_umask_leave
	fi
	if [ ! -f "$_sse_in" ]; then
		pn_umask_enter
		: > "$_sse_in" 2>/dev/null || {
			pn_umask_leave
			pn_warn "send: cannot create input file: $_sse_in"
			return 1
		}
		pn_umask_leave
	fi
	printf '%s\n' "$_sse_event" >> "$_sse_in" || {
		pn_warn "send: cannot write input file: $_sse_in"
		return 1
	}
	return 0
}

# msg_append LINE — append one JSON message line to state + session.
msg_append() {
	printf '%s\n' "$1" >> "$PN_TMP/messages.jsonl"
	if [ -n "${PN_SESSION_FILE:-}" ] && [ -f "${PN_SESSION_FILE:-/nonexistent}" ]; then
		printf '%s\n' "$1" >> "$PN_SESSION_FILE"
	fi
	PN_MSG_COUNT=$(( ${PN_MSG_COUNT:-0} + 1 ))
}

msg_count_set() {
	if [ -f "$PN_TMP/messages.jsonl" ]; then
		pn_file_lines "$PN_TMP/messages.jsonl"
		PN_MSG_COUNT=$PN_LINES
	else
		PN_MSG_COUNT=0
	fi
}

msg_count() {
	msg_count_set
	printf '%s' "$PN_MSG_COUNT"
}
