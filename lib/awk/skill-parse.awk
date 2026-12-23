# skill-parse.awk — parse an agent skill Markdown file (YAML frontmatter).
# Requires jsonlib.awk as the first -f program.
#
#   -v MODE=list|get   list: emit id<TAB>name<TAB>description<TAB>path
#                      get : print only the skill body (frontmatter removed)
#   -v ID=skill-id     id (directory name or flat file name)
#   -v PATH_=file      path (for MODE=list)
#   argv[1]            SKILL.md file

BEGIN {
	fm = 0
	body = ""
	bodyn = 0
	name = ""
	desc = ""
}
{
	line = $0
	sub(/\r$/, "", line)
	if (NR == 1 && line == "---") { fm = 1; next }
	if (fm) {
		if (line == "---") { fm = 0; next }
		if (line ~ /^[ \t]*name[ \t]*:/) {
			v = line
			sub(/^[^:]*:[ \t]*/, "", v)
			sub(/[ \t]+$/, "", v)
			if (v ~ /^".*"$/ || v ~ /^'.*'$/) v = substr(v, 2, length(v) - 2)
			name = v
		} else if (line ~ /^[ \t]*description[ \t]*:/) {
			v = line
			sub(/^[^:]*:[ \t]*/, "", v)
			sub(/[ \t]+$/, "", v)
			if (v ~ /^".*"$/ || v ~ /^'.*'$/) v = substr(v, 2, length(v) - 2)
			desc = v
		}
		next
	}
	body = (bodyn ? body "\n" : "") line
	bodyn = 1
}
END {
	if (name == "") name = ID
	if (MODE == "get") {
		if (body != "") printf "%s\n", body
		exit 0
	}
	gsub(/\t/, " ", name)
	gsub(/\t/, " ", desc)
	gsub(/[\t\r\n]/, " ", PATH_)
	gsub(/[\r\n]/, " ", desc)
	printf "%s\t%s\t%s\t%s\n", ID, name, desc, PATH_
}
