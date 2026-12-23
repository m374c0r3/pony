# session-preview.awk — one-line preview of a session for the session list.
# Requires jsonlib.awk as the first -f program.
#
#   -v WIDTH=n    max Unicode code points in the preview (default 60)
#   -v PAD=n      pad (after truncation) with spaces to exactly n code points
#   argv[1]       session JSONL file
#
# Title source:
#   1. meta.title (new sessions, set on the first user prompt; survives
#      compaction because the session header is preserved)
#   2. fallback for old sessions without meta.title: first user message
#      (service compaction summaries are skipped)
#
# Newlines/tabs are replaced with spaces and the result is UTF-8-truncated.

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
	done = 0
	text = ""
	fallback = ""
	if (WIDTH == "") WIDTH = 60
	if (PAD == "") PAD = 0
}
{
	__n++
	if (__n == 1) {
		t = jgetstr($0, "title")
		if (t != "") { text = t; done = 1; exit }
		next
	}
	if (done) exit
	if (jgetstr($0, "role") != "user") next
	c = jgetstr($0, "content")
	if (index(c, "The conversation history before this point was compacted") == 1) {
		if (fallback == "") fallback = c
		next
	}
	text = c
	done = 1
	exit
}
END {
	if (text == "" && fallback != "") text = fallback
	gsub(/\n/, " ", text)
	gsub(/\r/, " ", text)
	gsub(/\t/, " ", text)
	text = jutf8_trunc(text, WIDTH + 0)
	if (PAD + 0 > 0) {
		while (u8len(text) < PAD + 0) text = text " "
	}
	printf "%s", text
}
