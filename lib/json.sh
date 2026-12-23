# json.sh — shell wrappers around lib/awk/jsonlib.awk + json-field.awk.
#
# Input: stdin by default, or an explicit file (last argument) — prefer the
# file form inside tools, where several fields are extracted from the same
# args JSON and stdin would be exhausted after the first read.
#
#   json_esc              stdin -> escaped string body (no quotes)
#   json_unesc            stdin -> decoded string body
#   json_get KEY [OUT] [FILE]
#                         first "KEY":"str" value, decoded -> stdout, or OUT
#                         file (verbatim, no trailing newline)
#   json_get_num KEY [FILE]   numeric value (-1 if absent)
#   json_get_bool KEY [FILE]  boolean value: 1 true/1, 0 false/0, -1 absent
#   json_flag KEY [FILE]      truthy flag (JSON true/1 or string true/1/yes/on)
#   json_get_sub KEY [FILE]   raw {...} object text
#   json_get_arr KEY [FILE]   raw [...] array text
#   json_has KEY [FILE]       1/0

# LC_ALL=C keeps awk byte-oriented: UTF-8 passes through untouched and
# \uXXXX->UTF-8 encoding emits raw bytes on every awk (mawk/busybox/gawk).
_pn_awk() {
	LC_ALL=C awk -f "$PN_AWK/jsonlib.awk" -f "$PN_AWK/json-field.awk" "$@"
}

# _pn_json_field MODE KEY OUT INFILE — -v options are passed as separate,
# properly quoted arguments so paths with spaces/globs are preserved, and
# stdin is /dev/null when INFILE is used.
_pn_json_field() {
	if [ -n "$4" ]; then
		if [ -n "$3" ]; then
			_pn_awk -v MODE="$1" -v KEY="$2" -v OUT="$3" -v INFILE="$4" </dev/null
		else
			_pn_awk -v MODE="$1" -v KEY="$2" -v INFILE="$4" </dev/null
		fi
	elif [ -n "$3" ]; then
		_pn_awk -v MODE="$1" -v KEY="$2" -v OUT="$3"
	else
		_pn_awk -v MODE="$1" -v KEY="$2"
	fi
}

json_esc()     { _pn_awk -v MODE=esc; }
json_unesc()   { _pn_awk -v MODE=unesc; }
json_compact() { _pn_awk -v MODE=compact; }

json_get()     { _pn_json_field str "$1" "${2:-}" "${3:-}"; }
json_get_num() { _pn_json_field num "$1" "" "${2:-}"; }
json_get_bool() { _pn_json_field bool "$1" "" "${2:-}"; }
json_get_sub() { _pn_json_field sub "$1" "" "${2:-}"; }
json_get_arr() { _pn_json_field arr "$1" "" "${2:-}"; }
json_has()     { _pn_json_field has "$1" "" "${2:-}"; }

# json_flag KEY [FILE] — boolean-ish flag: JSON true/1 or string true/1/yes/on.
json_flag() {
	if [ "$(json_get_bool "$1" "${2:-}")" = 1 ]; then return 0; fi
	case "$(json_get "$1" "" "${2:-}")" in
		1 | true | TRUE | True | yes | YES | Yes | on | ON | On) return 0 ;;
	esac
	return 1
}
