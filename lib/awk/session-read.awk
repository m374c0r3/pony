# session-read.awk — read a window of messages from one session file.
# Requires jsonlib.awk as the first -f program.
#
#   -v SID=id
#   -v ANCHOR=n       1-based message index (optional)
#   -v DIRECTION=around|before|after (default around)
#   -v LIMIT=n        messages to return (default 7, max 50)
#   -v FULL=0|1       include full tool args/results and raw line (default 0)
#   -v MSGMAX=n       per-message text limit when FULL=0 (default 1000)
#
# Output: a header plus one block of lines per message. Invalid anchors exit 2.

function clean(s, max) {
	return jutf8_trunc(s, max)
}

BEGIN {
	if (LIMIT == "") LIMIT = 7
	LIMIT += 0
	if (LIMIT < 1) LIMIT = 7
	if (LIMIT > 50) LIMIT = 50
	if (MSGMAX == "") MSGMAX = 1000
	MSGMAX += 0
	if (DIRECTION == "") DIRECTION = "around"
	if (FULL == "") FULL = 0
	FULL += 0
	N = 0
}

{
	N++
	L[N] = $0
}

END {
	M = N - 1
	if (M < 0) M = 0
	if (ANCHOR != "") {
		if (ANCHOR !~ /^[0-9]+$/ || ANCHOR + 0 < 1 || ANCHOR + 0 > M) {
			printf "session_read: invalid messageID: %s (1..%d)\n", ANCHOR, M > "/dev/stderr"
			exit 2
		}
		a = ANCHOR + 0
		if (DIRECTION == "before") {
			end = a - 1
			start = end - LIMIT + 1
		} else if (DIRECTION == "after") {
			start = a + 1
			end = start + LIMIT - 1
		} else {
			half = int(LIMIT / 2)
			start = a - half
			end = start + LIMIT - 1
		}
	} else {
		if (DIRECTION == "after") {
			start = 1
			end = LIMIT
		} else {
			end = M
			start = end - LIMIT + 1
		}
	}
	if (start < 1) start = 1
	if (end > M) end = M
	if (start > end || M == 0) {
		print "session_read: no messages in range"
		exit 0
	}
	printf "session %s | messages %d-%d of %d\n", SID, start, end, M
	for (idx = start; idx <= end; idx++) {
		line = L[idx + 1]
		role = jgetstr(line, "role")
		if (FULL) {
			printf "\n[%d] %s\n%s\n", idx, role, line
			continue
		}
		content = jgetstr(line, "content")
		printf "\n[%d] %s", idx, role
		if (role == "tool") {
			tcid = jgetstr(line, "tool_call_id")
			if (tcid != "") printf " (%s)", tcid
		}
		if (content != "") {
			if (length(content) > MSGMAX) content = jutf8_trunc(content, MSGMAX) "..."
			printf ":\n%s\n", content
		} else {
			printf "\n"
		}
		ta = jgetarr(line, "tool_calls")
		if (ta != "") {
			k = jarr_objs(ta)
			for (j = 1; j <= k; j++) {
				oname = jgetstr(JO[j], "name")
				oargs = jgetstr(JO[j], "arguments")
				if (length(oargs) > 200) oargs = jutf8_trunc(oargs, 200) "..."
				printf "  tool_call %s: %s\n", oname, oargs
			}
		}
	}
}
