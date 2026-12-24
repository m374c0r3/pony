if ! command -v media_mime_of >/dev/null 2>&1 && [ -n "${PN_AWK:-}" ]; then
	_mlib=${PN_AWK%/awk}
	[ -f "$_mlib/media.sh" ] && . "$_mlib/media.sh"
fi

# tools.sh — tool registry + builtin tool implementations.
#
# Contract: every tool is a shell function `tool_<name>` that reads the call
# arguments (JSON object) from STDIN and writes the result to STDOUT; exit
# code 0 = ok. Extensions register schemas with:
#
#   tool_register NAME "description" '{"type":"object",...}'
#
# Registry lives in $PN_TMP/toolreg as TSV: name <tab> desc <tab> params-json
# (single-line JSON). Builtin tools are appended by tools_init(); extensions
# may register before or after (config_load runs extensions, then tools_init).
# Dispatch is by function name, so an extension can even override a builtin.
#
# Parallel execution: agent_run_tools launches ordinary tools concurrently and
# exports a per-call work directory as PN_TOOL_TMP (args/result/rc/ms files).
# Builtin tools store scratch files under ${PN_TOOL_TMP:-$PN_TMP}; extension
# tools that need temp files should do the same. The `pony` runtime tool runs
# inline in the main shell so config/model/mode changes persist across the turn.

# PN_CAP_AWK — drain stdin, keep at most `max` bytes without splitting a
# UTF-8 character at the cap boundary.
PN_CAP_AWK='BEGIN {
	for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
	max += 0; n = 0
}
function utf8_cap(s, room,   n, i, b, need, avail) {
	if (room <= 0) return ""
	if (length(s) <= room) return s
	s = substr(s, 1, room)
	n = length(s)
	i = n
	while (i > 0) {
		b = ORD[substr(s, i, 1)]
		if (b >= 128 && b < 192) { i--; continue }
		break
	}
	if (i <= 0) return s
	b = ORD[substr(s, i, 1)]
	need = (b < 128 ? 1 : (b < 224 ? 2 : (b < 240 ? 3 : 4)))
	avail = n - i + 1
	if (avail < need) return substr(s, 1, i - 1)
	return s
}
	{
		l = $0 "\n"
		if (n < max) {
			if (n + length(l) > max) {
				printf "%s", utf8_cap(l, max - n)
				n = max
			} else {
				printf "%s", l
				n += length(l)
			}
		}
	}'

# tool_register NAME DESC PARAMS_JSON — upsert a tool.
# NAME must be a valid shell-function suffix ([A-Za-z0-9_.-]).
# DESC/PARAMS are kept raw on one TSV line (single-line builtin values need no
# escaping fork); tools-schemas.awk JSON-escapes descriptions and compacts
# parameters when generating schemas. Multiline descriptions are folded to
# spaces and pretty-printed parameter JSON is compacted before storage.
tool_register() {
	_tr_name=$1
	case "$_tr_name" in
		"" | *[!A-Za-z0-9_.-]*)
			pn_warn "tool_register: invalid tool name: $_tr_name"
			return 1
			;;
	esac
	command -v json_esc >/dev/null 2>&1 || {
		pn_warn "tool_register: json helpers not loaded"
		return 1
	}
	case "$2" in
		*"$PN_NL"* | *"$PN_TAB"* | *"$PN_CR"*) _tr_desc=$(printf '%s' "$2" | tr '\t\n\r' '   ') ;;
		*) _tr_desc=$2 ;;
	esac
	case "$3" in
		*"$PN_NL"* | *"$PN_TAB"* | *"$PN_CR"*) _tr_params=$(printf '%s' "$3" | json_compact) ;;
		*) _tr_params=$3 ;;
	esac
	pn_reg_remove "$PN_TMP/toolreg" "$_tr_name"
	printf '%s\t%s\t%s\n' "$_tr_name" "$_tr_desc" "$_tr_params" >> "$PN_TMP/toolreg"
	PN_TOOLS_REV=$((${PN_TOOLS_REV:-0} + 1))
}

# tool_enabled NAME
tool_enabled() {
	case " $PN_TOOLS_ENABLED " in
		*" $1 "*) return 0 ;;
		*)        return 1 ;;
	esac
}

# tool_names — space-separated enabled tool names.
tool_names() { printf '%s' "$PN_TOOLS_ENABLED"; }

# tools_schemas_file — regenerate $PN_TMP/tools.schemas.jsonl from the registry.
# Registry fields are stored JSON-escaped (name raw, desc/params escaped), so
# rebuild the schema with proper JSON escaping and a compact parameters object.
tools_schemas_file() {
	: > "$PN_TMP/tools.schemas.jsonl"
	[ -s "$PN_TMP/toolreg" ] || return 0
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/tools-schemas.awk" \
		-F "$PN_TAB" -v ENABLED_FILE="$PN_TMP/tools.enabled" \
		"$PN_TMP/toolreg" >> "$PN_TMP/tools.schemas.jsonl"
}

# tool_invoke NAME ARGS_FILE — run a tool; the args file is passed as $1 and
# also connected to stdin (pick whichever your tool prefers).
tool_invoke() {
	# An empty-but-set PN_TOOLS_ENABLED (e.g. btw/no enabled tools) means no
	# tool is allowed; only an unset variable (standalone/test helper) means
	# "not configured yet".
	if [ "${PN_TOOLS_ENABLED+set}" = set ] && ! tool_enabled "$1"; then
		printf 'tool disabled in %s mode: %s\n' "${PONY_MODE:-build}" "$1"
		return 1
	fi
	if command -v "tool_$1" >/dev/null 2>&1; then
		"tool_$1" "$2" < "$2"
	else
		printf 'unknown tool: %s\n' "$1"
		return 127
	fi
}

# _tool_agents_path PATH — register nested AGENTS.md/AGENT.md for a tool path.
_tool_agents_path() {
	command -v agents_register_path >/dev/null 2>&1 && agents_register_path "$1" || :
}

# ---------------------------------------------------------------------------
# builtins

tools_register_builtins() {
	tool_register read \
		"Read a text file with line numbers (offset/limit), or attach an image/audio/video/PDF file as multimodal media for the model." \
		'{"type":"object","properties":{"path":{"type":"string","description":"file path, relative to cwd"},"offset":{"type":"integer","description":"first line, 1-based"},"limit":{"type":"integer","description":"max lines"}},"required":["path"]}'

	tool_register write \
		"Write full text to a file, creating parent directories; overwrites existing files." \
		'{"type":"object","properties":{"path":{"type":"string","description":"file path"},"content":{"type":"string","description":"full file content"}},"required":["path","content"]}'

	tool_register edit \
		"Replace exact old_text with new_text; unique match unless replace_all is true." \
		'{"type":"object","properties":{"path":{"type":"string","description":"file path"},"old_text":{"type":"string","description":"exact text to replace"},"new_text":{"type":"string","description":"replacement text"},"replace_all":{"type":"boolean","description":"replace every match (default false)"}},"required":["path","old_text","new_text"]}'

	tool_register exec \
		"Run a shell command (stdin /dev/null); returns stdout+stderr, truncated. On timeout it continues in background; background=true starts immediately. Background results arrive as <background-result>." \
		'{"type":"object","properties":{"command":{"type":"string","description":"shell command"},"timeout":{"type":"integer","description":"seconds; 0 = no limit"},"background":{"type":"boolean","description":"run in background and return immediately"}},"required":["command"]}'

	tool_register ls \
		"List directory entries (ls -la)." \
		'{"type":"object","properties":{"path":{"type":"string","description":"directory (default cwd)"}},"required":[]}'

	tool_register grep \
		"Search regex in files under a path; returns file:line matches." \
		'{"type":"object","properties":{"pattern":{"type":"string","description":"regex pattern"},"path":{"type":"string","description":"file or directory (default cwd)"}},"required":["pattern"]}'

	tool_register glob \
		"Find files by glob pattern (**, ?, [...])." \
		'{"type":"object","properties":{"pattern":{"type":"string","description":"glob pattern"},"path":{"type":"string","description":"directory to search (default cwd)"},"hidden":{"type":"boolean","description":"include hidden files (default false)"},"limit":{"type":"integer","description":"max results (default 100)"}},"required":["pattern"]}'

	tool_register patch \
		"Apply a validated multi-file patch: *** Begin Patch ... *** End Patch with Add/Delete/Update File, optional Move to, and @@ hunks (space/-/+ lines)." \
		'{"type":"object","properties":{"patchText":{"type":"string","description":"full patch text"}},"required":["patchText"]}'

	tool_register todowrite \
		"Update the task list shown in the system prompt for multi-step work; statuses pending | in_progress | completed | cancelled." \
		'{"type":"object","properties":{"todos":{"type":"array","description":"updated todo list","items":{"type":"object","properties":{"content":{"type":"string","description":"brief description"},"status":{"type":"string","enum":["pending","in_progress","completed","cancelled"]}},"required":["content","status"]}}},"required":["todos"]}'

	tool_register webfetch \
		"Fetch an HTTP(S) URL as text, markdown (default), or HTML." \
		'{"type":"object","properties":{"url":{"type":"string","description":"HTTP(S) URL"},"format":{"type":"string","enum":["text","markdown","html"],"description":"return format (default markdown)"},"timeout":{"type":"integer","description":"seconds (max 120)"}},"required":["url"]}'

	tool_register websearch \
		"Search the web via DuckDuckGo HTML or PONY_WEBSEARCH_URL." \
		'{"type":"object","properties":{"query":{"type":"string","description":"search query"}},"required":["query"]}'

	tool_register cancel \
		"Cancel background work by ids from <background-result> tags or start results." \
		'{"type":"object","properties":{"ids":{"type":"array","items":{"type":"string"},"description":"background ids to cancel"}},"required":["ids"]}'

	tool_register request_secret \
		"Request a named secret via a masked prompt; store it locally, inject into shell commands, and scrub output." \
		'{"type":"object","properties":{"name":{"type":"string","description":"uppercase POSIX env var name"},"reason":{"type":"string","description":"short explanation shown to user"},"scope":{"type":"string","enum":["project","global"],"description":"storage scope (default project)"}},"required":["name"]}'

	tool_register session_interrupt \
		"Interrupt another running pony session by id." \
		'{"type":"object","properties":{"sessionID":{"type":"string","description":"session id, index, or latest"}},"required":["sessionID"]}'

	tool_register session_search \
		"Search past sessions by title/message text, or list recent sessions with no query; follow up with session_read." \
		'{"type":"object","properties":{"query":{"type":"string","description":"space-separated search words"},"scope":{"type":"string","enum":["project","all"],"description":"project (default) or all"},"directory":{"type":"string","description":"sessions in this directory or below"},"sessionID":{"type":"string","description":"session id/prefix filter"},"limit":{"type":"integer","description":"max sessions (default 5 search, 20 listing)"}},"required":[]}'

	tool_register session_read \
		"Read messages from one session, including pre-compaction history; with messageID return a window around it." \
		'{"type":"object","properties":{"sessionID":{"type":"string","description":"session id, index, or latest"},"messageID":{"type":"integer","description":"1-based index from session_search"},"direction":{"type":"string","enum":["around","before","after"],"description":"window relative to anchor (default around)"},"limit":{"type":"integer","description":"messages to return (default 7, max 50)"},"full":{"type":"boolean","description":"show full tool input/output and raw messages"}},"required":["sessionID"]}'

	tool_register skill \
		"Progressive-disclosure skills: load SKILL.md instructions by id, or list/read/run a bundled resource (references/, assets/, scripts/) only when needed." \
		'{"type":"object","properties":{"id":{"type":"string","description":"skill id from available skills"},"name":{"type":"string","description":"alias for id"},"action":{"type":"string","enum":["load","list","read","run"],"description":"load instructions (default), list bundled resources, read one resource, or run a bundled script"},"path":{"type":"string","description":"resource path relative to the skill directory (e.g. references/guide.md, assets/template.txt, scripts/check.sh)"},"file":{"type":"string","description":"alias for path"},"script":{"type":"string","description":"script path for action=run (alias for path)"},"args":{"type":"string","description":"optional arguments passed to action=run"}},"required":["id"]}'

	tool_register pony \
		"Control pony runtime in-turn: reload, compact, model/provider/variant/mode/limit/title, send events, ps, status/stats/lists/params, or internal slash command." \
		'{"type":"object","properties":{"action":{"type":"string","enum":["reload","compact","command","model","variant","provider","mode","limit","title","status","stats","models","providers","variants","skills","params","tools","system","vars","revert","send","ps"],"description":"runtime action"},"value":{"type":"string","description":"action argument"}},"required":["action"]}'

	tool_register message \
		"Send a message.created event to self (current session) or another pony session (id/index/latest). Combine with background exec sleep for deferred or repeating messages." \
		'{"type":"object","properties":{"target":{"type":"string","description":"self, session id, index, or latest (default self)"},"text":{"type":"string","description":"message text"},"from":{"type":"string","description":"sender label (default current session)"}},"required":["text"]}'

	tool_register globals \
		"Read or update internal PONY_* runtime variables (list/get/set/unset). Use set to change runtime state or custom PONY_* globals." \
		'{"type":"object","properties":{"action":{"type":"string","enum":["list","get","set","unset"],"description":"operation"},"name":{"type":"string","description":"PONY_* variable name (prefix optional)"},"value":{"type":"string","description":"value for set"}},"required":["action"]}'
}
# tools_finalize — apply enable/disable selection and regenerate schemas.
# Called after extensions/config and again after hook_init (which may register
# additional tools).
tools_finalize() {
	if [ "${PONY_MODE:-build}" = btw ]; then
		PN_TOOLS_ENABLED=""
		: > "$PN_TMP/tools.enabled"
		tools_schemas_file
		pn_debug "tools: (btw mode: none)"
		return 0
	fi
	_disabled="${PONY_TOOLS_DISABLE:-}"
	if [ "${PONY_MODE:-build}" = plan ]; then
		_disabled="$_disabled ${PONY_PLAN_DISABLE_TOOLS:-write edit}"
	fi
	PN_TOOLS_ENABLED=""
	: > "$PN_TMP/tools.enabled"
	while IFS="$PN_TAB" read -r _n _d _p; do
		[ -n "$_n" ] || continue
		if [ -n "${PONY_TOOLS_ENABLE:-}" ]; then
			case " $PONY_TOOLS_ENABLE " in
				*" $_n "*) ;;
				*) continue ;;
			esac
		fi
		case " $_disabled " in
			*" $_n "*) continue ;;
		esac
		PN_TOOLS_ENABLED="${PN_TOOLS_ENABLED:+$PN_TOOLS_ENABLED }$_n"
		printf '%s\n' "$_n" >> "$PN_TMP/tools.enabled"
	done < "$PN_TMP/toolreg"

	tools_schemas_file
	pn_debug "tools: $PN_TOOLS_ENABLED"
}

