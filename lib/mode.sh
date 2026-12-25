# mode.sh — plan / build modes (opencode-style).

mode_validate() {
	case "$1" in
		build | plan | btw) return 0 ;;
		*) return 1 ;;
	esac
}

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
	pn_state_save_session
	return 0
}

mode_toggle() {
	case "${PONY_MODE:-build}" in
		build) mode_set plan || return 1 ;;
		plan)  mode_set btw || return 1 ;;
		*)     mode_set build || return 1 ;;
	esac
	printf '%s' "$PONY_MODE"
	return 0
}
