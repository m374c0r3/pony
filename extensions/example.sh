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

# ── hook: log every tool call ───────────────────────────────────────────────
hook_tool_post() { # NAME RC
	_log_dir="${PONY_DATA_DIR:-${PONY_HOME:-$HOME/.pony}}"
	mkdir -p "$_log_dir" 2>/dev/null
	printf '%s\t%s\t%s\n' "$(date +%s)" "$1" "$2" >> "$_log_dir/tool-calls.log"
}