# tools_init — standalone initialization helper (builtins + selection).
tools_init() {
	tools_register_builtins
	tools_finalize
}

# tool_read — line-numbered content, offset/limit, size cap.
tool_read() {
	_a=$1
	json_bind "$_a" _p path s _o offset n _l limit n
	if [ -z "$_p" ]; then printf 'read: missing path\n'; return 1; fi
	if [ ! -f "$_p" ]; then printf 'read: not a file: %s\n' "$_p"; return 1; fi
	_tool_agents_path "$_p"
	if command -v media_mime_of >/dev/null 2>&1; then
		_rmime=$(media_mime_of "$_p" 2>/dev/null) || _rmime=""
		_rcat=$(media_category_of_mime "$_rmime")
		case "$_rcat" in
			image|audio|video|pdf)
				_rout="${PN_TOOL_TMP:-$PN_TMP}/attachments.jsonl"
				if command -v media_attach_add >/dev/null 2>&1 && \
					media_attach_add "$_rcat" "$_p" "$_rout"; then
					pn_file_size "$_p"
					printf 'read: attached %s (%s, %s bytes): %s\n' \
						"$_rcat" "$_rmime" "$PN_SIZE" "$_p"
					return 0
				fi
				printf 'read: failed to attach %s: %s\n' "$_rcat" "$_p"
				return 1
				;;
		esac
	fi
	[ "$_o" -lt 1 ] 2>/dev/null && _o=1
	_max="${PONY_READ_MAX:-262144}"
	pn_file_size "$_p"; _sz=$PN_SIZE
	LC_ALL=C awk -v S="$_o" -v E="$_l" -v MAX="$_max" -v TOTAL="$_sz" \
		-f "$PN_AWK/read.awk" "$_p"
}

# tool_write — exact content via OUT file (no shell var mangling). Writes to a
# temp file in the target directory and renames it into place (atomic replace;
# preserves mode of an existing file).
tool_write() {
	_a=$1
	_p=$(json_get path "" "$_a")
	if [ -z "$_p" ]; then printf 'write: missing path\n'; return 1; fi
	if [ -d "$_p" ]; then printf 'write: is a directory: %s\n' "$_p"; return 1; fi
	_tool_agents_path "$_p"
	json_get content "${PN_TOOL_TMP:-$PN_TMP}/tool_content" "$_a"
	pn_path_dir "$_p"; _d=$PN_DIR
	[ -d "$_d" ] || mkdir -p "$_d"
	_tmpf=$(mktemp "$_d/.pony-write.XXXXXX") || {
		printf 'write: cannot create temp file in %s\n' "$_d"
		return 1
	}
	if [ -f "$_p" ]; then cp -p "$_p" "$_tmpf" 2>/dev/null || :; fi
	if ! cp "${PN_TOOL_TMP:-$PN_TMP}/tool_content" "$_tmpf"; then
		rm -f "$_tmpf"
		printf 'write: failed to copy content\n'
		return 1
	fi
	if ! mv "$_tmpf" "$_p"; then
		rm -f "$_tmpf"
		printf 'write: failed to replace %s\n' "$_p"
		return 1
	fi
	pn_file_size "$_p"; _wsz=$PN_SIZE
	pn_file_lines "$_p"; _wln=$PN_LINES
	printf 'wrote %s (%s bytes, %s lines)\n' "$_p" "$_wsz" "$_wln"
}

# tool_edit — literal span replace, uniqueness check, trailing-newline safe.
tool_edit() {
	_a=$1
	json_bind "$_a" _p path s _ra replace_all f
	if [ -z "$_p" ]; then printf 'edit: missing path\n'; return 1; fi
	_tool_agents_path "$_p"
	json_get old_text "${PN_TOOL_TMP:-$PN_TMP}/tool_old" "$_a"
	json_get new_text "${PN_TOOL_TMP:-$PN_TMP}/tool_new" "$_a"
	if [ "$_ra" = 1 ]; then _all=true; else _all=false; fi
	if [ ! -f "$_p" ]; then printf 'edit: not a file: %s\n' "$_p"; return 1; fi
	if [ ! -s "${PN_TOOL_TMP:-$PN_TMP}/tool_old" ]; then
		printf 'edit: old_text is empty\n'
		return 1
	fi
	_tnl=0
	pn_ends_nl "$_p" && _tnl=1
	_onl=0
	pn_ends_nl "${PN_TOOL_TMP:-$PN_TMP}/tool_old" && _onl=1
	_nnl=0
	pn_ends_nl "${PN_TOOL_TMP:-$PN_TMP}/tool_new" && _nnl=1
	_tmpf=$(mktemp "${_p}.XXXXXX") || {
		printf 'edit: cannot create temp file for %s\n' "$_p"
		return 1
	}
	cp -p "$_p" "$_tmpf" 2>/dev/null || :
	if ! LC_ALL=C awk -v P="$_p" -v OUTF="$_tmpf" -v OF_="${PN_TOOL_TMP:-$PN_TMP}/tool_old" -v NF_="${PN_TOOL_TMP:-$PN_TMP}/tool_new" \
		-v ALL="$_all" -v TNL="$_tnl" -v ONL="$_onl" -v NNL="$_nnl" '
		function slurp(f,   line, s, first) {
			s = ""; first = 1
			while ((getline line < f) > 0) {
				if (!first) s = s "\n"
				s = s line
				first = 0
			}
			close(f)
			return s
		}
		BEGIN {
			hay = slurp(P)
			old = slurp(OF_)
			rp  = slurp(NF_)
			if (TNL == 1) hay = hay "\n"
			if (ONL == 1) old = old "\n"
			if (NNL == 1) rp  = rp  "\n"

			cnt = 0; pos = 1
			while ((i = index(substr(hay, pos), old)) > 0) {
				cnt++
				pos = pos + i - 1 + length(old)
			}
			if (cnt == 0) {
				printf "edit: old_text not found in %s\n", P > "/dev/stderr"
				exit 1
			}
			if (cnt > 1 && ALL != "true") {
				printf "edit: old_text matches %d times in %s; set replace_all to replace all\n", cnt, P > "/dev/stderr"
				exit 1
			}
			out = ""; pos = 1
			while ((i = index(substr(hay, pos), old)) > 0) {
				out = out substr(hay, pos, i - 1) rp
				pos = pos + i - 1 + length(old)
			}
			out = out substr(hay, pos)
			printf "%s", out > OUTF
			close(OUTF)
			printf "edited %s (%d replacement%s)\n", P, cnt, (cnt > 1 ? "s" : "")
		}
	'; then
		rm -f "$_tmpf"
		return 1
	fi
	if ! mv "$_tmpf" "$_p"; then
		rm -f "$_tmpf"
		printf 'edit: failed to replace %s\n' "$_p"
		return 1
	fi
}

