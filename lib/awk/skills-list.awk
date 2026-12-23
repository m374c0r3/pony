# skills-list.awk — format sorted skill rows for /skills and --list-skills.
# Requires jsonlib.awk as the first -f program.
#
# Input: id<TAB>name<TAB>description<TAB>path (already sorted)
# Output: index | id | name | description(30 chars max) | path

BEGIN {
	n = 0
	if (MAX == "") MAX = 30
	MAX += 0
}
{
	if ($1 == "") next
	n++
	name = ($2 == "" ? $1 : $2)
	desc = ($3 == "" ? "-" : $3)
	printf "%d | %s | %s | %s | %s\n", n, $1, name, jutf8_trunc(desc, MAX), $4
}
