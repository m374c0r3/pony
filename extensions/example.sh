# extensions/example.sh — example extension.
#
# Any *.sh in $PONY_HOME/extensions/ and .pony/extensions/ is sourced
# automatically (alphabetical order). An extension is plain sh: it registers
# tools, defines hooks, or extends configuration.

# ── `now` tool: current time ────────────────────────────────────────────────
tool_register now \
	"Print the current date and time in UTC." \
	'{"type":"object","properties":{},"required":[]}'

tool_now() {
	date -u '+%Y-%m-%d %H:%M:%S UTC'
}

# ── hooks: log tool calls and model failures ───────────────────────────────
# Available hooks are documented in config/pony.conf. Hooks are synchronous
# shell functions: keep them fast/non-blocking and treat them as trusted code.
hook_tool_post() { # NAME RC
	_log_dir="${PONY_DATA_DIR:-${PONY_HOME:-$HOME/.pony}}"
	mkdir -p "$_log_dir" 2>/dev/null
	printf '%s\t%s\t%s\n' "$(date +%s)" "$1" "$2" >> "$_log_dir/tool-calls.log"
}

hook_model_error() { # STAGE CODE HTTP DETAIL
	_log_dir="${PONY_DATA_DIR:-${PONY_HOME:-$HOME/.pony}}"
	mkdir -p "$_log_dir" 2>/dev/null
	printf '%s\tmodel-error\t%s\t%s\t%s\n' \
		"$(date +%s)" "$2" "$3" "$4" >> "$_log_dir/model-errors.log"
}

hook_session() { # ACTION ID
	_log_dir="${PONY_DATA_DIR:-${PONY_HOME:-$HOME/.pony}}"
	mkdir -p "$_log_dir" 2>/dev/null
	printf '%s\tsession\t%s\t%s\n' "$(date +%s)" "$1" "$2" >> "$_log_dir/sessions.log"
}