# tool_exec — run a command through a POSIX shell. By default waits for
# completion; if the timeout expires the command keeps running in the
# background and its result is delivered later as <background-result>.
# background=true starts it in the background immediately.
tool_exec() {
	_a=$1
	_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	json_get command "$_tmp/tool_cmd" "$_a"
	if [ ! -s "$_tmp/tool_cmd" ]; then printf 'exec: missing command\n'; return 1; fi
	_cmd=$(cat "$_tmp/tool_cmd")
	json_bind "$_a" _t timeout n _bgflag background f
	case "$_t" in '' | *[!0-9-]*) _t=-1 ;; esac
	if [ "$_t" -lt 0 ] 2>/dev/null; then _t="${PONY_EXEC_TIMEOUT:-120}"; fi
	case "$_t" in '' | *[!0-9]*) _t=120 ;; esac
	_max="${PONY_EXEC_MAX:-262144}"
	if [ "$_bgflag" = 1 ]; then
		_job=$(bg_start "$_cmd" "$PWD") || {
			printf 'exec: failed to start background job\n'
			return 1
		}
		bg_dir_set
		printf 'started in the background: id=%s\noutput: %s\nIts result will arrive as a <background-result kind="shell" id="%s"> message when it finishes, even after your turn ends. Do other work or end your turn; do not poll or run it again. Use the cancel tool with ids=["%s"] to stop it.\n' \
			"$_job" "$PN_BG_DIR_PATH/$_job/out" "$_job" "$_job"
		return 0
	fi
	_job=$(bg_start "$_cmd" "$PWD") || {
		printf 'exec: failed to start command\n'
		return 1
	}
	bg_dir_set
	_jobdir="$PN_BG_DIR_PATH/$_job"
	pn_now_ms_set
	_t0=$PN_NOW_MS
	_tms=$((_t * 1000))
	_delay=0.01
	while [ ! -f "$_jobdir/rc" ]; do
		if [ "$_tms" -gt 0 ]; then
			pn_now_ms_set
			if [ $((PN_NOW_MS - _t0)) -ge "$_tms" ]; then
				_out="$_jobdir/out"
				[ -f "$_out" ] || : > "$_out"
				# Scrub a private copy: the job may still be appending to
				# $_out, and replacing that file in place would lose output.
				_scrub_out="${PN_TOOL_TMP:-$PN_TMP}/exec_timeout_out"
				cp "$_out" "$_scrub_out" 2>/dev/null || : > "$_scrub_out"
				secrets_scrub_file "$_scrub_out"
				head -c "$_max" "$_scrub_out"
				rm -f "$_scrub_out" 2>/dev/null || :
				printf '\n[command still running after %ss; moved to the background: id=%s]\nIts result will arrive as a <background-result kind="shell" id="%s"> message when it finishes, even after your turn ends. Do other work or end your turn; do not poll or run it again. Use the cancel tool with ids=["%s"] to stop it.\n' \
					"$_t" "$_job" "$_job" "$_job"
				return 0
			fi
		fi
		sleep "$_delay" 2>/dev/null || sleep 1
		case "$_delay" in
			0.01) _delay=0.02 ;;
			0.02) _delay=0.05 ;;
		esac
	done
	_rc=$(cat "$_jobdir/rc" 2>/dev/null)
	case "$_rc" in '' | *[!0-9]*) _rc=1 ;; esac
	_out="$_jobdir/out"
	[ -f "$_out" ] || : > "$_out"
	secrets_scrub_file "$_out"
	head -c "$_max" "$_out"
	if [ "$_rc" -ne 0 ]; then
		printf '\n[exit code %s]' "$_rc"
	fi
	rm -rf "$_jobdir" 2>/dev/null || :
	return "$_rc"
}

# ---------------------------------------------------------------------------
# local secret store (request_secret) and background/deferred jobs

secrets_dir() {
	printf '%s' "${PONY_SECRETS_DIR:-${PONY_DATA_DIR:-${PONY_HOME:-${PN_TMP:-/tmp}}}/secrets}"
}

# _secrets_paths — set _sp_global/_sp_project without subshells.
_secrets_paths() {
	_sp_dir=${PONY_SECRETS_DIR:-${PONY_DATA_DIR:-${PONY_HOME:-${PN_TMP:-/tmp}}}/secrets}
	pn_slug_set "$PWD"
	_sp_global=$_sp_dir/global.env
	_sp_project=$_sp_dir/project-$PN_SLUG.env
}

secrets_global_file() { _secrets_paths; printf '%s' "$_sp_global"; }
secrets_project_file() { _secrets_paths; printf '%s' "$_sp_project"; }

secrets_file_for_scope() {
	_secrets_paths
	case "${1:-project}" in
		global | Global) printf '%s' "$_sp_global" ;;
		*)               printf '%s' "$_sp_project" ;;
	esac
}

secrets_get_from_file_set() {
	_sgf_f=$1
	_sgf_n=$2
	_sgv_val=""
	[ -f "$_sgf_f" ] || return 1
	while IFS= read -r _sgf_l || [ -n "$_sgf_l" ]; do
		case "$_sgf_l" in
			"$_sgf_n="*) _sgv_val=${_sgf_l#*=}; return 0 ;;
		esac
	done < "$_sgf_f"
	return 1
}

secrets_get_from_file() {
	secrets_get_from_file_set "$1" "$2" || return 1
	printf '%s' "$_sgv_val"
}

# secrets_find NAME — prints "scope<TAB>value" when the secret is set in the
# environment, global file or project file (project wins; env counts as env).
secrets_find() {
	_sf_name=$1
	eval "_sf_set=\${$_sf_name+x}"
	if [ "$_sf_set" = x ]; then
		eval "_sf_val=\${$_sf_name-}"
		printf 'env\t%s' "$_sf_val"
		return 0
	fi
	_secrets_paths
	if secrets_get_from_file_set "$_sp_project" "$_sf_name"; then
		printf 'project\t%s' "$_sgv_val"
		return 0
	fi
	if secrets_get_from_file_set "$_sp_global" "$_sf_name"; then
		printf 'global\t%s' "$_sgv_val"
		return 0
	fi
	return 1
}

# secrets_export_all — export variables from global + project secret files.
# An already-exported environment variable wins; otherwise project overrides
# global (same precedence as secrets_find).
secrets_export_all() {
	_secrets_paths
	_sea_skip=""
	for _sea_f in "$_sp_global" "$_sp_project"; do
		[ -f "$_sea_f" ] || continue
		while IFS= read -r _sea_l || [ -n "$_sea_l" ]; do
			case "$_sea_l" in
				'' | '#'*) continue ;;
				*=*)
					_sea_k=${_sea_l%%=*}
					case "$_sea_k" in
						[A-Za-z_][A-Za-z0-9_]*) ;;
						*) continue ;;
					esac
					eval "_sea_set=\${$_sea_k+x}"
					if [ "$_sea_set" = x ]; then
						case " $_sea_skip " in
							*" $_sea_k "*) ;;
							*) _sea_skip="$_sea_skip $_sea_k" ;;
						esac
					fi
					;;
			esac
		done < "$_sea_f"
	done
	for _sea_f in "$_sp_global" "$_sp_project"; do
		[ -f "$_sea_f" ] || continue
		while IFS= read -r _sea_l || [ -n "$_sea_l" ]; do
			case "$_sea_l" in
				'' | '#'*) continue ;;
				*=*)
					_sea_k=${_sea_l%%=*}
					_sea_v=${_sea_l#*=}
					case "$_sea_k" in
						[A-Za-z_][A-Za-z0-9_]*) ;;
						*) continue ;;
					esac
					case " $_sea_skip " in
						*" $_sea_k "*) continue ;;
					esac
					export "$_sea_k=$_sea_v" 2>/dev/null || :
					;;
			esac
		done < "$_sea_f"
	done
	return 0
}

# secrets_scrub_file FILE — best-effort replace secret values with ***.
secrets_scrub_file() {
	_ssf_file=$1
	[ -f "$_ssf_file" ] || return 0
	_secrets_paths
	_ssf_g=$_sp_global
	_ssf_p=$_sp_project
	[ -f "$_ssf_g" ] || [ -f "$_ssf_p" ] || return 0
	_ssf_tmp=$(mktemp "${_ssf_file}.XXXXXX" 2>/dev/null) || return 0
	if LC_ALL=C awk -v GFILE="$_ssf_g" -v PFILE="$_ssf_p" -f "$PN_AWK/secrets-scrub.awk" \
		"$_ssf_file" > "$_ssf_tmp" 2>/dev/null && mv "$_ssf_tmp" "$_ssf_file"; then
		return 0
	fi
	rm -f "$_ssf_tmp" 2>/dev/null
	return 0
}

secrets_write() {
	_sw_file=$1
	_sw_name=$2
	_sw_val=$3
	case "$_sw_name" in '' | [0-9]* | *[!A-Za-z0-9_]*) return 1 ;; esac
	case "$_sw_val" in *"$PN_NL"* | *"$(printf '\r')"*) return 1 ;; esac
	pn_path_dir "$_sw_file"
	( umask 077 && mkdir -p "$PN_DIR" ) 2>/dev/null || return 1
	_sw_tmp=$(mktemp "${_sw_file}.XXXXXX" 2>/dev/null) || return 1
	{
		if [ -f "$_sw_file" ]; then
			LC_ALL=C awk -v n="$_sw_name" 'index($0, n "=") != 1 { print }' "$_sw_file" || exit 1
		fi
		printf '%s=%s\n' "$_sw_name" "$_sw_val"
	} > "$_sw_tmp" || {
		rm -f "$_sw_tmp" 2>/dev/null
		return 1
	}
	chmod 600 "$_sw_tmp" 2>/dev/null || :
	if ! mv "$_sw_tmp" "$_sw_file"; then
		rm -f "$_sw_tmp" 2>/dev/null
		return 1
	fi
	return 0
}

bg_dir_set() {
	PN_BG_DIR_PATH=${PONY_BG_DIR:-${PONY_DATA_DIR:-${PONY_HOME:-${PN_TMP:-/tmp}}}/bg}
}

pn_bg_dir() {
	bg_dir_set
	printf '%s' "$PN_BG_DIR_PATH"
}

bg_prune() {
	bg_dir_set
	_bp_base=$PN_BG_DIR_PATH
	_bp_keep="${PONY_BG_KEEP:-50}"
	case "$_bp_keep" in '' | *[!0-9]* | 0) _bp_keep=50 ;; esac
	[ -d "$_bp_base" ] || return 0
	_ls=$(ls -1t "$_bp_base" 2>/dev/null | tail -n +"$((_bp_keep + 1))")
	[ -n "$_ls" ] || return 0
	printf '%s\n' "$_ls" | while IFS= read -r _bp_id; do
		[ -n "$_bp_id" ] || continue
		[ -f "$_bp_base/$_bp_id/notified" ] && rm -rf "$_bp_base/$_bp_id" 2>/dev/null
	done
}

