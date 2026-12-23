# glob-match.awk — match relative paths against a glob pattern.
#
#   -v PATTERN=glob    pattern ("**/*.ts", "src/**/*.tsx", "*.md", ...)
#   -v PREFIX=.        directory prefix for output paths
#   -v HIDDEN=0|1      include dotfiles/directories when 1
#   -v LIMIT=N         maximum number of matches (default 100)
#   -v SCANMAX=N       stop after scanning N entries (default 50000)
#
# Reads relative paths (one per line, no leading "./") from stdin. Outputs
# matching paths, one per line. Supports *, ?, [..], and ** path segments;
# ** matches zero or more directories.

function glob2re(pat,   i, n, c, out, j, cls, k) {
	out = "^"
	n = length(pat)
	i = 1
	while (i <= n) {
		c = substr(pat, i, 1)
		if (c == "*") {
			if (substr(pat, i + 1, 1) == "*") {
				j = i + 2
				while (j <= n && substr(pat, j, 1) == "*") j++
				if (substr(pat, j, 1) == "/") {
					out = out "(.*/)?"
					i = j + 1
				} else {
					out = out ".*"
					i = j
				}
				continue
			}
			out = out "[^/]*"
			i++
			continue
		}
		if (c == "?") {
			out = out "[^/]"
			i++
			continue
		}
		if (c == "[") {
			j = i + 1
			cls = "["
			if (j <= n && (substr(pat, j, 1) == "!" || substr(pat, j, 1) == "^")) {
				cls = cls "^"
				j++
			}
			if (j <= n && substr(pat, j, 1) == "]") {
				cls = cls "\\]"
				j++
			}
			while (j <= n && substr(pat, j, 1) != "]") {
				cls = cls substr(pat, j, 1)
				j++
			}
			if (j <= n) {
				cls = cls "]"
				i = j + 1
			} else {
				cls = "\\["
				i++
			}
			out = out cls
			continue
		}
		if (index("\\^$.|+(){}", c) > 0) out = out "\\"
		out = out c
		i++
	}
	return out "$"
}

BEGIN {
	RE = glob2re(PATTERN)
	if (LIMIT == "") LIMIT = 100
	if (SCANMAX == "") SCANMAX = 50000
	LIMIT += 0
	SCANMAX += 0
	HIDDEN += 0
	if (PREFIX == "") PREFIX = "."
	SCANNED = 0
	COUNT = 0
	TRUNC = 0
}

{
	SCANNED++
	if (SCANMAX > 0 && SCANNED > SCANMAX) {
		TRUNC = 1
		exit 0
	}
	rel = $0
	sub(/^\.\//, "", rel)
	if (rel == "") next
	if (!HIDDEN && PATTERN !~ /(^|\/)\./) {
		n = split(rel, seg, "/")
		hid = 0
		for (i = 1; i <= n; i++)
			if (substr(seg[i], 1, 1) == ".") { hid = 1; break }
		if (hid) next
	}
	if (rel !~ RE) next
	if (COUNT >= LIMIT) {
		TRUNC = 1
		next
	}
	COUNT++
	if (PREFIX == "." || PREFIX == "./") print rel
	else {
		p = PREFIX
		sub(/\/+$/, "", p)
		if (p == "") print rel
		else print p "/" rel
	}
}

END {
	if (TRUNC && COUNT > 0)
		print "(Results are truncated: showing first " COUNT " results. Consider using a more specific path or pattern.)"
}
