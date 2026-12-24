# session-list.awk — extract session list columns in one pass.
# Requires jsonlib.awk as the first -f program.
#
#   -v WIDTH=n   preview width (default 60)
#   -v PAD=n     pad preview to n characters (0 = no padding)
#   argv[1]      session JSONL file
#
# Output: cwd <US> normalized-created <US> message_count <US> title/preview
# (sanitized single-line, UTF-8-truncated). Title comes from meta.title, with
# fallback to the first non-compaction user message for old sessions.

function u8len(s,   i, n, c, cnt) {
	cnt = 0
	n = length(s)
	for (i = 1; i <= n; i++) {
		c = substr(s, i, 1)
		if (JORD[c] == 0 || JORD[c] < 128 || JORD[c] >= 192) cnt++
	}
	return cnt
}

BEGIN {
	if (WIDTH == "") WIDTH = 60
	if (PAD == "") PAD = 0
	text = ""; fallback = ""; cwd = ""; created = ""; done = 0; count = 0
}
{
	if (NR == 1) {
		cwd = jgetstr($0, "cwd")
		created = jgetstr($0, "created")
		t = jgetstr($0, "title")
		if (t != "") { text = t; done = 1 }
		next
	}
	count++
	if (done) next
	if (jgetstr($0, "role") != "user") next
	c = jgetstr($0, "content")
	if (index(c, "The conversation history before this point was compacted") == 1) {
		if (fallback == "") fallback = c
		next
	}
	text = c
	done = 1
}
END {
	if (text == "" && fallback != "") text = fallback
	gsub(/\n/, " ", text); gsub(/\r/, " ", text); gsub(/\t/, " ", text)
	text = jutf8_trunc(text, WIDTH + 0)
	if (PAD + 0 > 0) {
		while (u8len(text) < PAD + 0) text = text " "
	}
	gsub(/\n/, " ", cwd); gsub(/\r/, " ", cwd); gsub(/\t/, " ", cwd)
	if (length(created) >= 16 && substr(created, 11, 1) == "T")
		created = substr(created, 1, 10) " " substr(created, 12, 5)
	printf "%s%c%s%c%d%c%s", cwd, 31, created, 31, count, 31, text
}