# bg_start COMMAND WORKDIR — start a detached shell command. The wrapper tracks
# child pid, output and exit code under $PONY_BG_DIR/<bg_id>/. Prints the id.
bg_start() {
	_bg_bc=$1
	_bg_bwd=${2:-$PWD}
	bg_dir_set
	_bg_base=$PN_BG_DIR_PATH
	( umask 077 && mkdir -p "$_bg_base" ) 2>/dev/null || {
		printf 'bg: cannot create %s\n' "$_bg_base"
		return 1
	}
	_bg_id=""
	_bg_try=0
	while :; do
		_bg_id="bg_$(pn_rand_id)$(pn_rand_id)"
		[ -e "$_bg_base/$_bg_id" ] || break
		_bg_try=$((_bg_try + 1))
		[ "$_bg_try" -ge 10 ] && return 1
	done
	_bg_dir="$_bg_base/$_bg_id"
	( umask 077 && mkdir -p "$_bg_dir" ) || return 1
	printf '%s' "$_bg_bc" > "$_bg_dir/command"
	printf '%s' "$_bg_bwd" > "$_bg_dir/cwd"
	printf '%s' "${PN_SESSION_NAME:-}" > "$_bg_dir/session"
	# persisted sessions are identified by their file; ephemeral/no-session
	# runs use the pony process id so unrelated processes never cross-collect
	printf '%s' "${PN_SESSION_FILE:-~$$}" > "$_bg_dir/session_file"
	date -u +%Y-%m-%dT%H:%M:%SZ > "$_bg_dir/created" 2>/dev/null || :
	_bg_sh="${PONY_EXEC_SHELL:-/bin/sh}"
	_bg_max="${PONY_EXEC_MAX:-262144}"
	_bg_owner=$$
	(
		export PONY_BG_OWNER="$_bg_owner"
		cd "$_bg_bwd" 2>/dev/null || {
			printf 'bg: bad workdir: %s\n' "$_bg_bwd" > "$_bg_dir/out"
			printf '127\n' > "$_bg_dir/rc"
			exit 0
		}
		secrets_export_all 2>/dev/null || :
		_bg_rcf="$_bg_dir/rc.cmd.$$"
		rm -f "$_bg_rcf" 2>/dev/null || :
		(
			"$_bg_sh" -c "$_bg_bc" </dev/null 2>&1
			printf '%s\n' "$?" > "$_bg_rcf"
		) | LC_ALL=C awk -v max="$_bg_max" "$PN_CAP_AWK" > "$_bg_dir/out"
		_bg_rc=""
		[ -f "$_bg_rcf" ] && _bg_rc=$(cat "$_bg_rcf" 2>/dev/null)
		rm -f "$_bg_rcf" 2>/dev/null || :
		case "$_bg_rc" in '' | *[!0-9]*) _bg_rc=1 ;; esac
		if [ ! -f "$_bg_dir/rc" ]; then
			_bg_rctmp=$(mktemp "$_bg_dir/rc.XXXXXX" 2>/dev/null) || _bg_rctmp=""
			if [ -n "$_bg_rctmp" ]; then
				printf '%s\n' "$_bg_rc" > "$_bg_rctmp" && mv "$_bg_rctmp" "$_bg_dir/rc" || \
					rm -f "$_bg_rctmp" 2>/dev/null
			fi
		fi
	) >/dev/null 2>&1 &
	printf '%s\n' "$!" > "$_bg_dir/pid"
	bg_prune
	printf '%s' "$_bg_id"
	return 0
}

# bg_session_pending — inspect current-session background jobs. Sets
# PN_BG_PENDING=1 while any matching job is still running, and PN_BG_READY=1
# when at least one finished job has not been collected yet.
bg_session_pending() {
	PN_BG_PENDING=0
	PN_BG_READY=0
	bg_dir_set
	[ -d "$PN_BG_DIR_PATH" ] || return 0
	for _bsp_dir in "$PN_BG_DIR_PATH"/bg_*; do
		[ -d "$_bsp_dir" ] || continue
		[ -f "$_bsp_dir/notified" ] && continue
		_bsp_sess=""
		IFS= read -r _bsp_sess < "$_bsp_dir/session" 2>/dev/null || :
		[ "$_bsp_sess" = "${PN_SESSION_NAME:-}" ] || continue
		_bsp_sfile=""
		IFS= read -r _bsp_sfile < "$_bsp_dir/session_file" 2>/dev/null || :
		[ "$_bsp_sfile" = "${PN_SESSION_FILE:-~$$}" ] || continue
		if [ -f "$_bsp_dir/rc" ]; then
			PN_BG_READY=1
		else
			PN_BG_PENDING=1
		fi
	done
	return 0
}

# bg_collect — append <background-result> messages for completed jobs of the
# current session that were not reported yet. Sets PN_BG_COLLECTED and
# PN_BG_EVENTS (newline-separated "id exit=rc command" summaries).
bg_collect() {
	PN_BG_COLLECTED=0
	PN_BG_EVENTS=""
	bg_dir_set
	_base=$PN_BG_DIR_PATH
	[ -d "$_base" ] || return 0
	for _bc_dir in "$_base"/bg_*; do
		[ -d "$_bc_dir" ] || continue
		[ -f "$_bc_dir/notified" ] && continue
		[ -f "$_bc_dir/rc" ] || continue
		_bc_sess=""
		IFS= read -r _bc_sess < "$_bc_dir/session" 2>/dev/null || :
		[ "$_bc_sess" = "${PN_SESSION_NAME:-}" ] || continue
		_bc_sfile=""
		IFS= read -r _bc_sfile < "$_bc_dir/session_file" 2>/dev/null || :
		[ "$_bc_sfile" = "${PN_SESSION_FILE:-~$$}" ] || continue
		pn_path_base "$_bc_dir"; _bc_id=$PN_BASE
		_bc_rc=""
		IFS= read -r _bc_rc < "$_bc_dir/rc" 2>/dev/null || :
		case "$_bc_rc" in '' | *[!0-9]*) _bc_rc=1 ;; esac
		: > "$_bc_dir/notified"
		[ -f "$_bc_dir/out" ] || : > "$_bc_dir/out"
		secrets_scrub_file "$_bc_dir/out"
		_bc_content=$(printf '<background-result kind="shell" id="%s" exit="%s">\n' "$_bc_id" "$_bc_rc"; head -c "${PONY_BG_OUTPUT_MAX:-8192}" "$_bc_dir/out" 2>/dev/null; printf '\n</background-result>')
		_bc_esc=$(printf '%s' "$_bc_content" | json_esc)
		msg_append "{\"role\":\"user\",\"content\":\"$_bc_esc\"}"
		_bc_cmd=$(pn_preview "$_bc_dir/command" 80 2>/dev/null) || _bc_cmd=""
		_bc_ev="$_bc_id exit=$_bc_rc${_bc_cmd:+ $_bc_cmd}"
		PN_BG_EVENTS="${PN_BG_EVENTS}${PN_BG_EVENTS:+$PN_NL}$_bc_ev"
		PN_BG_COLLECTED=$((PN_BG_COLLECTED + 1))
	done
	return 0
}

# bg_cancel_id ID — stop a running background job; prints an opencode-like
# status line. Cancelled jobs do not emit a <background-result> notification.
bg_cancel_id() {
	_bci_id=$1
	case "$_bci_id" in '' | *[!A-Za-z0-9_-]*) _bci_id="" ;; esac
	bg_dir_set
	_base=$PN_BG_DIR_PATH
	if [ -z "$_bci_id" ] || [ ! -d "$_base/$_bci_id" ]; then
		printf 'No running background work with id %s.\n' "${_bci_id:-<empty>}"
		return 0
	fi
	_bci_dir="$_base/$_bci_id"
	if [ -f "$_bci_dir/rc" ]; then
		: > "$_bci_dir/notified"
		[ -f "$_bci_dir/out" ] && secrets_scrub_file "$_bci_dir/out"
		printf '%s had already finished.\n' "$_bci_id"
		return 0
	fi
	for _bci_f in child pid; do
		[ -f "$_bci_dir/$_bci_f" ] || continue
		_bci_p=$(cat "$_bci_dir/$_bci_f" 2>/dev/null)
		case "$_bci_p" in '' | *[!0-9]*) continue ;; esac
		pn_kill_tree "$_bci_p" TERM
	done
	sleep 0.05 2>/dev/null || :
	for _bci_f in child pid; do
		[ -f "$_bci_dir/$_bci_f" ] || continue
		_bci_p=$(cat "$_bci_dir/$_bci_f" 2>/dev/null)
		case "$_bci_p" in '' | *[!0-9]*) continue ;; esac
		pn_kill_tree "$_bci_p" KILL
	done
	if [ ! -f "$_bci_dir/rc" ]; then
		_bci_rctmp=$(mktemp "$_bci_dir/rc.XXXXXX" 2>/dev/null) || _bci_rctmp=""
		if [ -n "$_bci_rctmp" ]; then
			printf '143\n' > "$_bci_rctmp" && mv "$_bci_rctmp" "$_bci_dir/rc" || \
				rm -f "$_bci_rctmp" 2>/dev/null
		fi
	fi
	: > "$_bci_dir/notified"
	printf 'Cancelled %s.\n' "$_bci_id"
	return 0
}

# tool_request_secret — store a named secret in the local secret store.
tool_request_secret() {
	_a=$1
	json_bind "$_a" _rs_name name s _rs_reason reason s _rs_scope scope s
	[ -n "$_rs_scope" ] || _rs_scope=project
	case "$_rs_name" in
		'' | [0-9]* | *[!A-Z0-9_]*) printf 'request_secret: invalid environment variable name: %s\n' "${_rs_name:-<empty>}"; return 1 ;;
	esac
	case "$_rs_scope" in project | global) ;; *) printf 'request_secret: invalid scope: %s\n' "$_rs_scope"; return 1 ;; esac
	if _rs_found=$(secrets_find "$_rs_name"); then
		_rs_sc=${_rs_found%%"$PN_TAB"*}
		printf '%s is already set (%s scope) and available in shell commands.\n' "$_rs_name" "$_rs_sc"
		return 0
	fi
	_rs_val=""
	_rs_tt="${PONY_SECRET_TTY:-/dev/tty}"
	if [ -r "$_rs_tt" ] && [ -w "$_rs_tt" ] && ( : > "$_rs_tt" ) 2>/dev/null; then
		[ -n "$_rs_reason" ] && printf 'Secret %s needed: %s\n' "$_rs_name" "$_rs_reason" > "$_rs_tt" 2>/dev/null
		printf 'Enter %s: ' "$_rs_name" > "$_rs_tt" 2>/dev/null
		_rs_saved=""
		if command -v stty >/dev/null 2>&1; then
			_rs_saved=$(stty -g < "$_rs_tt" 2>/dev/null) || _rs_saved=""
			stty -echo < "$_rs_tt" 2>/dev/null || :
		fi
		IFS= read -r _rs_val < "$_rs_tt" || _rs_val=""
		[ -n "$_rs_saved" ] && stty "$_rs_saved" < "$_rs_tt" 2>/dev/null
		[ -n "$_rs_saved" ] || stty echo < "$_rs_tt" 2>/dev/null || :
		printf '\n' > "$_rs_tt" 2>/dev/null
	elif [ -n "${PONY_SECRET_INPUT:-}" ] && [ -r "$PONY_SECRET_INPUT" ]; then
		IFS= read -r _rs_val < "$PONY_SECRET_INPUT" || _rs_val=""
	fi
	if [ -z "$_rs_val" ]; then
		printf 'request_secret: %s is not set; provide it interactively or set %s in the environment\n' "$_rs_name" "$_rs_name"
		return 1
	fi
	_rs_file=$(secrets_file_for_scope "$_rs_scope")
	if ! secrets_write "$_rs_file" "$_rs_name" "$_rs_val"; then
		printf 'request_secret: failed to store %s\n' "$_rs_name"
		return 1
	fi
	printf '%s is now set (%s scope) and available in shell commands.\n' "$_rs_name" "$_rs_scope"
	return 0
}

