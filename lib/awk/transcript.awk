# transcript.awk — render messages JSONL as readable text for summarization.

function capchar(s,   orig) {
	if (MAXCHAR + 0 <= 0) return s
	orig = s
	s = jutf8_trunc(s, MAXCHAR + 0)
	if (s != orig) s = s "..."
	return s
}

{
	__n++
	if (CUT > 0 && __n > CUT) exit
	role = jgetstr($0, "role")
	content = capchar(jgetstr($0, "content"))

	if (role == "assistant") {
		printf "### Assistant\n"
		if (content != "") printf "%s\n", content
		ta = jgetarr($0, "tool_calls")
		if (ta != "") {
			n = jarr_objs(ta)
			for (i = 1; i <= n; i++) {
				o = JO[i]
				printf "Tool call: %s(%s)\n", jgetstr(o, "name"), jgetstr(o, "arguments")
			}
		}
		printf "\n"
	} else if (role == "tool") {
		if (MAXTOOL > 0) {
			t = jutf8_trunc(content, MAXTOOL + 0)
			if (t != content) content = t "\n... [truncated]"
		}
		printf "### Tool result (%s)\n%s\n\n", jgetstr($0, "tool_call_id"), content
	} else {
		printf "### %s\n%s\n\n", role, content
	}
}
