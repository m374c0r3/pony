# json-array-strings.awk — print string elements of a JSON array field.
# Requires jsonlib.awk as the first -f program.
#
#   -v KEY=ids   -v INFILE=args.json
#
# Prints one decoded string per line.

function readfile(path,   line, s, first) {
	s = ""
	first = 1
	while ((getline line < path) > 0) {
		if (!first) s = s "\n"
		s = s line
		first = 0
	}
	close(path)
	return s
}

BEGIN {
	buf = readfile(INFILE)
	arr = jgetarr(buf, KEY)
	if (arr == "") exit 0
	n = length(arr)
	i = 2
	while (i <= n) {
		c = substr(arr, i, 1)
		if (c == "\"") {
			start = i + 1
			i++
			while (i <= n) {
				c = substr(arr, i, 1)
				if (c == "\\") { i += 2; continue }
				if (c == "\"") break
				i++
			}
			if (i <= n) {
				print junescape(substr(arr, start, i - start))
				i++
			}
		} else {
			i++
		}
	}
}