# tool_glob — glob file search (ISO C glob subset, ** aware, capped).
tool_glob() {
	_a=$1
	json_bind "$_a" _gl_pat pattern s _gl_path path s _gl_hid hidden f _gl_lim limit n
	[ -n "$_gl_pat" ] || { printf 'glob: missing pattern\n'; return 1; }
	[ -n "$_gl_path" ] || _gl_path="."
	[ -d "$_gl_path" ] || { printf 'glob: not a directory: %s\n' "$_gl_path"; return 1; }
	_tool_agents_path "$_gl_path"
	_gl_def="${PONY_GLOB_LIMIT:-100}"
	_gl_max="${PONY_GLOB_MAX:-1000}"
	case "$_gl_lim" in '' | -*) _gl_lim=$_gl_def ;; esac
	[ "$_gl_lim" -ge 1 ] 2>/dev/null || _gl_lim=$_gl_def
	[ "$_gl_lim" -gt "$_gl_max" ] && _gl_lim=$_gl_max
	_gl_scan="${PONY_GLOB_SCAN_MAX:-50000}"
	_gl_prune=0
	if [ "$_gl_hid" = 0 ]; then
		case "$_gl_pat" in
			.* | */.?*) _gl_prune=0 ;;
			*) _gl_prune=1 ;;
		esac
	fi
	(
		cd "$_gl_path" 2>/dev/null || exit 1
		if [ "$_gl_prune" = 1 ]; then
			find . \( -type d -name '.*' ! -name '.' -prune \) -o -type f -print 2>/dev/null |
				LC_ALL=C awk -f "$PN_AWK/glob-match.awk" \
					-v PATTERN="$_gl_pat" -v PREFIX="$_gl_path" \
					-v HIDDEN="$_gl_hid" -v LIMIT="$_gl_lim" -v SCANMAX="$_gl_scan"
		else
			find . -type f -print 2>/dev/null | \
				LC_ALL=C awk -f "$PN_AWK/glob-match.awk" \
					-v PATTERN="$_gl_pat" -v PREFIX="$_gl_path" \
					-v HIDDEN="$_gl_hid" -v LIMIT="$_gl_lim" -v SCANMAX="$_gl_scan"
		fi
	)
}

# tool_patch — apply opencode/apply_patch-style patch (validated before write).
tool_patch() {
	_a=$1
	_pt_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	_pt_file="$_pt_tmp/patch.txt"
	json_get patchText "$_pt_file" "$_a"
	if [ ! -s "$_pt_file" ]; then printf 'patch: missing patchText\n'; return 1; fi
	pn_file_size "$_pt_file"; _pt_sz=$PN_SIZE
	_pt_max="${PONY_PATCH_MAX:-262144}"
	if [ "${_pt_sz:-0}" -gt "$_pt_max" ]; then
		printf 'patch: patchText too large (%s > %s bytes)\n' "$_pt_sz" "$_pt_max"
		return 1
	fi
	_pt_out="$_pt_tmp/patch_out"
	rm -rf "$_pt_out"
	mkdir -p "$_pt_out" || { printf 'patch: cannot create staging dir\n'; return 1; }
	_pt_man="$_pt_tmp/patch.manifest"
	_pt_sum="$_pt_tmp/patch.summary"
	_pt_err="$_pt_tmp/patch.err"
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/patch-apply.awk" \
		-v PATCHFILE="$_pt_file" -v OUTDIR="$_pt_out" -v MANIFEST="$_pt_man" \
		-v FILEMAX="${PONY_PATCH_FILE_MAX:-4194304}" \
		> "$_pt_sum" 2> "$_pt_err"
	_pt_rc=$?
	if [ "$_pt_rc" -ne 0 ]; then
		[ -s "$_pt_sum" ] && cat "$_pt_sum"
		[ -s "$_pt_err" ] && cat "$_pt_err"
		return 1
	fi
	while IFS="$PN_TAB" read -r _pt_op _pt_path _pt_tf _pt_extra; do
		[ -n "$_pt_op" ] || continue
		_tool_agents_path "$_pt_path"
		case "$_pt_op" in
			W)
				[ -n "$_pt_path" ] && [ -f "$_pt_tf" ] || { printf 'patch: bad manifest entry\n'; return 1; }
				pn_path_dir "$_pt_path"
				mkdir -p "$PN_DIR" 2>/dev/null || { printf 'patch: cannot create directory for %s\n' "$_pt_path"; return 1; }
				cat "$_pt_tf" > "$_pt_path" 2>/dev/null || { printf 'patch: cannot write %s\n' "$_pt_path"; return 1; }
				rm -f "$_pt_tf" 2>/dev/null || :
				;;
			D)
				rm -f -- "$_pt_path" 2>/dev/null || { printf 'patch: cannot delete %s\n' "$_pt_path"; return 1; }
				;;
		esac
	done < "$_pt_man"
	cat "$_pt_sum"
	return 0
}

# tool_todowrite — normalize/store todos and persist them in session meta.
tool_todowrite() {
	_a=$1
	_td_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	_td_json="$_td_tmp/todos.json"
	_td_msg="$_td_tmp/todos.msg"
	_td_err="$_td_tmp/todos.err"
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/todos.awk" \
		-v MODE=set -v INFILE="$_a" -v OUT="$_td_json" \
		-v MAX="${PONY_TODO_MAX:-100}" > "$_td_msg" 2> "$_td_err"
	_td_rc=$?
	if [ "$_td_rc" -ne 0 ]; then
		[ -s "$_td_msg" ] && cat "$_td_msg"
		[ -s "$_td_err" ] && cat "$_td_err"
		return 1
	fi
	_td_norm=""
	IFS= read -r _td_norm < "$_td_json" 2>/dev/null || :
	printf '%s' "$_td_norm" > "$PN_TMP/todos.json"
	if command -v session_meta_set >/dev/null 2>&1; then
		session_meta_set todos "$_td_norm" 2>/dev/null || :
	fi
	cat "$_td_msg"
	return 0
}

# todos_load — restore todos from the active session meta into $PN_TMP.
todos_load() {
	: > "$PN_TMP/todos.json" 2>/dev/null || :
	[ -n "${PN_SESSION_FILE:-}" ] && [ -f "$PN_SESSION_FILE" ] || return 0
	_tl_js=""
	json_bind_first "$PN_SESSION_FILE" _tl_js todos s
	[ -n "$_tl_js" ] && printf '%s' "$_tl_js" > "$PN_TMP/todos.json"
	return 0
}

# todos_prompt — inject the todo list into the system prompt.
todos_prompt() {
	[ -s "$PN_TMP/todos.json" ] || return 0
	_tp_lines=$(LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/todos.awk" \
		-v MODE=show -v INFILE="$PN_TMP/todos.json" 2>/dev/null)
	[ -n "$_tp_lines" ] || return 0
	printf '\n\n## Todos\n\nCurrent todo list (update with todowrite when status changes):\n\n%s\n' "$_tp_lines"
}

# pn_http_download URL OUT ERR TIMEOUT ACCEPT CAP — fetch with curl or wget
# (bounded size when supported; always truncates the result to CAP bytes).
# Returns 0 on success (including curl exit 63 = max-filesize reached).
pn_http_download() {
	_hd_url=$1
	_hd_out=$2
	_hd_err=$3
	_hd_t=$4
	_hd_accept=$5
	_hd_cap=$6
	_hd_ua="Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; OpenCode-User/1.0; +https://opencode.ai"
	_hd_rc=0
	: > "$_hd_out"
	if pn_have curl; then
		set -- -fsSL --max-time "$_hd_t" --max-redirs 10 -A "$_hd_ua"
		[ -n "$_hd_cap" ] && [ "$_hd_cap" -gt 0 ] 2>/dev/null && set -- "$@" --max-filesize "$_hd_cap"
		[ -n "$_hd_accept" ] && set -- "$@" -H "Accept: $_hd_accept"
		set -- "$@" -o "$_hd_out" "$_hd_url"
		curl "$@" 2> "$_hd_err" || _hd_rc=$?
		if [ "$_hd_rc" -eq 63 ] && [ -s "$_hd_out" ]; then _hd_rc=0; fi
	elif pn_have wget; then
		set -- -q -O "$_hd_out" --tries=1 --timeout="$_hd_t" --user-agent="$_hd_ua"
		[ -n "$_hd_accept" ] && set -- "$@" --header="Accept: $_hd_accept"
		set -- "$@" "$_hd_url"
		wget "$@" 2> "$_hd_err" || _hd_rc=$?
	else
		return 127
	fi
	if [ "$_hd_rc" -eq 0 ] && [ -n "$_hd_cap" ] && [ "$_hd_cap" -gt 0 ] 2>/dev/null; then
		pn_file_size "$_hd_out"; _hd_sz=$PN_SIZE
		if [ "$_hd_sz" -gt "$_hd_cap" ]; then
			head -c "$_hd_cap" "$_hd_out" > "$_hd_out.cap" && mv "$_hd_out.cap" "$_hd_out"
		fi
	fi
	return "$_hd_rc"
}

# tool_webfetch — fetch HTTP(S) URL with curl/wget, convert HTML to text.
tool_webfetch() {
	_a=$1
	json_bind "$_a" _wf_url url s _wf_fmt format s _wf_t timeout n
	[ -n "$_wf_url" ] || { printf 'webfetch: missing url\n'; return 1; }
	case "$_wf_url" in
		[hH][tT][tT][pP]://* | [hH][tT][tT][pP][sS]://*) ;;
		*) printf 'webfetch: URL must use http:// or https://\n'; return 1 ;;
	esac
	# Credentials live in the authority (before the first path/query/fragment);
	# an '@' in the path or query string is perfectly valid.
	_wf_rest=${_wf_url#*://}
	_wf_auth=${_wf_rest%%[/?#]*}
	case "$_wf_auth" in
		*@*) printf 'webfetch: URL must not include credentials\n'; return 1 ;;
	esac
	[ -n "$_wf_fmt" ] || _wf_fmt=markdown
	case "$_wf_fmt" in text | markdown | html) ;; *) printf 'webfetch: invalid format: %s\n' "$_wf_fmt"; return 1 ;; esac
	case "$_wf_t" in '' | -*) _wf_t="${PONY_WEBFETCH_TIMEOUT:-30}" ;; esac
	[ "$_wf_t" -lt 1 ] 2>/dev/null && _wf_t="${PONY_WEBFETCH_TIMEOUT:-30}"
	[ "$_wf_t" -gt 120 ] && _wf_t=120
	_wf_max="${PONY_WEBFETCH_MAX:-131072}"
	_wf_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	_wf_out="$_wf_tmp/webfetch.out"
	_wf_err="$_wf_tmp/webfetch.err"
	case "$_wf_fmt" in
		markdown) _wf_accept="text/markdown, text/plain;q=0.9, text/html;q=0.8, */*;q=0.1" ;;
		text)     _wf_accept="text/plain, text/markdown;q=0.9, text/html;q=0.8, */*;q=0.1" ;;
		html)     _wf_accept="text/html, application/xhtml+xml, text/plain;q=0.8, */*;q=0.1" ;;
	esac
	_wf_cap=$((_wf_max * 4))
	_wf_rc=0
	pn_http_download "$_wf_url" "$_wf_out" "$_wf_err" "$_wf_t" "$_wf_accept" "$_wf_cap" || _wf_rc=$?
	if [ "$_wf_rc" -eq 127 ]; then
		printf 'webfetch: no curl or wget found\n'
		return 1
	fi
	if [ "$_wf_rc" -ne 0 ]; then
		_wf_e=$(head -c 300 "$_wf_err" 2>/dev/null | tr '\n\r' '  ')
		printf 'webfetch failed: %s\n' "${_wf_e:-network error $_wf_rc}"
		return 1
	fi
	if [ "$_wf_fmt" != html ] && [ -s "$_wf_out" ]; then
		if head -c 1024 "$_wf_out" 2>/dev/null | tr 'A-Z' 'a-z' | grep -qE '<html|<!doctype|<body|<head|<div|<p>'; then
			LC_ALL=C awk -f "$PN_AWK/html2text.awk" "$_wf_out" > "$_wf_out.txt" 2>/dev/null && mv "$_wf_out.txt" "$_wf_out"
		fi
	fi
	pn_file_size "$_wf_out"; _wf_sz=$PN_SIZE
	pn_trunc "$_wf_out" "$_wf_max"
	cat "$_wf_out" 2>/dev/null
	if [ "${_wf_sz:-0}" -gt "$_wf_max" ]; then
		printf '\n... [truncated: %s bytes total]\n' "$_wf_sz"
	elif [ -s "$_wf_out" ]; then
		pn_ends_nl "$_wf_out" || printf '\n'
	fi
	return 0
}

