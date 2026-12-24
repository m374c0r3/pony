# config.sh — configuration via source/include.
#
# The whole config system is plain POSIX sh:
#
#   1. built-in defaults (config_defaults)
#   2. $PONY_HOME/pony.conf        (global, sourced)
#   3. ./.pony/pony.conf            (project, sourced, wins over global)
#   4. -c FILE                            (extra, sourced after the above)
#   5. extensions: $PONY_HOME/extensions/*.sh,
#      .pony/extensions/*.sh, $PONY_EXTENSIONS
#   6. environment overrides (PONY_* present in the environment)
#   7. CLI overrides (--model, --provider, ...)
#   8. config_resolve: provider/model registries -> effective values
#   9. tools_finalize + hook_init (+ tools_finalize again)
#
# Every config file is sourced, so it may contain anything sh can: variables,
# functions, hooks, custom tool registration, and `include` for composition:
#
#   include "profiles/llamacpp.conf"   # relative to the INCLUDING file's dir
#   include "../shared/team.conf"
#   include "extensions"               # a directory -> all its *.sh in order
#
# include() guards against cycles and keeps a per-file directory stack so
# nested includes resolve relative paths correctly. Plain `.` / `source` also
# work (resolved against cwd) if you prefer.

# _conf_canon_path PATH — canonicalize PATH into _conf_canon (dir + basename)
# using shell parameter expansion and cd/PWD builtins; no dirname/basename forks.
_conf_canon_path() {
	_ccp_path=$1
	case "$_ccp_path" in
		*/*) _ccp_dir=${_ccp_path%/*}; _ccp_base=${_ccp_path##*/} ;;
		*)   _ccp_dir=.; _ccp_base=$_ccp_path ;;
	esac
	[ -n "$_ccp_dir" ] || _ccp_dir=/
	_ccp_old=$PWD
	cd "$_ccp_dir" 2>/dev/null || { cd "$_ccp_old" 2>/dev/null || :; return 1; }
	_ccp_abs=$PWD
	cd "$_ccp_old" 2>/dev/null || :
	_conf_canon="$_ccp_abs/$_ccp_base"
	return 0
}

