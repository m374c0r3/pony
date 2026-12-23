# utf8-trunc.awk — read stdin, replace newlines/tabs with spaces, truncate
# to -v MAX Unicode code points, print without trailing newline.
# Requires jsonlib.awk as the first -f program.
BEGIN {
	s = ""
	first = 1
}
{
	if (!first) s = s "\n"
	s = s $0
	first = 0
}
END {
	gsub(/\r/, " ", s)
	gsub(/\n/, " ", s)
	gsub(/\t/, " ", s)
	printf "%s", jutf8_trunc(s, MAX + 0)
}