# tool_websearch — query DuckDuckGo HTML (or PONY_WEBSEARCH_URL template).
tool_websearch() {
	_a=$1
	_ws_q=$(json_get query "" "$_a")
	[ -n "$_ws_q" ] || { printf 'websearch: missing query\n'; return 1; }
	_ws_enc=$(printf '%s' "$_ws_q" | LC_ALL=C awk -f "$PN_AWK/urlencode.awk")
	_ws_tmpl=${PONY_WEBSEARCH_URL:-}
	[ -n "$_ws_tmpl" ] || _ws_tmpl='https://html.duckduckgo.com/html/?q={query}'
	case "$_ws_tmpl" in
		*'{query}'*)
			_ws_pre=${_ws_tmpl%%\{query\}*}
			_ws_post=${_ws_tmpl#*\{query\}}
			_ws_url="${_ws_pre}${_ws_enc}${_ws_post}"
			;;
		*) _ws_url=$_ws_tmpl ;;
	esac
	_ws_t="${PONY_WEBSEARCH_TIMEOUT:-30}"
	case "$_ws_t" in '' | *[!0-9]* | 0) _ws_t=30 ;; esac
	[ "$_ws_t" -gt 120 ] && _ws_t=120
	_ws_max="${PONY_WEBSEARCH_MAX:-5}"
	case "$_ws_max" in '' | *[!0-9]* | 0) _ws_max=5 ;; esac
	[ "$_ws_max" -gt 20 ] && _ws_max=20
	_ws_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	_ws_out="$_ws_tmp/websearch.html"
	_ws_err="$_ws_tmp/websearch.err"
	_ws_cap="${PONY_WEBSEARCH_MAX_BYTES:-1048576}"
	case "$_ws_cap" in '' | *[!0-9]* | 0) _ws_cap=1048576 ;; esac
	_ws_rc=0
	pn_http_download "$_ws_url" "$_ws_out" "$_ws_err" "$_ws_t" "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1" "$_ws_cap" || _ws_rc=$?
	if [ "$_ws_rc" -eq 127 ]; then
		printf 'websearch: no curl or wget found\n'
		return 1
	fi
	if [ "$_ws_rc" -ne 0 ]; then
		_ws_e=$(head -c 300 "$_ws_err" 2>/dev/null | tr '\n\r' '  ')
		case "$_ws_e" in
			*429*) printf 'Web search rate limited (HTTP 429)\n' ;;
			*401*) printf 'Web search authentication failed (HTTP 401)\n' ;;
			*) printf 'websearch failed: %s\n' "${_ws_e:-network error $_ws_rc}" ;;
		esac
		return 1
	fi
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/websearch-parse.awk" \
		-v MAX="$_ws_max" "$_ws_out" 2>/dev/null | \
		LC_ALL=C awk -v max="${PONY_TOOL_RESULT_MAX:-262144}" "$PN_CAP_AWK"
	return 0
}

# tool_cancel — cancel running background jobs by ids (array or single id).
tool_cancel() {
	_a=$1
	_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	_ids=$(LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/json-array-strings.awk" \
		-v KEY=ids -v INFILE="$_a" 2>/dev/null)
	if [ -z "$_ids" ]; then
		_one=$(json_get id "" "$_a")
		[ -n "$_one" ] && _ids=$_one
	fi
	if [ -z "$_ids" ]; then
		printf 'cancel: missing ids\n'
		return 1
	fi
	printf '%s\n' "$_ids" | while IFS= read -r _cid; do
		[ -n "$_cid" ] || continue
		bg_cancel_id "$_cid"
	done
	return 0
}

# tool_session_interrupt — send SIGINT to another running pony session.
tool_session_interrupt() {
	_a=$1
	_si_sid=$(json_get sessionID "" "$_a")
	if [ -z "$_si_sid" ]; then printf 'session_interrupt: missing sessionID\n'; return 1; fi
	_si_file=$(session_resolve_path "$_si_sid" 2>/dev/null) || {
		printf 'session_interrupt: session not found: %s\n' "$_si_sid"
		return 1
	}
	_si_id=${_si_file##*/}
	_si_id=${_si_id%.output.jsonl}
	if [ "$_si_id" = "${PN_SESSION_NAME:-}" ]; then
		printf 'session_interrupt: cannot interrupt the current session\n'
		return 1
	fi
	_si_pidf="$_si_file.pid"
	if [ ! -f "$_si_pidf" ]; then
		printf 'session_interrupt: no running pony process for session %s\n' "$_si_id"
		return 1
	fi
	_si_pid=$(cat "$_si_pidf" 2>/dev/null)
	case "$_si_pid" in '' | *[!0-9]*) printf 'session_interrupt: invalid pid file for %s\n' "$_si_id"; return 1 ;; esac
	if ! kill -0 "$_si_pid" 2>/dev/null || ! session_pid_is_pony "$_si_pid" 2>/dev/null; then
		rm -f "$_si_pidf" 2>/dev/null
		printf 'session_interrupt: no running pony process for session %s\n' "$_si_id"
		return 1
	fi
	if ! kill -INT "$_si_pid" 2>/dev/null; then
		printf 'session_interrupt: failed to interrupt session %s\n' "$_si_id"
		return 1
	fi
	printf 'Interrupted session %s (pid %s).\n' "$_si_id" "$_si_pid"
	return 0
}

# tool_session_search — search session titles/messages (bounded).
tool_session_search() {
	_a=$1
	json_bind "$_a" _ss_q query s _ss_scope scope s _ss_dir directory s \
		_ss_sid sessionID s _ss_lim limit n
	[ -n "$_ss_scope" ] || _ss_scope=project
	case "$_ss_scope" in project | all) ;; *) printf 'session_search: invalid scope: %s\n' "$_ss_scope"; return 1 ;; esac
	if [ -n "$_ss_q" ]; then
		[ "$_ss_lim" -ge 1 ] 2>/dev/null || _ss_lim="${PONY_SESSION_SEARCH_LIMIT:-5}"
		[ "$_ss_lim" -gt 20 ] && _ss_lim=20
	else
		[ "$_ss_lim" -ge 1 ] 2>/dev/null || _ss_lim=20
		[ "$_ss_lim" -gt 100 ] && _ss_lim=100
	fi
	_ss_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	_ss_list="$_ss_tmp/session_list.txt"
	: > "$_ss_list"
	_ss_files="$_ss_tmp/session_files.txt"
	ls -1t "$PONY_SESSIONS_DIR"/*.output.jsonl 2>/dev/null | head -n "${PONY_SESSION_SEARCH_MAX_FILES:-1000}" > "$_ss_files"
	if [ -z "$_ss_q" ]; then
		while IFS= read -r _ss_f; do
			[ -f "$_ss_f" ] || continue
			LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/session-list.awk" \
				-v WIDTH=60 -v PAD=0 "$_ss_f" > "$_ss_tmp/session.slrow" 2>/dev/null
			IFS="$PN_US" read -r _ss_cwd _ss_created _ss_cnt _ss_prev < "$_ss_tmp/session.slrow" 2>/dev/null || :
			if [ "$_ss_scope" = project ] && [ "$_ss_cwd" != "$PWD" ]; then continue; fi
			if [ -n "$_ss_dir" ]; then
				case "$_ss_cwd" in
					"$_ss_dir" | "$_ss_dir"/*) ;;
					*) continue ;;
				esac
			fi
			_ss_id=${_ss_f##*/}
			_ss_id=${_ss_id%.output.jsonl}
			if [ -n "$_ss_sid" ]; then
				case "$_ss_id" in
					"$_ss_sid"*) ;;
					*) continue ;;
				esac
			fi
			_ss_mt=$(pn_mtime "$_ss_f")
			_ss_upd=$(pn_fmt_utc "$_ss_mt")
			[ -n "$_ss_prev" ] || _ss_prev="—"
			printf 'session %s | %s | %s | %s msgs\n' "$_ss_id" "$_ss_prev" "$_ss_upd" "$_ss_cnt" >> "$_ss_list"
		done < "$_ss_files"
		head -n "$_ss_lim" "$_ss_list"
		[ -s "$_ss_list" ] || printf 'No sessions found.\n'
		return 0
	fi
	_ss_res="$_ss_tmp/session_search.txt"
	_ss_maxb="${PONY_SESSION_SEARCH_MAX_BYTES:-4194304}"
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/session-search.awk" \
		-v QUERY="$_ss_q" -v LISTFILE="$_ss_files" -v SCOPE="$_ss_scope" \
		-v CWD="$PWD" -v DIR="$_ss_dir" -v SID="$_ss_sid" \
		-v MAXBYTES="$_ss_maxb" -v MAXMSG=5000 > "$_ss_res" 2>/dev/null
	if [ ! -s "$_ss_res" ]; then
		printf 'No matching sessions found.\n'
		return 0
	fi
	LC_ALL=C awk -F "$PN_TAB" -v LIMIT="$_ss_lim" '
		{
			sid = $1
			if (!(sid in score)) { order[++n] = sid; score[sid] = 0; title[sid] = $4 }
			score[sid] += $3
			if (sn[sid] < 3) {
				k = ++sn[sid]
				key = sid SUBSEP k
				idx[key] = $2; snip[key] = $5
			}
		}
		END {
			for (i = 1; i <= n; i++)
				for (j = i + 1; j <= n; j++)
					if (score[order[j]] > score[order[i]]) {
						t = order[i]; order[i] = order[j]; order[j] = t
					}
			shown = 0
			for (i = 1; i <= n && shown < LIMIT; i++) {
				sid = order[i]
				shown++
				print "session " sid " | " (title[sid] == "" ? "-" : title[sid]) " | score " score[sid]
				for (k = 1; k <= sn[sid]; k++) {
					key = sid SUBSEP k
					if (idx[key] == 0) print "  title: " snip[key]
					else print "  [" idx[key] "] " snip[key]
				}
			}
		}
	' "$_ss_res"
	return 0
}