# include [FILE|DIR] — source a config file or all *.sh of a directory.
include() {
	case "$1" in
		"") pn_warn "include: empty target"; return 1 ;;
	esac
	case "$1" in
		/*) _inc_path=$1 ;;
		*)  _inc_path="${PONY_CONF_DIR:-$PWD}/$1" ;;
	esac

	if [ -d "$_inc_path" ]; then
		for _inc_f in "$_inc_path"/*.sh; do
			[ -f "$_inc_f" ] || continue
			include "$_inc_f"
		done
		return 0
	fi

	if [ ! -f "$_inc_path" ]; then
		pn_warn "include: not found: $_inc_path"
		return 1
	fi

	# canonical path for cycle detection (also handles aliases like ./x and
	# dir/../x); directory and basename canonicalization needs no readlink -f
	_conf_canon_path "$_inc_path" || {
		pn_warn "include: cannot resolve: $_inc_path"
		return 1
	}
	_inc_canon=$_conf_canon
	case "$_PN_CONF_VISITED" in
		*"$PN_NL$_inc_canon$PN_NL"*) return 0 ;;
	esac
	_PN_CONF_VISITED="${_PN_CONF_VISITED}${_inc_canon}${PN_NL}"

	# Save caller state in THIS function call's positional parameters: they
	# are restored automatically on return and are not clobbered by recursive
	# include calls (unlike global _prev_dir/_prev_file variables).
	set -- "$1" "${PONY_CONF_DIR:-}" "${PONY_CONF_FILE:-}" "$_inc_canon"
	case "$4" in
		*/*) PONY_CONF_DIR=${4%/*}; [ -n "$PONY_CONF_DIR" ] || PONY_CONF_DIR=/ ;;
		*)   PONY_CONF_DIR=. ;;
	esac
	PONY_CONF_FILE=$4
	# shellcheck disable=SC1090
	. "$4"
	PONY_CONF_DIR=$2
	PONY_CONF_FILE=$3
	return 0
}

# alias, for people who think in terms of `source`
source_conf() { include "$1"; }

# source one top-level config file with its dir set.
_conf_source() { # FILE
	[ -f "$1" ] || return 0
	_conf_canon_path "$1" || return 0
	_inc_canon=$_conf_canon
	set -- "$1" "${PONY_CONF_DIR:-}" "${PONY_CONF_FILE:-}" "$_inc_canon"
	case "$4" in
		*/*) PONY_CONF_DIR=${4%/*}; [ -n "$PONY_CONF_DIR" ] || PONY_CONF_DIR=/ ;;
		*)   PONY_CONF_DIR=. ;;
	esac
	PONY_CONF_FILE=$4
	# shellcheck disable=SC1090
	. "$4"
	PONY_CONF_DIR=$2
	PONY_CONF_FILE=$3
}

config_defaults() {
	# paths
	: "${PONY_HOME:=$HOME/.pony}"
	: "${PONY_DATA_DIR:=$PONY_HOME}"
	: "${PONY_SESSIONS_DIR:=$PONY_DATA_DIR/sessions}"
	: "${PONY_INPUT_FILE:=${PN_TMP:-/tmp}/input.jsonl}"
	: "${PONY_INPUT_POLL_INTERVAL:=10}" # seconds; input/event poll interval

	# agent mode: build (all tools) | plan (read-only planning)
	: "${PONY_MODE:=build}"
	: "${PONY_PLAN_PROMPT_FILE:=$PN_HOME/prompts/plan.md}"
	: "${PONY_PLAN_DISABLE_TOOLS:=write edit patch}"
	: "${PONY_BTW_PROMPT_FILE:=$PN_HOME/prompts/btw.md}"

	# provider / model
	: "${PONY_PROVIDER:=openai}"          # openai | anthropic | mock | profile
	: "${PONY_MODEL:=gpt-4o-mini}"
	: "${PONY_VARIANT:=}"                 # default variant (or MODEL#VARIANT)
	# PONY_API_BASE: empty -> per-provider default (see llm_url)
	: "${PONY_API_BASE:=}"
	# PONY_API_KEY: empty -> OPENAI_API_KEY / ANTHROPIC_API_KEY
	: "${PONY_API_KEY:=}"
	: "${PONY_MAX_TOKENS:=off}"
	: "${PONY_MAX_TOKENS_IN:=off}"
	: "${PONY_MAX_TOKENS_OUT:=off}"
	: "${PONY_REQUEST_TIMEOUT:=0}"        # seconds; 0 = no limit

	# agent loop
	: "${PONY_MAX_ITER:=off}"
	: "${PONY_MAX_TOOL_CALLS:=off}"

	# tool limits
	: "${PONY_READ_MAX:=262144}"
	: "${PONY_EXEC_MAX:=262144}"
	: "${PONY_TOOL_RESULT_MAX:=262144}"
	: "${PONY_EXEC_TIMEOUT:=120}"
	# PONY_EXEC_SHELL: shell used by the exec tool (default /bin/sh)

	# tools selection (space-separated names)
	: "${PONY_TOOLS_ENABLE:=}"            # if set: only these
	: "${PONY_TOOLS_DISABLE:=}"

	# skills (opencode-style SKILL.md discovery)
	: "${PONY_SKILLS:=auto}"              # auto | off
	: "${PONY_SKILLS_DIRS:=}"             # extra directories (space-separated)
	: "${PONY_SKILL_RESOURCE_LIST_MAX:=200}" # max resource names listed on skill load
	: "${PONY_SKILL_RESOURCE_MAX:=262144}"   # max bytes returned by skill action=read

	# system prompt (replace vs append)
	: "${PONY_SYSTEM_PROMPT:=}"           # inline text (wins over file)
	: "${PONY_SYSTEM_PROMPT_FILE:=$PN_HOME/prompts/system.md}"
	: "${PONY_APPEND_SYSTEM_PROMPT:=}"    # appended after the base prompt
	: "${PONY_APPEND_SYSTEM_PROMPT_FILE:=}"
	: "${PONY_AGENTS:=auto}"              # auto: add AGENTS.md from $PONY_HOME and cwd
	: "${PONY_AGENTS_MAX:=32768}"         # byte cap per AGENTS.md

	# context compaction (pi/opencode-style)
	: "${PONY_COMPACT:=auto}"             # auto | off
	: "${PONY_COMPACT_RESERVE:=16384}"    # tokens reserved for the answer
	: "${PONY_COMPACT_KEEP_TOKENS:=20000}" # recent tail kept verbatim
	: "${PONY_COMPACT_MAX_TOKENS:=8192}"  # summary output cap
	: "${PONY_COMPACT_TOOL_MAX:=16384}"   # per-tool-result cap in transcript
	# fallback limits for models not in the registry:
	: "${PONY_MODEL_CONTEXT:=0}"
	: "${PONY_MODEL_OUTPUT:=0}"
	# model input/output modalities for unregistered models (comma-separated)
	: "${PONY_MODEL_INPUT_MODALITIES:=text,image}"
	: "${PONY_MODEL_OUTPUT_MODALITIES:=text}"
	# request/stream timeouts and media attachment limits
	: "${PONY_CONNECT_TIMEOUT:=30}"
	: "${PONY_STREAM_IDLE_TIMEOUT:=300}"
	: "${PONY_MEDIA_MAX_BYTES:=20971520}"
	: "${PONY_IMAGE_AUTO_RESIZE:=1}"
	: "${PONY_IMAGE_MAX_WIDTH:=2000}"
	: "${PONY_IMAGE_MAX_HEIGHT:=2000}"
	: "${PONY_IMAGE_MAX_BASE64_BYTES:=5242880}"
	PN_MODEL_WIRE=""
	PN_MODEL_CTX=0
	PN_MODEL_OUT=0
	PN_MODEL_PROVIDER=""
	PN_PROVIDER_KIND=""

	# tool behaviour: space-separated ignore globs (opencode watcher.ignore
	# analogue); patterns ending in /** exclude a directory for grep.
	: "${PONY_IGNORE:=}"

	# sessions list preview / meta title
	: "${PONY_SESSION_PREVIEW:=60}"       # chars of first prompt shown in /sessions
	: "${PONY_SESSION_TITLE_MAX:=120}"    # chars stored in meta.title for new sessions
	: "${PONY_RESUME_TAIL:=6}"            # recent messages shown on resume (0 = off)
	: "${PONY_RESUME_MSG_MAX:=400}"       # chars per message in resume history
	: "${PONY_RESUME_TOOL_MAX:=400}"      # chars per tool result in resume history
	: "${PONY_FOLLOW_INTERVAL:=0.5}"      # seconds between --follow polls
	: "${PONY_HISTORY_FILE:=$PONY_DATA_DIR/history}" # TUI input history
	: "${PONY_HISTORY_MAX:=500}"          # history entries kept/loaded

	# tool limits and integrations (KISS / resource-safe defaults)
	: "${PONY_GLOB_LIMIT:=100}"          # default max glob results
	: "${PONY_GLOB_MAX:=1000}"           # hard cap for glob limit
	: "${PONY_GLOB_SCAN_MAX:=50000}"     # max filesystem entries scanned
	: "${PONY_PATCH_MAX:=262144}"        # max patch text bytes
	: "${PONY_PATCH_FILE_MAX:=4194304}"  # max target file size touched by patch
	: "${PONY_WEBFETCH_MAX:=131072}"     # max bytes returned by webfetch
	: "${PONY_WEBFETCH_TIMEOUT:=30}"     # seconds, max 120
	: "${PONY_WEBSEARCH_MAX:=5}"         # max websearch results
	: "${PONY_WEBSEARCH_URL:=}"
	[ -n "$PONY_WEBSEARCH_URL" ] || PONY_WEBSEARCH_URL='https://html.duckduckgo.com/html/?q={query}'
	: "${PONY_WEBSEARCH_TIMEOUT:=30}"    # seconds
	: "${PONY_WEBSEARCH_MAX_BYTES:=1048576}" # max raw HTML downloaded for search
	if [ -z "${PONY_SECRETS_DIR:-}" ]; then
		PONY_SECRETS_DIR="$PONY_HOME/secrets"
		for _sec_d in "$PONY_HOME/secrets" "$PONY_DATA_DIR/secrets"; do
			[ -d "$_sec_d" ] || continue
			_sec_has=0
			for _sec_f in "$_sec_d"/* "$_sec_d"/.*; do
				case "${_sec_f##*/}" in . | ..) continue ;; esac
				[ -e "$_sec_f" ] && { _sec_has=1; break; }
			done
			if [ "$_sec_has" = 1 ]; then
				PONY_SECRETS_DIR=$_sec_d
				break
			fi
		done
	fi
	: "${PONY_BG_DIR:=$PONY_DATA_DIR/bg}" # background/deferred job records
	: "${PONY_BG_OUTPUT_MAX:=8192}"      # max background output in notification
	: "${PONY_BG_KEEP:=50}"              # completed jobs kept for pruning
	: "${PONY_TODO_MAX:=100}"            # max todo items
	: "${PONY_SESSION_SEARCH_LIMIT:=5}"  # max sessions returned by session_search
	: "${PONY_SESSION_SEARCH_MAX_BYTES:=4194304}" # skip huge session files
	: "${PONY_SESSION_SEARCH_MAX_FILES:=1000}" # max session files scanned
	: "${PONY_SESSION_READ_LIMIT:=7}"    # default session_read window
	: "${PONY_SESSION_READ_MAX:=20000}"  # max bytes returned by session_read
	: "${PONY_SESSION_READ_MAX_BYTES:=16777216}" # refuse to load huge session files

	# goal mode (/goal): autonomous rounds + reviewer
	: "${PONY_GOAL_MAX_ROUNDS:=50}"
	: "${PONY_GOAL_MAX_CHARS:=4000}"
	: "${PONY_GOAL_PROMPT_FILE:=$PN_HOME/prompts/goal.md}"
	: "${PONY_GOAL_JUDGE_FILE:=$PN_HOME/prompts/goal-judge.md}"
	: "${PONY_GOAL_JUDGE_MAX_TOKENS:=1024}"
	: "${PONY_GOAL_TOOL_MAX:=8192}"

	# editor (/editor, Ctrl-X E): VISUAL then EDITOR; PONY_EDITOR first
	: "${PONY_EDITOR:=}"
	# --export redacts title/cwd when 1
	: "${PONY_SANITIZE:=0}"

	# tui / output
	: "${PONY_COLOR:=auto}"               # auto | always | never (off = never)
	: "${PONY_NO_COLOR:=0}"               # 1 -> no ANSI colors at all
	: "${PONY_QUIET:=0}"                  # 1 -> only final assistant output
	: "${PONY_RAW:=0}"                    # 1 -> raw provider stream output (--raw)
	: "${PONY_MOCK_DIR:=}"                # mock provider: dir with NNN.sse turns
}

