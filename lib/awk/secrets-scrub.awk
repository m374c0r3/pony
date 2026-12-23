# secrets-scrub.awk — best-effort scrub of secret values from text.
#
#   -v GFILE=global-secrets-file -v PFILE=project-secrets-file
#
# Reads text from stdin and replaces every configured secret value (length
# >= 3) with "***". Secret files use one NAME=value per line.

function load_secrets(path,   line, p, val) {
	if (path == "") return
	while ((getline line < path) > 0) {
		sub(/\r$/, "", line)
		if (line == "" || substr(line, 1, 1) == "#") continue
		p = index(line, "=")
		if (!p) continue
		val = substr(line, p + 1)
		if (length(val) >= 3) SVAL[++NS] = val
	}
	if (path != "") close(path)
}

BEGIN {
	NS = 0
	load_secrets(GFILE)
	load_secrets(PFILE)
	# Longest values first so a shorter value cannot break a longer match.
	for (i = 2; i <= NS; i++) {
		v = SVAL[i]
		j = i - 1
		while (j >= 1 && length(SVAL[j]) < length(v)) {
			SVAL[j + 1] = SVAL[j]
			j--
		}
		SVAL[j + 1] = v
	}
}

{
	line = $0
	for (i = 1; i <= NS; i++) {
		val = SVAL[i]
		if (val == "" || index(line, val) == 0) continue
		out = ""
		rest = line
		# Always advance past the matched value, even when val is "***"
		# (a replacement equal to the needle must not loop forever).
		while ((p = index(rest, val)) > 0) {
			out = out substr(rest, 1, p - 1) "***"
			rest = substr(rest, p + length(val))
		}
		line = out rest
	}
	print line
}
