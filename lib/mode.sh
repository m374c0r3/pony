# mode.sh — plan / build modes (opencode-style).
#
#   build (default): full toolset, agent may modify files.
#   plan           : read-only analysis/planning; write/edit tools are
#                    disabled and prompts/plan.md is appended to the system
#                    prompt. exec stays available for read-only inspection.
#   btw            : side-question mode; no tools, answer is not persisted
#                    into the session (prompts/btw.md is appended).
#
# PONY_MODE holds the active mode; PONY_MODE is the config/CLI/env knob.
# Switching mode at runtime re-generates the tool schemas.

mode_validate() {
	case "$1" in
		build | plan | btw) return 0 ;;
		*) return 1 ;;
	esac
}

# mode_init NAME — validate and set the active mode (used at startup).
mode_init() {
	if ! mode_validate "$1"; then
		pn_die "unknown mode: $1 (expected build|plan|btw)"
	fi
	PONY_MODE=$1
	pn_export_pony_env
}

# mode_set NAME — runtime switch from the TUI; refreshes tool schemas.
mode_set() {
	if ! mode_validate "$1"; then
		pn_warn "unknown mode: $1 (expected build|plan|btw)"
		return 1
	fi
	PONY_MODE=$1
	PN_RT_MODE_SET=1
	tools_finalize
	pn_export_pony_env
	return 0
}

# mode_toggle — cycle build -> plan -> btw -> build; prints the new mode.
mode_toggle() {
	case "${PONY_MODE:-build}" in
		build) mode_set plan || return 1 ;;
		plan)  mode_set btw || return 1 ;;
		*)     mode_set build || return 1 ;;
	esac
	printf '%s' "$PONY_MODE"
	return 0
}

# mode_prompt_file — prompt path for the active non-build mode.
mode_prompt_file() {
	case "${PONY_MODE:-build}" in
		plan) _pf="${PONY_PLAN_PROMPT_FILE:-$PN_HOME/prompts/plan.md}" ;;
		btw)  _pf="${PONY_BTW_PROMPT_FILE:-$PN_HOME/prompts/btw.md}" ;;
		*)    return 0 ;;
	esac
	[ -f "$_pf" ] && printf '%s' "$_pf"
	return 0
}