# Variables that come from the environment and must override config files.
# Order: defaults < configs/extensions < env < CLI.
_PN_ENV_VARS="PONY_HOME PONY_DATA_DIR PONY_SESSIONS_DIR PONY_INPUT_FILE PONY_INPUT_POLL_INTERVAL
	PONY_MODE PONY_PLAN_PROMPT_FILE PONY_PLAN_DISABLE_TOOLS
	PONY_BTW_PROMPT_FILE
	PONY_PROVIDER PONY_MODEL PONY_VARIANT PONY_API_BASE PONY_API_KEY
	PONY_MAX_TOKENS PONY_MAX_TOKENS_IN PONY_MAX_TOKENS_OUT PONY_REQUEST_TIMEOUT PONY_MAX_ITER PONY_MAX_TOOL_CALLS
	PONY_READ_MAX PONY_EXEC_MAX PONY_TOOL_RESULT_MAX
	PONY_EXEC_TIMEOUT PONY_EXEC_SHELL PONY_TOOLS_ENABLE
	PONY_TOOLS_DISABLE PONY_SKILLS PONY_SKILLS_DIRS PONY_SKILL_RESOURCE_LIST_MAX PONY_SKILL_RESOURCE_MAX
	PONY_SYSTEM_PROMPT PONY_SYSTEM_PROMPT_FILE
	PONY_APPEND_SYSTEM_PROMPT PONY_APPEND_SYSTEM_PROMPT_FILE
	PONY_AGENTS PONY_AGENTS_MAX PONY_COMPACT
	PONY_COMPACT_RESERVE PONY_COMPACT_KEEP_TOKENS
	PONY_COMPACT_MAX_TOKENS PONY_COMPACT_TOOL_MAX
	PONY_MODEL_CONTEXT PONY_MODEL_OUTPUT PONY_IGNORE
	PONY_MODEL_INPUT_MODALITIES PONY_MODEL_OUTPUT_MODALITIES
	PONY_CONNECT_TIMEOUT PONY_STREAM_IDLE_TIMEOUT
	PONY_MEDIA_MAX_BYTES PONY_MEDIA_MAX_DECODED_BYTES
	PONY_IMAGE_AUTO_RESIZE PONY_IMAGE_MAX_WIDTH PONY_IMAGE_MAX_HEIGHT PONY_IMAGE_MAX_BASE64_BYTES
	PONY_MEDIA_IMAGE_AUTO_RESIZE PONY_MEDIA_IMAGE_MAX_WIDTH PONY_MEDIA_IMAGE_MAX_HEIGHT PONY_MEDIA_IMAGE_MAX_BASE64_BYTES
	PONY_SESSION_PREVIEW PONY_SESSION_TITLE_MAX
	PONY_RESUME_TAIL PONY_RESUME_MSG_MAX PONY_RESUME_TOOL_MAX
	PONY_FOLLOW_INTERVAL PONY_HISTORY_FILE PONY_HISTORY_MAX
	PONY_GOAL_MAX_ROUNDS PONY_GOAL_MAX_CHARS
	PONY_GOAL_PROMPT_FILE PONY_GOAL_JUDGE_FILE
	PONY_GOAL_JUDGE_MAX_TOKENS PONY_GOAL_TOOL_MAX PONY_EDITOR
	PONY_SANITIZE
	PONY_GLOB_LIMIT PONY_GLOB_MAX PONY_GLOB_SCAN_MAX PONY_PATCH_MAX
	PONY_PATCH_FILE_MAX PONY_WEBFETCH_MAX PONY_WEBFETCH_TIMEOUT PONY_WEBSEARCH_MAX
	PONY_WEBSEARCH_URL PONY_WEBSEARCH_TIMEOUT PONY_WEBSEARCH_MAX_BYTES
	PONY_SECRETS_DIR PONY_BG_DIR PONY_BG_OUTPUT_MAX PONY_BG_KEEP PONY_TODO_MAX
	PONY_SESSION_SEARCH_LIMIT PONY_SESSION_SEARCH_MAX_BYTES
	PONY_SESSION_SEARCH_MAX_FILES PONY_SESSION_READ_LIMIT PONY_SESSION_READ_MAX
	PONY_SESSION_READ_MAX_BYTES
	PONY_COLOR PONY_NO_COLOR PONY_QUIET PONY_RAW PONY_MOCK_DIR PONY_EXTENSIONS PONY_DEBUG
	PONY_KEEP_TMP"

