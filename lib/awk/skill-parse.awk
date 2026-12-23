# skill-parse.awk — parse an agent skill Markdown file (YAML frontmatter).
# Requires jsonlib.awk as the first -f program.
#
#   -v MODE=list|get   list: emit id<TAB>name<TAB>description<TAB>path
#                      get : print only the skill body (frontmatter removed)
#   -v ID=skill-id     id (directory name or flat file name)
#   -v PATH_=file      path (for MODE=list)
#   argv[1]            SKILL.md file
#
# Frontmatter support: single-line values, quoted strings, and YAML block
# scalars used by skills in the wild (`description: >`, `|-`, etc.).

function trim(s) {
	sub(/^[ \t]+/, "", s)
	sub(/[ \t]+$/, "", s)
	return s
}

function unescape_dq(s,   out, i, n, c, d) {
	out = ""
	n = length(s)
	for (i = 1; i <= n; i++) {
		c = substr(s, i, 1)
		if (c == "\\" && i < n) {
			d = substr(s, i + 1, 1)
			if (d == "n") { out = out "\n"; i++; continue }
			if (d == "t") { out = out "\t"; i++; continue }
			if (d == "\"" || d == "\\" || d == "/") { out = out d; i++; continue }
		}
		out = out c
	}
	return out
}

function unquote(s,   q, inner) {
	s = trim(s)
	if (length(s) >= 2) {
		q = substr(s, 1, 1)
		if (substr(s, length(s), 1) == q && q == "\"")
			return unescape_dq(substr(s, 2, length(s) - 2))
		if (substr(s, length(s), 1) == q && q == "'") {
			inner = substr(s, 2, length(s) - 2)
			gsub(/''/, "'", inner)
			return inner
		}
	}
	return s
}

function finish_desc() {
	if (cur_key == "description" && desc_have)
		desc = trim(desc_raw)
	cur_key = ""
	block = ""
	desc_raw = ""
	desc_have = 0
}

BEGIN {
	fm = 0
	body = ""
	bodyn = 0
	name = ""
	desc = ""
	cur_key = ""
	block = ""
	desc_raw = ""
	desc_have = 0
}
{
	line = $0
	sub(/\r$/, "", line)
	if (NR == 1 && line == "---") { fm = 1; next }
	if (fm) {
		if (line == "---") {
			finish_desc()
			fm = 0
			next
		}
		if (line ~ /^[ \t]*$/) {
			if (cur_key == "description" && block == "|" && desc_have)
				desc_raw = desc_raw "\n"
			next
		}
		if (line ~ /^[ \t]/) {
			if (cur_key == "description") {
				piece = trim(line)
				if (block == "|") {
					if (desc_have) desc_raw = desc_raw "\n"
					desc_raw = desc_raw piece
				} else {
					if (desc_have) desc_raw = desc_raw " "
					desc_raw = desc_raw piece
				}
				desc_have = 1
			}
			next
		}
		if (line ~ /^[A-Za-z0-9_-]+[ \t]*:/) {
			finish_desc()
			key = line
			sub(/[ \t]*:.*/, "", key)
			val = line
			sub(/^[^:]*:[ \t]*/, "", val)
			sub(/[ \t]+$/, "", val)
			if (key == "name") {
				name = unquote(val)
			} else if (key == "description") {
				cur_key = "description"
				desc_raw = ""
				desc_have = 0
				block = ""
				if (val ~ /^[>|][+-]?[0-9]*$/) {
					block = substr(val, 1, 1)
				} else {
					desc = unquote(val)
					desc_raw = desc
					desc_have = (desc != "")
				}
			}
			next
		}
		next
	}
	body = (bodyn ? body "\n" : "") line
	bodyn = 1
}
END {
	finish_desc()
	if (name == "") name = ID
	if (MODE == "get") {
		if (body != "") printf "%s\n", body
		exit 0
	}
	gsub(/\t/, " ", name)
	gsub(/[\t\r\n]+/, " ", desc)
	gsub(/[ \t]+/, " ", desc)
	gsub(/\t/, " ", PATH_)
	gsub(/[\r\n]/, " ", PATH_)
	printf "%s\t%s\t%s\t%s\n", ID, name, desc, PATH_
}