# tool_session_read — read a bounded message window from a session file.
tool_session_read() {
	_a=$1
	json_bind "$_a" _sr_sid sessionID s _sr_anchor messageID n \
		_sr_dir direction s _sr_lim limit n _sr_full full f
	if [ -z "$_sr_sid" ]; then printf 'session_read: missing sessionID\n'; return 1; fi
	_sr_file=$(session_resolve_path "$_sr_sid" 2>/dev/null) || {
		printf 'session_read: session not found: %s\n' "$_sr_sid"
		return 1
	}
	_sr_id=${_sr_file##*/}
	_sr_id=${_sr_id%.output.jsonl}
	[ "${_sr_anchor:-0}" -ge 1 ] 2>/dev/null || _sr_anchor=""
	[ -n "$_sr_dir" ] || _sr_dir=around
	case "$_sr_dir" in around | before | after) ;; *) printf 'session_read: invalid direction: %s\n' "$_sr_dir"; return 1 ;; esac
	[ "$_sr_lim" -ge 1 ] 2>/dev/null || _sr_lim="${PONY_SESSION_READ_LIMIT:-7}"
	[ "$_sr_lim" -gt 50 ] && _sr_lim=50
	_sr_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	pn_file_size "$_sr_file"; _sr_fsz=$PN_SIZE
	_sr_fmax="${PONY_SESSION_READ_MAX_BYTES:-16777216}"
	if [ "$_sr_fsz" -gt "$_sr_fmax" ]; then
		printf 'session_read: session file too large (%s > %s bytes)\n' "$_sr_fsz" "$_sr_fmax"
		return 1
	fi
	_sr_out="$_sr_tmp/session_read.out"
	_sr_err="$_sr_tmp/session_read.err"
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/session-read.awk" \
		-v SID="$_sr_id" -v ANCHOR="$_sr_anchor" -v DIRECTION="$_sr_dir" \
		-v LIMIT="$_sr_lim" -v FULL="$_sr_full" -v MSGMAX=1000 \
		"$_sr_file" > "$_sr_out" 2> "$_sr_err"
	_sr_rc=$?
	if [ "$_sr_rc" -ne 0 ]; then
		cat "$_sr_err" 2>/dev/null
		return "$_sr_rc"
	fi
	_sr_max="${PONY_SESSION_READ_MAX:-20000}"
	pn_file_size "$_sr_out"; _sr_sz=$PN_SIZE
	if [ "$_sr_sz" -gt "$_sr_max" ]; then
		pn_trunc "$_sr_out" "$_sr_max"
		cat "$_sr_out"
		printf '\n... [truncated: %s bytes total]\n' "$_sr_sz"
	else
		cat "$_sr_out"
	fi
	return 0
}

# tool_message — append a message.created event to self or another session.
tool_message() {
	_a=$1
	json_bind "$_a" _tm_target target s _tm_text text s _tm_from from s
	[ -n "$_tm_text" ] || { printf 'message: missing text\n'; return 1; }
	[ -n "$_tm_target" ] || _tm_target=self
	[ -n "$_tm_from" ] || _tm_from=${PN_SESSION_NAME:-agent}
	json_esc_str "$_tm_text"; _tm_te=$PN_JSON_ESC
	json_esc_str "$_tm_from"; _tm_fe=$PN_JSON_ESC
	_tm_ev="{\"event\":\"message.created\",\"from\":\"$_tm_fe\",\"data\":\"$_tm_te\"}"
	if ! session_send_event "$_tm_target" "$_tm_ev"; then
		printf 'message: failed to send to %s\n' "$_tm_target"
		return 1
	fi
	printf 'sent message to %s (%s)\n' "$_tm_target" "$_tm_ev"
}

# tool_globals — read/update internal PONY_* runtime variables.
tool_globals() {
	_a=$1
	json_bind "$_a" _pg_act action s _pg_nm name s _pg_val value s
	[ -n "$_pg_act" ] || { printf 'globals: missing action\n'; return 1; }
	_pg_norm() {
		_pg_u=$(printf '%s' "$1" | tr 'a-z' 'A-Z')
		case "$_pg_u" in
			PONY_*) ;;
			*) _pg_u=PONY_$_pg_u ;;
		esac
		case "$_pg_u" in
			PONY_*) ;;
			*) printf 'globals: invalid variable: %s\n' "$1"; return 1 ;;
		esac
		case "$_pg_u" in
			*[!A-Z0-9_]*) printf 'globals: invalid variable: %s\n' "$1"; return 1 ;;
		esac
		_pg_name=$_pg_u
		return 0
	}
	case "$_pg_act" in
		list)
			{
				pn_print_exported_pony_env
				if [ -f "$PN_TMP/global_names" ]; then
					while IFS= read -r _pg_n; do
						[ -n "$_pg_n" ] || continue
						[ "$_pg_n" = PONY_API_KEY ] && continue
						eval "_pg_s=\${$_pg_n+x}"
						[ "$_pg_s" = x ] || continue
						eval "_pg_v=\${$_pg_n-}"
						pn_export_line "$_pg_n" "$_pg_v"
					done < "$PN_TMP/global_names"
				fi
			} | LC_ALL=C sort -u
			;;
		get)
			[ -n "$_pg_nm" ] || { printf 'globals: missing name\n'; return 1; }
			_pg_norm "$_pg_nm" || return 1
			pn_vars_show "$_pg_name"
			return $?
			;;
		set)
			[ -n "$_pg_nm" ] || { printf 'globals: missing name\n'; return 1; }
			_pg_norm "$_pg_nm" || return 1
			case "$_pg_name" in
				PONY_MODE)
					if command -v mode_set >/dev/null 2>&1; then mode_set "$_pg_val" || return 1; else PONY_MODE=$_pg_val; fi ;;
				PONY_MODEL)
					if command -v config_switch_model >/dev/null 2>&1; then config_switch_model "$_pg_val" || return 1; else PONY_MODEL=$_pg_val; fi ;;
				PONY_VARIANT)
					if command -v config_switch_variant >/dev/null 2>&1; then config_switch_variant "$_pg_val" || return 1; else PONY_VARIANT=$_pg_val; fi ;;
				PONY_PROVIDER)
					if command -v config_switch_provider >/dev/null 2>&1; then config_switch_provider "$_pg_val" || return 1; else PONY_PROVIDER=$_pg_val; fi ;;
				PONY_TITLE)
					if command -v session_rename >/dev/null 2>&1; then session_rename "$_pg_val" || return 1; else PONY_TITLE=$_pg_val; fi ;;
				PONY_MAX_ITER) limit_set_field max-iter "$_pg_val" || return 1 ;;
				PONY_MAX_TOOL_CALLS) limit_set_field max-tool-calls "$_pg_val" || return 1 ;;
				PONY_MAX_TOKENS_IN) limit_set_field max-tokens-in "$_pg_val" || return 1 ;;
				PONY_MAX_TOKENS_OUT) limit_set_field max-tokens-out "$_pg_val" || return 1 ;;
				*)
					eval "$(pn_export_line "$_pg_name" "$_pg_val")" || return 1
					export "$_pg_name" 2>/dev/null || :
					;;
			esac
			if [ "$_pg_name" != PONY_API_KEY ] && [ -n "${PN_TMP:-}" ] && [ -d "$PN_TMP" ]; then
				grep -Fxq -- "$_pg_name" "$PN_TMP/global_names" 2>/dev/null || \
					printf '%s\n' "$_pg_name" >> "$PN_TMP/global_names" 2>/dev/null || :
			fi
			eval "_pg_out=\${$_pg_name-}"
			pn_export_line "$_pg_name" "$_pg_out"
			;;
		unset)
			[ -n "$_pg_nm" ] || { printf 'globals: missing name\n'; return 1; }
			_pg_norm "$_pg_nm" || return 1
			unset "$_pg_name" 2>/dev/null || :
			if [ -f "$PN_TMP/global_names" ]; then
				LC_ALL=C awk -v n="$_pg_name" '$0 != n' "$PN_TMP/global_names" > "$PN_TMP/global_names.tmp" 2>/dev/null && \
					mv "$PN_TMP/global_names.tmp" "$PN_TMP/global_names" 2>/dev/null || \
					rm -f "$PN_TMP/global_names.tmp" 2>/dev/null
			fi
			printf 'unset %s\n' "$_pg_name"
			;;
		*)
			printf 'globals: unknown action: %s\n' "$_pg_act"
			return 1
			;;
	esac
	return 0
}

