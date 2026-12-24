# read.awk — line-numbered, bounded read output with UTF-8-safe byte cap.
#
#   -v S=first_line -v E=max_lines(0=unlimited) -v MAX=byte_cap -v TOTAL=size
#   argv[1]  file to read
#
# Prints lines S..S+E-1 prefixed with "%6d| " while keeping at most MAX bytes
# of output; never splits a UTF-8 sequence at the cap. Appends a truncation
# notice when TOTAL exceeds MAX.

BEGIN {
	for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
	max = MAX + 0; n = 0
	if (S + 0 < 1) S = 1
	if (E == "") E = -1
}
function utf8_cap(s, room,   n, i, b, need, avail) {
	if (room <= 0) return ""
	if (length(s) <= room) return s
	s = substr(s, 1, room)
	n = length(s)
	i = n
	while (i > 0) {
		b = ORD[substr(s, i, 1)]
		if (b >= 128 && b < 192) { i--; continue }
		break
	}
	if (i <= 0) return s
	b = ORD[substr(s, i, 1)]
	need = (b < 128 ? 1 : (b < 224 ? 2 : (b < 240 ? 3 : 4)))
	avail = n - i + 1
	if (avail < need) return substr(s, 1, i - 1)
	return s
}
{
	if (NR < S) next
	if (E + 0 > 0 && NR >= S + E) exit
	if (n >= max) exit
	line = sprintf("%6d| %s\n", NR, $0)
	if (n + length(line) > max) {
		printf "%s", utf8_cap(line, max - n)
		n = max
		exit
	}
	printf "%s", line
	n += length(line)
}
END {
	if (TOTAL + 0 > MAX + 0)
		printf "\n... [truncated: %s bytes total]", TOTAL
}
