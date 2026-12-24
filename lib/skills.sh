# skills.sh — opencode-style skills (SKILL.md with YAML frontmatter).
#
# Discovery (later directories override earlier ones with the same id):
#   $PONY_HOME/skills, $PONY_HOME/skill
#   .pony/skills
#   .opencode/skills, .opencode/skill
#   .claude/skills, .agents/skills
#   ~/.claude/skills, ~/.agents/skills
#   $PONY_SKILLS_DIRS (space-separated extra directories)
#
# Progressive disclosure:
#   1. Catalog: system prompt lists only id/name/description.
#   2. Instructions: `skill` (default action) loads SKILL.md on demand.
#   3. Resources: bundled files under the skill directory are only listed by
#      name in the activation result; `skill` action=list/read/run accesses
#      references/, assets/, scripts/ (and other skill files) when needed.
#
# A skill is either a top-level <id>.md file or <dir>/<id>/SKILL.md (nested
# groups supported up to 6 levels). PONY_SKILLS=off disables discovery.

skills_scan() {
	: > "$PN_TMP/skills.tsv"
	: > "$PN_TMP/skills.dirs"
	case "${PONY_SKILLS:-auto}" in
		off | no | 0 | false) return 0 ;;
	esac
	_skills_add_dir "$PONY_HOME/skills"
	_skills_add_dir "$PONY_HOME/skill"
	_skills_add_dir ".pony/skills"
	_skills_add_dir ".opencode/skills"
	_skills_add_dir ".opencode/skill"
	_skills_add_dir ".claude/skills"
	_skills_add_dir ".agents/skills"
	if [ -n "${HOME:-}" ]; then
		_skills_add_dir "$HOME/.claude/skills"
		_skills_add_dir "$HOME/.agents/skills"
	fi
	if [ -n "${PONY_SKILLS_DIRS:-}" ]; then
		set -f
		for _sd_extra in $PONY_SKILLS_DIRS; do
			case "$_sd_extra" in
				"~/"*) _sd_extra="${HOME:-}/${_sd_extra#\~/}" ;;
			esac
			_skills_add_dir "$_sd_extra"
		done
		set +f
	fi
	while IFS= read -r _sd_dir; do
		[ -n "$_sd_dir" ] || continue
		[ -d "$_sd_dir" ] || continue
		_skills_scan_dir "$_sd_dir" 1
	done < "$PN_TMP/skills.dirs"
}

_skills_add_dir() {
	[ -n "$1" ] && [ -d "$1" ] || return 0
	printf '%s\n' "$1" >> "$PN_TMP/skills.dirs"
}

_skills_scan_dir() {
	_sd_d=$1
	_sd_depth=$2
	[ -d "$_sd_d" ] || return 0
	if [ "$_sd_depth" -eq 1 ]; then
		for _sd_f in "$_sd_d"/*.md; do
			[ -f "$_sd_f" ] || continue
			_sd_id=${_sd_f##*/}
			_sd_id=${_sd_id%.md}
			case "$_sd_id" in
				README | README.*) continue ;;
			esac
			_skills_add "$_sd_id" "$_sd_f"
		done
	fi
	for _sd_sub in "$_sd_d"/*/; do
		[ -d "$_sd_sub" ] || continue
		_sd_path=${_sd_sub%/}
		_sd_id=${_sd_path##*/}
		case "$_sd_id" in
			.* | node_modules) continue ;;
		esac
		if [ -f "$_sd_path/SKILL.md" ]; then
			_skills_add "$_sd_id" "$_sd_path/SKILL.md"
		elif [ "$_sd_depth" -lt 6 ]; then
			_skills_scan_dir "$_sd_path" $((_sd_depth + 1))
		fi
	done
}

