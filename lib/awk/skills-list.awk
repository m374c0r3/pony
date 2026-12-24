# skills-list.awk — format sorted skill rows for /skills and --list-skills.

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
