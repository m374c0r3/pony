# utf8-trunc.awk — read stdin, replace newlines/tabs with spaces, truncate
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