_skills_add() {
	_sa_id=$1
	_sa_file=$2
	_sa_row=$(LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/skill-parse.awk" \
		-v MODE=list -v ID="$_sa_id" -v PATH_="$_sa_file" "$_sa_file" 2>/dev/null)
	[ -n "$_sa_row" ] || return 0
	pn_reg_remove "$PN_TMP/skills.tsv" "$_sa_id"
	printf '%s\n' "$_sa_row" >> "$PN_TMP/skills.tsv"
}

# _skills_sorted — skill rows sorted by id/name; list and index selection both
# use this exact order.
_skills_sorted() {
	[ -s "$PN_TMP/skills.tsv" ] || return 0
	LC_ALL=C sort -f -t "$PN_TAB" -k1,1 "$PN_TMP/skills.tsv" 2>/dev/null
}

# skill_id_by_index N — id of the N-th skill in the sorted /skills list.
skill_id_by_index() {
	case "${1:-}" in '' | *[!0-9]* | 0) return 1 ;; esac
	_skills_id=$( _skills_sorted | LC_ALL=C awk -F "$PN_TAB" -v n="$1" 'NR == n { print $1; found = 1; exit } END { exit !found }' )
	[ -n "$_skills_id" ] || return 1
	printf '%s' "$_skills_id"
}

# _skill_lookup ID_OR_INDEX — resolve a skill and set _skl_id / _skl_path.
_skill_lookup() {
	_skl_id=$1
	if [ -z "$_skl_id" ]; then
		pn_warn "skill: empty id"
		return 1
	fi
	[ -s "$PN_TMP/skills.tsv" ] || skills_scan
	case "$_skl_id" in
		'' | *[!0-9]*) ;;
		*)
			if _skl_byidx=$(skill_id_by_index "$_skl_id"); then
				_skl_id=$_skl_byidx
			fi
			;;
	esac
	pn_reg_row "$PN_TMP/skills.tsv" "$_skl_id" || {
		pn_warn "skill not found: $_skl_id"
		return 1
	}
	pn_tsv_col "$PN_REG_ROW" 4
	_skl_path=$PN_TSV_VAL
	return 0
}