# _config_capture_env — remember which PONY_* variables were exported by
# the caller before any config file can overwrite them.
_config_capture_env() {
	PN_ENV_SET=""
	for _ev in $_PN_ENV_VARS; do
		eval "_eset=\${$_ev+x}"
		[ "$_eset" = x ] || continue
		eval "_eval=\${$_ev-}"
		eval "PN_ENV_$_ev=\$_eval"
		PN_ENV_SET="${PN_ENV_SET:+$PN_ENV_SET }$_ev"
	done
}

# _config_apply_env — re-apply the captured environment values on top of configs.
_config_apply_env() {
	for _ev in $PN_ENV_SET; do
		eval "PONY_${_ev#PONY_}=\$PN_ENV_$_ev"
	done
}

# load extensions from a directory (sorted, *.sh).
_load_ext_dir() { # DIR
	[ -d "$1" ] || return 0
	for _ext_f in "$1"/*.sh; do
		[ -f "$_ext_f" ] || continue
		_conf_source "$_ext_f"
	done
}

# _config_reset_vars — clear all config-controlled PONY_* variables before a
# reload so removed settings fall back to defaults instead of lingering.
_config_reset_vars() {
	for _rv in $_PN_ENV_VARS; do
		unset "$_rv" 2>/dev/null || :
	done
	unset PONY_CONF_DIR PONY_CONF_FILE 2>/dev/null || :
}

# _config_validate_one FILE — syntax-check a config/extension file.
_config_validate_one() {
	[ -f "$1" ] || return 0
	if sh -n "$1" 2>/dev/null; then
		return 0
	fi
	pn_warn "config: syntax error: $1"
	return 1
}

# _config_validate_syntax — check known config and extension files before a
# reload. Returns 1 when any file has a shell syntax error.
_config_validate_syntax() {
	_cvs_bad=0
	for _cvs_f in "$PONY_HOME/pony.conf" ".pony/pony.conf" ".pony.conf" \
		"${PN_EXTRA_CONF:-}"; do
		[ -n "$_cvs_f" ] || continue
		_config_validate_one "$_cvs_f" || _cvs_bad=1
	done
	for _cvs_d in "$PONY_HOME/extensions" ".pony/extensions"; do
		[ -d "$_cvs_d" ] || continue
		for _cvs_f in "$_cvs_d"/*.sh; do
			[ -f "$_cvs_f" ] || continue
			_config_validate_one "$_cvs_f" || _cvs_bad=1
		done
	done
	if [ -n "${PONY_EXTENSIONS:-}" ]; then
		set -f
		for _cvs_x in $PONY_EXTENSIONS; do
			if [ -d "$_cvs_x" ]; then
				for _cvs_f in "$_cvs_x"/*.sh; do
					[ -f "$_cvs_f" ] || continue
					_config_validate_one "$_cvs_f" || _cvs_bad=1
				done
			else
				_config_validate_one "$_cvs_x" || _cvs_bad=1
			fi
		done
		set +f
	fi
	return "$_cvs_bad"
}

# config_reload — re-source configuration and extensions while preserving
# runtime state (session, messages, goal) and runtime overrides made from the
# TUI (/model, /provider, /variant, /mode). Syntax errors abort the reload
# without touching the active configuration.
config_reload() {
	if ! _config_validate_syntax; then
		pn_warn "reload: aborted due to configuration syntax errors"
		return 1
	fi

	# remember runtime overrides from the global PONY_* variables
	_rr_mode_set=${PN_RT_MODE_SET:-}
	_rr_mode=${PONY_MODE:-}
	_rr_model_set=${PN_RT_MODEL_SET:-}
	_rr_model=${PONY_MODEL:-}
	_rr_provider_set=${PN_RT_PROVIDER_SET:-}
	_rr_provider=${PONY_PROVIDER:-}
	_rr_variant_set=${PN_RT_VARIANT_SET:-}
	_rr_variant=${PONY_VARIANT:-}
	_rr_limit_set=${PN_RT_LIMIT_SET:-}
	_rr_limit=${PONY_MAX_ITER:-}
	_rr_tool_calls_set=${PN_RT_TOOL_CALLS_SET:-}
	_rr_tool_calls=${PONY_MAX_TOOL_CALLS:-}
	_rr_tokens_in_set=${PN_RT_TOKENS_IN_SET:-}
	_rr_tokens_in=${PONY_MAX_TOKENS_IN:-}
	_rr_tokens_out_set=${PN_RT_TOKENS_OUT_SET:-}
	_rr_tokens_out=${PONY_MAX_TOKENS_OUT:-}

	_config_reset_vars

	# restore builtin tool functions, drop config-defined hooks and registries
	. "$PN_LIB/tools.sh"
	unset -f hook_init hook_tool_pre hook_tool_post system_prompt 2>/dev/null || :
	: > "$PN_TMP/toolreg"
	: > "$PN_TMP/provreg"
	: > "$PN_TMP/modelreg"
	: > "$PN_TMP/modeltune.tsv"
	: > "$PN_TMP/modalities.tsv"
	: > "$PN_TMP/tools.enabled"
	: > "$PN_TMP/tools.schemas.jsonl"
	: > "$PN_TMP/skills.tsv"
	: > "$PN_TMP/skills.dirs"

	PN_RT_MODE_SET=""
	PN_RT_MODEL_SET=""
	PN_RT_PROVIDER_SET=""
	PN_RT_VARIANT_SET=""
	PN_RT_LIMIT_SET=""
	PN_RT_TOOL_CALLS_SET=""
	PN_RT_TOKENS_IN_SET=""
	PN_RT_TOKENS_OUT_SET=""

	config_load || return 1

	# restore runtime overrides when they are still valid
	if [ -n "$_rr_mode_set" ]; then
		mode_set "$_rr_mode" >/dev/null 2>&1 || :
	fi
	if [ -n "$_rr_model_set" ]; then
		if ! config_switch_model "$_rr_model" >/dev/null 2>&1; then
			pn_warn "reload: runtime model no longer available: $_rr_model"
		fi
	fi
	if [ -n "$_rr_provider_set" ]; then
		if config_apply_provider "$_rr_provider"; then
			PN_RT_PROVIDER_SET=1
		else
			pn_warn "reload: runtime provider no longer available: $_rr_provider"
		fi
	fi
	if [ -n "$_rr_variant_set" ]; then
		if [ -z "$_rr_variant" ]; then
			PONY_VARIANT=""
			PN_RT_VARIANT_SET=1
		elif ! config_switch_variant "$_rr_variant" >/dev/null 2>&1; then
			pn_warn "reload: runtime variant no longer available: $_rr_variant"
		fi
	fi
	if [ -n "$_rr_limit_set" ]; then
		limit_set_field max-iter "$_rr_limit" >/dev/null 2>&1 || :
	fi
	if [ -n "$_rr_tool_calls_set" ]; then
		limit_set_field max-tool-calls "$_rr_tool_calls" >/dev/null 2>&1 || :
	fi
	if [ -n "$_rr_tokens_in_set" ]; then
		limit_set_field max-tokens-in "$_rr_tokens_in" >/dev/null 2>&1 || :
	fi
	if [ -n "$_rr_tokens_out_set" ]; then
		limit_set_field max-tokens-out "$_rr_tokens_out" >/dev/null 2>&1 || :
	fi
	pn_export_pony_env
	command -v pn_input_init >/dev/null 2>&1 && pn_input_init
	return 0
}

config_load() {
	if [ -z "${PN_ENV_CAPTURED:-}" ]; then
		_config_capture_env
		PN_ENV_CAPTURED=1
	fi
	# restore exported env values before defaults so path/location knobs
	# (PONY_HOME, PONY_DATA_DIR, ...) select the right config files on reload
	_config_apply_env
	config_defaults
	pn_export_pony_env

	_PN_CONF_VISITED="$PN_NL"

	# builtin schemas first; configs/extensions may override them by name
	tools_register_builtins

	# 1. global config
	_conf_source "$PONY_HOME/pony.conf"

	# 2. project config
	if [ -f ".pony/pony.conf" ]; then
		_conf_source ".pony/pony.conf"
	elif [ -f ".pony.conf" ]; then
		_conf_source ".pony.conf"
	fi

	# 3. extra -c file
	if [ -n "${PN_EXTRA_CONF:-}" ]; then
		_conf_source "$PN_EXTRA_CONF"
	fi
	pn_export_pony_env

	# 4. extensions (global first, then project — project may override)
	_load_ext_dir "$PONY_HOME/extensions"
	_load_ext_dir ".pony/extensions"
	# extra dirs from config: PONY_EXTENSIONS="dir1 dir2"
	if [ -n "${PONY_EXTENSIONS:-}" ]; then
		set -f
		for _d in $PONY_EXTENSIONS; do
			_load_ext_dir "$_d"
		done
		set +f
	fi

	# 5. env overrides (win over configs/extensions), then CLI overrides
	_config_apply_env
	[ -n "${PN_CLI_MODEL:-}"      ] && PONY_MODEL="$PN_CLI_MODEL"
	[ -n "${PN_CLI_PROVIDER:-}"   ] && PONY_PROVIDER="$PN_CLI_PROVIDER"
	[ -n "${PN_CLI_API_BASE:-}"   ] && PONY_API_BASE="$PN_CLI_API_BASE"
	[ -n "${PN_CLI_API_KEY:-}"    ] && PONY_API_KEY="$PN_CLI_API_KEY"
	[ -n "${PN_CLI_MAX_ITER:-}"   ] && PONY_MAX_ITER="$PN_CLI_MAX_ITER"
	[ -n "${PN_CLI_MAX_TOOL_CALLS:-}" ] && PONY_MAX_TOOL_CALLS="$PN_CLI_MAX_TOOL_CALLS"
	[ -n "${PN_CLI_MAX_TOKENS_IN:-}" ] && PONY_MAX_TOKENS_IN="$PN_CLI_MAX_TOKENS_IN"
	[ -n "${PN_CLI_MAX_TOKENS_OUT:-}" ] && PONY_MAX_TOKENS_OUT="$PN_CLI_MAX_TOKENS_OUT"
	[ -n "${PN_CLI_MAX_TOKENS:-}" ] && PONY_MAX_TOKENS_OUT="$PN_CLI_MAX_TOKENS"
	# deprecated alias: PONY_MAX_TOKENS -> PONY_MAX_TOKENS_OUT when OUT is off
	if [ "${PONY_MAX_TOKENS_OUT:-off}" = off ]; then
		case "${PONY_MAX_TOKENS:-off}" in
			'' | off | 0 | *[!0-9]*) ;;
			*) PONY_MAX_TOKENS_OUT=$PONY_MAX_TOKENS ;;
		esac
	fi
	[ -n "${PN_CLI_MOCK_DIR:-}"   ] && PONY_MOCK_DIR="$PN_CLI_MOCK_DIR"
	[ -n "${PN_CLI_MODE:-}"       ] && PONY_MODE="$PN_CLI_MODE"

	# 6. validate mode, resolve provider/model registries
	PN_MODEL_CONTEXT_CFG=${PONY_MODEL_CONTEXT:-0}
	PN_MODEL_OUTPUT_CFG=${PONY_MODEL_OUTPUT:-0}
	mode_init "${PONY_MODE:-build}"
	config_resolve
	pn_export_pony_env

	# 7. tools selection + schemas; hook_init may register more tools
	tools_finalize
	if command -v hook_init >/dev/null 2>&1; then
		_cfg_rev=${PN_TOOLS_REV:-0}
		_cfg_mode=${PONY_MODE:-}
		_cfg_en=${PONY_TOOLS_ENABLE:-}
		_cfg_dis=${PONY_TOOLS_DISABLE:-}
		hook_init
		if [ "${PN_TOOLS_REV:-0}" != "$_cfg_rev" ] || [ "${PONY_MODE:-}" != "$_cfg_mode" ] || \
			[ "${PONY_TOOLS_ENABLE:-}" != "$_cfg_en" ] || [ "${PONY_TOOLS_DISABLE:-}" != "$_cfg_dis" ]; then
			tools_finalize
		fi
	fi
	command -v skills_scan >/dev/null 2>&1 && skills_scan
	pn_export_pony_env
}
