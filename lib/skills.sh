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
# A skill is either a top-level <id>.md file or <dir>/<id>/SKILL.md (nested
# groups supported up to 6 levels). Only name/description from frontmatter
# are listed to the model; the full body is loaded on demand via the `skill`
# tool (or /skill <id>). PONY_SKILLS=off disables discovery.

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
				"~/"*) _sd_extra="${HOME:-}/$(printf '%s' "$_sd_extra" | sed 's#^~/\(.*\)#\1#')" ;;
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
			_sd_id=$(basename "$_sd_f" .md)
			_skills_add "$_sd_id" "$_sd_f"
		done
	fi
	for _sd_sub in "$_sd_d"/*/; do
		[ -d "$_sd_sub" ] || continue
		_sd_path=${_sd_sub%/}
		_sd_id=$(basename "$_sd_path")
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

# skills_list — numbered list sorted by id (TUI /skills, --list-skills).
skills_list() {
	skills_scan
	if [ ! -s "$PN_TMP/skills.tsv" ]; then
		printf 'skills: none\n'
		return 0
	fi
	_skills_sorted | while IFS="$PN_TAB" read -r _sl_id _sl_name _sl_desc _sl_path; do
		[ -n "$_sl_id" ] || continue
		_sl_i=$((${_sl_i:-0} + 1))
		[ -n "$_sl_name" ] || _sl_name=$_sl_id
		[ -n "$_sl_desc" ] || _sl_desc="-"
		printf '%d | %s | %s | %s | %s\n' \
			"$_sl_i" "$_sl_id" "$_sl_name" "$_sl_desc" "$_sl_path"
	done
}

# skills_prompt — list available skills for the system prompt (id, name,
# description only; bodies are loaded on demand through the skill tool).
skills_prompt() {
	[ -s "$PN_TMP/skills.tsv" ] || return 0
	printf '\n\n## Skills\n\n'
	printf 'Available skills (call the `skill` tool with {"name":"<id>"} to load one when the task matches):\n\n'
	_skills_sorted | while IFS="$PN_TAB" read -r _sp_id _sp_name _sp_desc _sp_path; do
		[ -n "$_sp_id" ] || continue
		printf '%s' "- $_sp_id"
		if [ -n "$_sp_name" ] && [ "$_sp_name" != "$_sp_id" ]; then
			printf ' (%s)' "$_sp_name"
		fi
		if [ -n "$_sp_desc" ]; then
			printf ': %s' "$_sp_desc"
		fi
		printf '\n'
	done
}

# skill_get ID — print a skill header + body; status 1 when not found.
skill_get() {
	_sg_id=$1
	if [ -z "$_sg_id" ]; then
		pn_warn "skill: empty id"
		return 1
	fi
	skills_scan
	case "$_sg_id" in
		'' | *[!0-9]*) ;;
		*)
			if _sg_byidx=$(skill_id_by_index "$_sg_id"); then
				_sg_id=$_sg_byidx
			fi
			;;
	esac
	_sg_path=$(pn_reg_get "$PN_TMP/skills.tsv" "$_sg_id" 4) || {
		pn_warn "skill not found: $_sg_id"
		return 1
	}
	_sg_dir=$(dirname "$_sg_path")
	printf 'Skill: %s\nPath: %s\nDirectory: %s\n\n' "$_sg_id" "$_sg_path" "$_sg_dir"
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/skill-parse.awk" \
		-v MODE=get "$_sg_path" 2>/dev/null
}
