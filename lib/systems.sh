# systems.sh — system prompt presets and custom prompts registry.

SYSTEM_PROMPTS_DEFAULT=small

systems_is_builtin_id() {
	case "$1" in
		none | small | medium | full) return 0 ;;
	esac
	return 1
}

systems_id_valid() {
	case "$1" in
		'' | . | .. | *[!A-Za-z0-9._-]*) return 1 ;;
	esac
	return 0
}

systems_scan() {
	[ -n "${PN_TMP:-}" ] || return 0
	: > "$PN_TMP/systems.tsv"
	_ss_tmp="$PN_TMP/systems.custom"
	: > "$_ss_tmp"
	if [ -d "${PONY_HOME:-}/systems" ]; then
		for _ss_f in "$PONY_HOME/systems"/*.md; do
			[ -f "$_ss_f" ] || continue
			_ss_id=${_ss_f##*/}
			_ss_id=${_ss_id%.md}
			systems_id_valid "$_ss_id" || continue
			case "$_ss_id" in .*) continue ;; esac
			printf '%s\tcustom\t%s\n' "$_ss_id" "$_ss_f" >> "$_ss_tmp"
		done
	fi
	if [ -s "$_ss_tmp" ]; then
		LC_ALL=C sort -f -t "$PN_TAB" -k1,1 "$_ss_tmp" > "$_ss_tmp.sorted" 2>/dev/null || :
		mv "$_ss_tmp.sorted" "$_ss_tmp" 2>/dev/null || :
	fi
	for _ss_id in none small medium full; do
		_ss_path="$PONY_HOME/systems/$_ss_id.md"
		_ss_kind=custom
		if [ ! -f "$_ss_path" ]; then
			_ss_path="$PN_HOME/prompts/$_ss_id.md"
			_ss_kind=builtin
		fi
		[ -f "$_ss_path" ] || continue
		printf '%s\t%s\t%s\n' "$_ss_id" "$_ss_kind" "$_ss_path" >> "$PN_TMP/systems.tsv"
	done
	if [ -s "$_ss_tmp" ]; then
		while IFS="$PN_TAB" read -r _ss_id _ss_kind _ss_path; do
			[ -n "$_ss_id" ] || continue
			systems_is_builtin_id "$_ss_id" && continue
			printf '%s\t%s\t%s\n' "$_ss_id" "$_ss_kind" "$_ss_path" >> "$PN_TMP/systems.tsv"
		done < "$_ss_tmp"
	fi
	rm -f "$_ss_tmp" 2>/dev/null || :
}

systems_path_for() {
	PN_SYSTEM_PATH=""
	_spp_id=${1:-$SYSTEM_PROMPTS_DEFAULT}
	systems_id_valid "$_spp_id" || return 1
	case "$_spp_id" in .*) return 1 ;; esac
	if [ -f "${PONY_HOME:-}/systems/$_spp_id.md" ]; then
		PN_SYSTEM_PATH="$PONY_HOME/systems/$_spp_id.md"
		return 0
	fi
	systems_is_builtin_id "$_spp_id" || return 1
	PN_SYSTEM_PATH="$PN_HOME/prompts/$_spp_id.md"
	[ -f "$PN_SYSTEM_PATH" ]
}

systems_target_to_id() {
	PN_SYSTEM_ID=""
	_stt=$1
	[ -n "$_stt" ] || return 1
	case "$_stt" in
		*[!0-9]*)
			systems_path_for "$_stt" || return 1
			PN_SYSTEM_ID=$_stt
			return 0
			;;
	esac
	systems_scan
	_stt_id=$(LC_ALL=C awk -F "$PN_TAB" -v n="$_stt" 'NR == n + 1 { print $1; found = 1; exit } END { exit !found }' "$PN_TMP/systems.tsv")
	[ -n "$_stt_id" ] || return 1
	PN_SYSTEM_ID=$_stt_id
	return 0
}

systems_list() {
	systems_scan
	if [ ! -s "$PN_TMP/systems.tsv" ]; then
		printf 'systems: none\n'
		return 0
	fi
	LC_ALL=C awk -F "$PN_TAB" '{ printf "%d | %s | %s | %s\n", NR - 1, $1, $2, $3 }' "$PN_TMP/systems.tsv"
}
