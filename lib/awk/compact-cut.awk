# compact-cut.awk — decide how many leading messages to compact away.
# Requires jsonlib.awk as the first -f program.
#
#   -v KEEP_TOKENS=n   approximate size of the recent tail kept verbatim
#   argv[1]            messages JSONL file
#
# Output: one integer CUT — messages 1..CUT get summarized, CUT+1..N are kept.
# The kept suffix always starts at a user or assistant message, never at a
# tool result (a tool_result without its preceding tool_call would corrupt the
# request, especially for Anthropic).
#
# Token estimate is chars/4 (digits/JSON/punctuation included); deliberately
# conservative, same heuristic pi uses.

{
	__n++
	L[__n] = $0
	T[__n] = int((length($0) + 4) / 4)
}

END {
	keep = KEEP_TOKENS + 0
	acc = 0
	cut = 0

	for (i = __n; i >= 2; i--) {
		acc += T[i]
		if (acc >= keep) {
			role = jgetstr(L[i], "role")
			if (role == "user" || role == "assistant") { cut = i - 1; break }
		}
	}
	if (cut == 0 && __n > 1) {
		# conversation is smaller than KEEP_TOKENS: cut at the last valid
		# boundary before the final message
		for (i = __n; i >= 2; i--) {
			role = jgetstr(L[i], "role")
			if (role == "user" || role == "assistant") { cut = i - 1; break }
		}
	}
	printf "%d\n", cut
}