# tool_pony — access pony runtime controls (reload, model/variant/provider/
# mode switching, session title, status, lists).
tool_pony() {
	_a=$1
	json_bind "$_a" _act action s _val value s
	# Command form: accept internal slash-command syntax without interrupting
	# the current turn (e.g. {"action":"command","value":"/variant high"}).
	if [ "$_act" = command ] || [ "$_act" = cmd ]; then
		_pc_cmd=$_val
		case "$_pc_cmd" in
			/*) ;;
			*)  _pc_cmd="/$_pc_cmd" ;;
		esac
		case "$_pc_cmd" in
			*" "*) _pc_val=${_pc_cmd#* } ;;
			*)     _pc_val="" ;;
		esac
		_pc_cmd=${_pc_cmd%% *}
		case "$_pc_cmd" in
			/reload)          _act=reload ;;
			/compact)         _act=compact ;;
			/model)           _act=model; _val=$_pc_val ;;
			/models)          _act=models ;;
			/variant)         _act=variant; _val=$_pc_val ;;
			/variants)        _act=variants ;;
			/provider)        _act=provider; _val=$_pc_val ;;
			/providers)       _act=providers ;;
			/mode)            _act=mode; _val=$_pc_val ;;
			/limit)           _act=limit; _val=$_pc_val ;;
			/plan)            _act=mode; _val=plan ;;
			/build)           _act=mode; _val=build ;;
			/btw)             _act=mode; _val=btw ;;
			/title | /rename) _act=title; _val=$_pc_val ;;
			/send)            _act=send; _val=$_pc_val ;;
			/ps)              _act=ps ;;
			/status)          _act=status ;;
			/stats)           _act=stats ;;
			/tools)           _act=tools ;;
			/system)          _act=system ;;
			/skills)          _act=skills ;;
			/params)          _act=params ;;
			/vars)            _act=vars; _val=$_pc_val ;;
			/revert)          _act=revert; _val=$_pc_val ;;
			*)
				printf 'pony: unknown internal command: %s\n' "$_pc_cmd"
				return 1
				;;
		esac
	fi
	case "$_act" in
		status)
			pn_export_line PONY_COMPACT "${PONY_COMPACT:-auto}"
			pn_export_line PONY_INPUT_FILE "${PONY_INPUT_FILE:-}"
			pn_export_line PONY_MODE "${PONY_MODE:-build}"
			pn_export_line PONY_MODEL "$PONY_MODEL"
			pn_export_line PONY_MODEL_CONTEXT "${PONY_MODEL_CONTEXT:-${PN_MODEL_CTX:-0}}"
			pn_export_line PONY_PID "${PONY_PID:-$$}"
			pn_export_line PONY_PROVIDER "$PONY_PROVIDER"
			pn_export_line PONY_SESSION "${PN_SESSION_NAME:-}"
			pn_export_line PONY_SESSION_DIR "$PWD"
			pn_export_line PONY_OUTPUT_FILE "${PONY_OUTPUT_FILE:-${PN_SESSION_FILE:-}}"
			pn_export_line PONY_TITLE "${PONY_TITLE:-}"
			pn_export_line PONY_VARIANT "${PONY_VARIANT:-}"
			pn_export_line PONY_VERSION "${PONY_VERSION:-$PN_VERSION}"
			;;
		reload)
			if ! config_reload; then
				printf 'reload failed\n'
				return 1
			fi
			set -- $PN_TOOLS_ENABLED
			printf 'reloaded: models=%s providers=%s tools=%s skills=%s\n' \
				"$(pn_count_lines "$PN_TMP/modelreg")" \
				"$(pn_count_lines "$PN_TMP/provreg")" \
				"$#" "$(pn_count_lines "$PN_TMP/skills.tsv")"
			;;
		model)
			if [ -z "$_val" ]; then printf 'pony: missing value for model\n'; return 1; fi
			if ! pn_switch_run config_switch_model "$_val"; then printf 'model switch failed\n'; return 1; fi
			pn_report_switch
			;;
		variant)
			if [ -z "$_val" ]; then printf 'pony: missing value for variant\n'; return 1; fi
			if ! pn_switch_run config_switch_variant "$_val"; then printf 'variant switch failed\n'; return 1; fi
			pn_report_switch
			;;
		compact)
			if [ "${PN_IN_AGENT_TURN:-0}" = 1 ]; then
				PN_COMPACT_PENDING=1
				printf 'compaction queued\n'
			else
				compact_run
				_pc_rc=$?
				PN_INTERRUPTED=0
				return "$_pc_rc"
			fi
			;;
		stats)
			_pc_est=$(compact_context_estimate)
			_pc_ctx=$(compact_ctx_limit)
			printf 'mode:     %s\ntools:    %s\nmodel:    %s (wire %s)\nprovider: %s (%s)\nbase:     %s\nsession:  %s\nmessages: %s\ncontext:  ~%s / %s tokens\ncompact:  %s\n' \
				"${PONY_MODE:-build}" "$(tool_names)" "${PONY_MODEL}${PONY_VARIANT:+#$PONY_VARIANT}" \
				"${PN_MODEL_WIRE:-$PONY_MODEL}" "$PONY_PROVIDER" "${PN_PROVIDER_KIND:-?}" "$(llm_url)" \
				"${PN_SESSION_NAME:--}" "$(msg_count)" "$_pc_est" "$_pc_ctx" "${PONY_COMPACT:-auto}"
			printf 'tokens in: %s\ntokens out: %s\nsteps: %s\ntool calls: %s\n' \
				"${PN_LAST_IN_TOKENS:-0}" "${PN_LAST_OUT_TOKENS:-0}" \
				"${PN_ITER:-0}" "${PN_TOOL_CALLS_TOTAL:-0}"
			limits_show
			;;
		tools)
			for _pc_t in $(tool_names); do printf '%s\n' "$_pc_t"; done
			;;
		system)
			llm_system_prompt
			;;
		provider)
			if [ -z "$_val" ]; then printf 'pony: missing value for provider\n'; return 1; fi
			if ! pn_switch_run config_switch_provider "$_val"; then printf 'provider switch failed\n'; return 1; fi
			pn_report_switch
			;;
		mode)
			if [ -z "$_val" ]; then printf 'pony: missing value for mode\n'; return 1; fi
			if ! pn_switch_run mode_set "$_val"; then printf 'mode switch failed\n'; return 1; fi
			pn_report_switch
			;;
		limit)
			if [ -z "$_val" ]; then
				limits_show_env
				return 0
			fi
			_tp_f=0
			case $- in *f*) _tp_f=1 ;; esac
			set -f
			set -- $_val
			[ "$_tp_f" = 1 ] || set +f
			if [ "$#" -ge 2 ]; then
				_lf_f=$1; _lf_v=$2
			else
				case "$1" in
					off | none | unlimited | 0)
						_lf_f=off; _lf_v=off ;;
					*)
						_lf_f=max-iter; _lf_v=$1 ;;
				esac
			fi
			_pc_lbefore=$(pn_switch_snapshot)
			case "$_lf_f" in
				off | none | unlimited | 0)
					limit_set_field max-tokens-in off
					limit_set_field max-tokens-out off
					limit_set_field max-tool-calls off
					limit_set_field max-iter off
					;;
				*)
					if ! limit_set_field "$_lf_f" "$_lf_v"; then
						printf 'limit switch failed\n'
						return 1
					fi
					;;
			esac
			PN_SWITCH_REPORT=$(pn_switch_changes "$_pc_lbefore" "$(pn_switch_snapshot)")
			pn_report_switch
			;;
		send)
			if [ -z "$_val" ]; then printf 'pony: usage: /send <session_id/index> <event_json>\n'; return 1; fi
			_pc_sid=${_val%% *}
			_pc_ev=${_val#* }
			if [ "$_pc_ev" = "$_val" ] || [ -z "$_pc_ev" ]; then
				printf 'pony: usage: /send <session_id/index> <event_json>\n'
				return 1
			fi
			if ! session_send_event "$_pc_sid" "$_pc_ev"; then
				printf 'pony: send failed\n'
				return 1
			fi
			printf 'sent event to %s\n' "$_pc_sid"
			;;
		ps)
			pn_ps_report
			;;
		title)
			if [ -z "$_val" ]; then
				pn_export_line PONY_TITLE "${PONY_TITLE:-}"
				return 0
			fi
			if ! session_rename "$_val"; then printf 'title change failed\n'; return 1; fi
			pn_export_line PONY_TITLE "$PONY_TITLE"
			;;
		vars)
			pn_vars_show "$_val"
			;;
		revert)
			session_revert "${_val:-1}"
			;;
		models)    config_list_models ;;
		providers) config_list_providers ;;
		variants)  config_list_variants ;;
		skills)    skills_list ;;
		params)
			model_params_write "${PN_TOOL_TMP:-$PN_TMP}/tool_params.json" 2>/dev/null || printf '{}\n' > "${PN_TOOL_TMP:-$PN_TMP}/tool_params.json"
			printf 'model: %s%s\nparams: %s\n' \
				"$PONY_MODEL" "${PONY_VARIANT:+#$PONY_VARIANT}" \
				"$(cat "${PN_TOOL_TMP:-$PN_TMP}/tool_params.json" 2>/dev/null)"
			;;
		*)
			printf 'pony: unknown action: %s\n' "${_act:-<empty>}"
			return 1
			;;
	esac
}

# tool_skill — progressive disclosure entry point for skills.
# Default action loads SKILL.md; list/read/run access bundled resources on demand.
tool_skill() {
	_a=$1
	json_bind "$_a" _sk id s _sk_name name s _sk_act action s \
		_sk_file path s _sk_file2 file s _sk_res resource s \
		_sk_script script s _sk_args args s
	[ -n "$_sk" ] || _sk=$_sk_name
	if [ -z "$_sk" ]; then printf 'skill: missing id\n'; return 1; fi
	[ -n "$_sk_file" ] || _sk_file=$_sk_file2
	[ -n "$_sk_file" ] || _sk_file=$_sk_res
	if [ -z "$_sk_act" ]; then
		if [ -n "$_sk_script" ]; then
			_sk_act=run
		elif [ -n "$_sk_file" ]; then
			_sk_act=read
		else
			_sk_act=load
		fi
	fi
	case "$_sk_act" in
		load | get | activate | read-skill)
			if ! skill_get "$_sk"; then
				printf 'skill not found: %s\n' "$_sk"
				return 1
			fi
			;;
		list | ls | resources)
			skill_resources "$_sk"
			;;
		read | cat | open)
			if [ -z "$_sk_file" ]; then
				printf 'skill: missing resource path for action=read\n'
				return 1
			fi
			skill_read "$_sk" "$_sk_file"
			;;
		run | exec | execute)
			[ -n "$_sk_script" ] || _sk_script=$_sk_file
			if [ -z "$_sk_script" ]; then
				printf 'skill: missing script path for action=run\n'
				return 1
			fi
			skill_run "$_sk" "$_sk_script" "$_sk_args"
			;;
		*)
			printf 'skill: unknown action: %s\n' "$_sk_act"
			return 1
			;;
	esac
}

# tool_ls
tool_ls() {
	_a=$1
	_p=$(json_get path "" "$_a")
	[ -n "$_p" ] || _p="."
	if [ ! -d "$_p" ]; then printf 'ls: not a directory: %s\n' "$_p"; return 1; fi
	_tool_agents_path "$_p"
	ls -la "$_p" | LC_ALL=C awk -v max="${PONY_TOOL_RESULT_MAX:-262144}" "$PN_CAP_AWK"
}

# tool_grep — rc 1 (no matches) is a success with a note.
# PONY_IGNORE entries: "dir/**" excludes that directory, anything else is
# a file glob to skip (mapped onto grep --exclude-dir / --exclude when grep
# supports them — GNU grep and busybox grep do). Output is capped while grep
# runs so a huge match set cannot fill the temp filesystem.
tool_grep() {
	_a=$1
	json_bind "$_a" _pat pattern s _p path s
	if [ -z "$_pat" ]; then printf 'grep: missing pattern\n'; return 1; fi
	[ -n "$_p" ] || _p="."
	_tool_agents_path "$_p"
	_tmp="${PN_TOOL_TMP:-$PN_TMP}"
	_max="${PONY_TOOL_RESULT_MAX:-262144}"
	_rcfile="$_tmp/grep.rc"
	_resfile="$_tmp/tool_result"
	: > "$_rcfile"
	if [ -z "${PN_GREP_EXCL_CHECKED:-}" ]; then
		if grep --help 2>&1 | grep -q -- '--exclude-dir'; then
			PN_GREP_EXCL=1
		else
			PN_GREP_EXCL=0
		fi
		PN_GREP_EXCL_CHECKED=1
	fi
	_ign=0
	if [ -n "${PONY_IGNORE:-}" ] && [ "$PN_GREP_EXCL" = 1 ]; then
		_ign=1
	fi
	if [ "$_ign" = 1 ]; then
		set -- -rnI
		_had_f=0
		case $- in *f*) _had_f=1 ;; esac
		set -f
		for _ig in $PONY_IGNORE; do
			case "$_ig" in
				*'/**') set -- "$@" "--exclude-dir=${_ig%/**}" ;;
				*)      set -- "$@" "--exclude=$_ig" ;;
			esac
		done
		[ "$_had_f" = 1 ] || set +f
		( grep "$@" -e "$_pat" "$_p" 2>/dev/null; printf '%s\n' "$?" > "$_rcfile" ) |
			LC_ALL=C awk -v max="$_max" "$PN_CAP_AWK" > "$_resfile"
	else
		( grep -rnI -e "$_pat" "$_p" 2>/dev/null; printf '%s\n' "$?" > "$_rcfile" ) |
			LC_ALL=C awk -v max="$_max" "$PN_CAP_AWK" > "$_resfile"
	fi
	_rc=$(cat "$_rcfile" 2>/dev/null)
	case "$_rc" in '' | *[!0-9]*) _rc=1 ;; esac
	head -c "$_max" "$_resfile"
	if [ "$_rc" -eq 1 ]; then
		printf '[no matches]'
		return 0
	fi
	if [ "$_rc" -gt 1 ]; then return "$_rc"; fi
	return 0
}
