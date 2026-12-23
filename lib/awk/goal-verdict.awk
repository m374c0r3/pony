# goal-verdict.awk — parse the goal reviewer reply.
# Requires jsonlib.awk? no, plain awk.
#
#   -v OUT_V=file     receives the verdict (done|continue|blocked|paused)
#   -v OUT_R=file     receives the reason line (may be empty)
#   -v OUT_N=file     receives the next-step line (may be empty)
#
# Accepts lines like:
#   VERDICT: done
#   **VERDICT:** continue
# Missing/unknown verdict -> "blocked" with an explanatory reason, so the
# goal loop never spins on an unparseable review.

function clean(line) {
	gsub(/\r/, "", line)
	gsub(/\t/, " ", line)
	return line
}

BEGIN {
	verdict = ""
	reason = ""
	nextstep = ""
}
{
	line = clean($0)
	low = tolower(line)
	if (match(low, /verdict[ \t*`"']*:[ \t*`"']*/)) {
		v = substr(line, RSTART + RLENGTH)
		sub(/[^A-Za-z].*$/, "", v)
		v = tolower(v)
		if (v == "done" || v == "continue" || v == "blocked" || v == "paused")
			verdict = v
	} else if (match(low, /reason[ \t*`"']*:[ \t*`"']*/)) {
		if (reason == "") reason = substr(line, RSTART + RLENGTH)
	} else if (match(low, /next[ \t*`"']*:[ \t*`"']*/)) {
		if (nextstep == "") nextstep = substr(line, RSTART + RLENGTH)
	}
}
END {
	if (verdict == "") {
		verdict = "blocked"
		if (reason == "") reason = "reviewer returned no valid verdict"
	}
	printf "%s", verdict > OUT_V
	printf "%s", reason > OUT_R
	printf "%s", nextstep > OUT_N
	close(OUT_V); close(OUT_R); close(OUT_N)
}
