# events-parse.awk — parse JSONL input events into US-separated rows:
#   event<US>escaped_from<US>escaped_data<US>byte_length
# Requires jsonlib.awk as the first -f program. Empty/malformed lines yield an
# empty event row with their byte length so the incremental reader advances.

function jgetany(s, key,   i, n, c, start, v) {
	if (jgetstrp(s, key)) return G_VAL
	v = jsubobj(s, key); if (v != "") return jcompact(v)
	v = jgetarr(s, key); if (v != "") return jcompact(v)
	if (!_skipcolon(s, key)) return ""
	i = _skipcolon_i
	n = length(s)
	c = substr(s, i, 1)
	if (c == "t" || c == "f" || c == "n") {
		start = i
		while (i <= n && substr(s, i, 1) ~ /[A-Za-z]/) i++
		return substr(s, start, i - start)
	}
	if (c == "-" || (c >= "0" && c <= "9")) {
		start = i
		while (i <= n && substr(s, i, 1) ~ /[-+0-9.eE]/) i++
		return substr(s, start, i - start)
	}
	return ""
}

function handled(e) {
	return e == "signal.kill" || e == "signal.term" || e == "signal.int" ||
	       e == "signal.stop" || e == "signal.cont" || e == "message.created"
}

{
	raw = $0
	line = raw
	sub(/\r$/, "", line)
	blen = length(raw) + 1
	seen += blen
	if (line ~ /^[ \t]*$/) next
	ev = jgetstr(line, "event")
	if (ev == "") next
	if (!handled(ev)) next
	from = jgetstr(line, "from")
	data = jgetany(line, "data")
	us = sprintf("%c", 31)
	printf "%s%s%s%s%s%s%d\n", jesc(ev), us, jesc(from), us, jesc(data), us, seen
	done = 1
	exit 0
}

END {
	if (!done) {
		us = sprintf("%c", 31)
		printf "%s%s%s%s%s%s%d\n", "", us, "", us, "", us, seen + 0
	}
}