# _skill_root PATH — skill base directory for directory skills (SKILL.md), or
# empty for legacy flat <id>.md files.
_skill_root() {
	case "${1##*/}" in
		SKILL.md)
			case "$1" in
				*/*) printf '%s' "${1%/*}" ;;
				*)   printf '.' ;;
			esac
			;;
		*) printf '' ;;
	esac
}

# _skill_resource_block ROOT — list bundled resource names without reading them.
_skill_resource_block() {
	_skb_root=$1
	printf '<skill_resources>\n'
	if [ -n "$_skb_root" ] && [ -d "$_skb_root" ]; then
		_skb_max="${PONY_SKILL_RESOURCE_LIST_MAX:-200}"
		case "$_skb_max" in '' | *[!0-9]* | 0) _skb_max=200 ;; esac
		_skb_list=$(cd "$_skb_root" 2>/dev/null && \
			find . -type f 2>/dev/null | \
			LC_ALL=C sed 's#^\./##' | \
			LC_ALL=C sort | \
			LC_ALL=C awk -v max="$_skb_max" '
				$0 == "SKILL.md" { next }
				$0 ~ /^\.git\// { next }
				$0 ~ /^node_modules\// { next }
				{
					if (++n <= max) print
					else { more = 1; exit }
				}
				END { if (more) printf "... [truncated: more than %d resources]\n", max }
			')
		[ -n "$_skb_list" ] && printf '%s\n' "$_skb_list"
	fi
	printf '</skill_resources>\n'
	return 0
}

# _skill_resource_path ROOT REL — validate REL stays inside ROOT and print the
# absolute path. Rejects absolute paths, traversal, and symlinks.
_skill_resource_path() {
	_skrp_root=$1
	_skrp_rel=$2
	[ -n "$_skrp_root" ] && [ -d "$_skrp_root" ] || return 1
	[ -n "$_skrp_rel" ] || return 1
	case "$_skrp_rel" in
		/*) return 1 ;;
	esac
	while :; do
		case "$_skrp_rel" in
			./*) _skrp_rel=${_skrp_rel#./} ;;
			*) break ;;
		esac
	done
	[ -n "$_skrp_rel" ] || return 1
	case "/$_skrp_rel/" in
		*/../* | */./* | *//*) return 1 ;;
	esac
	_skrp_full="$_skrp_root/$_skrp_rel"
	[ -f "$_skrp_full" ] || return 1
	[ -L "$_skrp_full" ] && return 1
	pn_path_dir "$_skrp_full"; _skrp_pdir=$PN_DIR
	_skrp_root_real=$(cd "$_skrp_root" 2>/dev/null && pwd -P) || return 1
	_skrp_parent_real=$(cd "$_skrp_pdir" 2>/dev/null && pwd -P) || return 1
	case "$_skrp_parent_real" in
		"$_skrp_root_real" | "$_skrp_root_real"/*) ;;
		*) return 1 ;;
	esac
	printf '%s' "$_skrp_full"
}

# skills_list — numbered list sorted by id (TUI /skills, --list-skills).
# Descriptions are shortened to 30 Unicode characters for compact display.
skills_list() {
	skills_scan
	if [ ! -s "$PN_TMP/skills.tsv" ]; then
		printf 'skills: none\n'
		return 0
	fi
	_skills_sorted | LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/skills-list.awk" -F "$PN_TAB"
}

# skills_prompt — level 1 catalog for the system prompt: id, name, description
# only; full SKILL.md and resources are loaded on demand through `skill`.
skills_prompt() {
	[ -s "$PN_TMP/skills.tsv" ] || return 0
	printf '\n\n## Skills\n\n'
	printf 'Available skills (call the `skill` tool with {"id":"<id>"} to load SKILL.md when a task matches; use action "list"/"read"/"run" for bundled resources only when needed):\n\n'
	while IFS="$PN_TAB" read -r _sp_id _sp_name _sp_desc _sp_path; do
		[ -n "$_sp_id" ] || continue
		printf '%s' "- $_sp_id"
		if [ -n "$_sp_name" ] && [ "$_sp_name" != "$_sp_id" ]; then
			printf ' (%s)' "$_sp_name"
		fi
		if [ -n "$_sp_desc" ]; then
			printf ': %s' "$_sp_desc"
		fi
		printf '\n'
	done < "$PN_TMP/skills.tsv"
}

# skill_get ID — level 2: print skill header + body + resource names.
skill_get() {
	_skill_lookup "$1" || return 1
	_sg_id=$_skl_id
	_sg_path=$_skl_path
	pn_path_dir "$_sg_path"; _sg_dir=$PN_DIR
	_sg_root=$(_skill_root "$_sg_path")
	printf 'Skill: %s\nPath: %s\nDirectory: %s\n\n' "$_sg_id" "$_sg_path" "$_sg_dir"
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/skill-parse.awk" \
		-v MODE=get "$_sg_path" 2>/dev/null
	printf '\nRelative paths in this skill are relative to the skill directory.\n'
	_skill_resource_block "$_sg_root"
}

# skill_resources ID — level 3 metadata: list bundled resource paths only.
skill_resources() {
	_skill_lookup "$1" || return 1
	printf 'Skill: %s\n' "$_skl_id"
	_skill_resource_block "$(_skill_root "$_skl_path")"
}

# skill_read ID PATH — level 3: read one bundled resource on demand.
skill_read() {
	_skrd_req=$1
	_skrd_rel=$2
	_skill_lookup "$_skrd_req" || return 1
	_skrd_root=$(_skill_root "$_skl_path")
	if [ -z "$_skrd_root" ]; then
		printf 'skill: no bundled resources for %s\n' "$_skl_id"
		return 1
	fi
	_skrd_path=$(_skill_resource_path "$_skrd_root" "$_skrd_rel") || {
		printf 'skill: resource not found: %s\n' "$_skrd_rel"
		return 1
	}
	_skrd_max="${PONY_SKILL_RESOURCE_MAX:-${PONY_READ_MAX:-262144}}"
	case "$_skrd_max" in '' | *[!0-9]* | 0) _skrd_max=262144 ;; esac
	pn_file_size "$_skrd_path"; _skrd_sz=$PN_SIZE
	printf 'Skill resource: %s\nPath: %s\n\n' "$_skrd_rel" "$_skrd_path"
	if [ "$_skrd_sz" -gt "$_skrd_max" ]; then
		_skrd_tmp="${PN_TOOL_TMP:-$PN_TMP}/skill_read.out"
		if cp "$_skrd_path" "$_skrd_tmp" 2>/dev/null; then
			pn_trunc "$_skrd_tmp" "$_skrd_max"
			cat "$_skrd_tmp" 2>/dev/null
			rm -f "$_skrd_tmp" 2>/dev/null || :
		else
			head -c "$_skrd_max" "$_skrd_path" 2>/dev/null
		fi
		printf '\n... [truncated: %s bytes total]\n' "$_skrd_sz"
	else
		cat "$_skrd_path" 2>/dev/null
	fi
	return 0
}

# skill_run ID SCRIPT [ARGS] — level 3: execute a bundled script from the skill
# directory; output is bounded and scrubbed like exec.
skill_run() {
	_skrun_req=$1
	_skrun_rel=$2
	_skrun_args=${3:-}
	_skill_lookup "$_skrun_req" || return 1
	_skrun_root=$(_skill_root "$_skl_path")
	if [ -z "$_skrun_root" ]; then
		printf 'skill: no bundled scripts for %s\n' "$_skl_id"
		return 1
	fi
	_skrun_path=$(_skill_resource_path "$_skrun_root" "$_skrun_rel") || {
		printf 'skill: script not found: %s\n' "$_skrun_rel"
		return 1
	}
	_skrun_out="${PN_TOOL_TMP:-$PN_TMP}/skill_run.out"
	(
		cd "$_skrun_root" || exit 1
		secrets_export_all 2>/dev/null || :
		set -f
		# shellcheck disable=SC2086
		set -- $_skrun_args
		set +f
		if [ -x "$_skrun_path" ]; then
			"$_skrun_path" "$@"
		else
			case "$_skrun_path" in
				*.sh) "${PONY_EXEC_SHELL:-/bin/sh}" "$_skrun_path" "$@" ;;
				*.py)
					if command -v python3 >/dev/null 2>&1; then python3 "$_skrun_path" "$@"
					elif command -v python >/dev/null 2>&1; then python "$_skrun_path" "$@"
					else printf 'skill: python not found\n' >&2; exit 127
					fi
					;;
				*.js)
					if command -v node >/dev/null 2>&1; then node "$_skrun_path" "$@"
					else printf 'skill: node not found\n' >&2; exit 127
					fi
					;;
				*) "${PONY_EXEC_SHELL:-/bin/sh}" "$_skrun_path" "$@" ;;
			esac
		fi
	) > "$_skrun_out" 2>&1
	_skrun_rc=$?
	secrets_scrub_file "$_skrun_out" 2>/dev/null || :
	_skrun_max="${PONY_EXEC_MAX:-262144}"
	case "$_skrun_max" in '' | *[!0-9]* | 0) _skrun_max=262144 ;; esac
	pn_file_size "$_skrun_out"; _skrun_sz=$PN_SIZE
	if [ "$_skrun_sz" -gt "$_skrun_max" ]; then
		pn_trunc "$_skrun_out" "$_skrun_max"
		cat "$_skrun_out" 2>/dev/null
		printf '\n... [truncated: %s bytes total]\n' "$_skrun_sz"
	else
		cat "$_skrun_out" 2>/dev/null
	fi
	rm -f "$_skrun_out" 2>/dev/null || :
	return "$_skrun_rc"
}
